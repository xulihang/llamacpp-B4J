B4J=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=8.9
@EndOfDesignText@
' jLlama - translate text with a local GGUF model through llama-completion.exe (jShell).
'
' The llama-4.2.0.jar / jllama.dll bindings are too old to load the
' hunyuan-dense architecture used by Hy-MT3, so the llama.cpp CLI does the work.
'
' The model translates a newline-separated block line by line and keeps the line
' count, so several sentences can be translated in a single model load.
'
' All translation methods are ResumableSubs: the process is started with
' Shell.Run and the method waits for its ProcessCompleted event, so the UI
' thread is never blocked.
'
' Example:
'   Dim tr As jLlama
'   tr.Initialize
'   tr.ModelPath = "C:\Users\xulih\Downloads\Hy-MT3-1.8B-Q4_K_M.gguf"
'   tr.LlamaDir = "C:\Root\llama"
'   Wait For (tr.Translate("Hello")) Complete (text As String)
'   If tr.LastError <> "" Then Log(tr.LastError) Else Log(text)
Sub Class_Globals
	' Public settings (set before calling Translate*)
	Public Instruction As String = "Translate the following segment into Chinese, without additional explanation："
	Public LlamaDir As String = "C:\Root\llama"
	Public ModelPath As String = "C:\Users\xulih\Downloads\Hy-MT3-1.8B-Q4_K_M.gguf"
	Public Threads As Int = 8
	Public GPULayers As Int = 0
	Public TimeoutMs As Long = 600000
	Public MaxTokens As Int = 0 ' 0 = automatic from input length
	' Results of the last call
	Public LastError As String
	Public LastStdOut As String
	Public LastStdErr As String
	Public Running As Boolean
	Private sh As Shell
End Sub

'Initializes the object. You can add parameters to this method if needed.
Public Sub Initialize
	Dim jo As JavaObject
	jo.InitializeStatic("java.lang.Runtime")
	Dim rt As Object = jo.RunMethod("getRuntime", Null)
	Dim joRt As JavaObject = rt
	Dim t As Int = joRt.RunMethod("availableProcessors", Null)
	If t < 1 Then t = 1
	If t > 8 Then t = 8
	Threads = t
End Sub

' Translates a single sentence wrapped with the instruction prefix.
' Returns the translation, or "" on failure (see LastError).
Public Sub Translate(Sentence As String) As ResumableSub
	Dim prompt As String = Instruction & Sentence
	Wait For (RunBlock(prompt)) Complete (ok As Boolean)
	If ok = False Then Return ""
	Return CleanOne(LastStdOut, prompt)
End Sub

' Translates a single prompt as-is (no instruction prefix is added).
' Returns the translation, or "" on failure (see LastError).
Public Sub TranslateRaw(Prompt As String) As ResumableSub
	Wait For (RunBlock(Prompt)) Complete (ok As Boolean)
	If ok = False Then Return ""
	Return CleanOne(LastStdOut, Prompt)
End Sub

' Translates several independent sentences (one per list item, each must be a
' single line). They are sent as one newline-separated block, so the whole batch
' costs a single model load. Returns a List with one translation per sentence in
' the same order, or Null on failure (see LastError).
Public Sub TranslateAll(Sentences As List) As ResumableSub
	Dim out As List
	out.Initialize
	If Sentences.Size = 0 Then Return out
	Dim prompt As String = Instruction & Chr(10) & JoinList(Sentences)
	Wait For (RunBlock(prompt)) Complete (ok As Boolean)
	If ok = False Then Return Null
	Dim lines() As String = SplitLines(LastStdOut)
	If lines.Length <> Sentences.Size Then
		LastError = "expected " & Sentences.Size & " translated lines but got " & lines.Length & ": " & LastStdOut
		Return Null
	End If
	For Each l As String In lines
		out.Add(l)
	Next
	Return out
End Sub

' Translates a multi-line text and keeps its line structure (blank lines stay
' blank). All non-blank lines are translated in a single model load; if the
' model's output line count does not match, it falls back to one run per line.
' Returns the translated text, or Null on failure (see LastError).
Public Sub TranslateLines(Text As String) As ResumableSub
	Dim normalized As String = Text
	normalized = normalized.Replace(Chr(13) & Chr(10), Chr(10))
	normalized = normalized.Replace(Chr(13), Chr(10))
	Dim lines() As String = Regex.Split(Chr(10), normalized)
	Dim nonBlank As List
	nonBlank.Initialize
	For Each l As String In lines
		If l.Trim <> "" Then nonBlank.Add(l)
	Next
	If nonBlank.Size = 0 Then Return normalized

	Dim prompt As String = Instruction & Chr(10) & JoinList(nonBlank)
	Wait For (RunBlock(prompt)) Complete (ok As Boolean)
	Dim translated As List
	If ok Then
		Dim outLines() As String = SplitLines(LastStdOut)
		If outLines.Length = nonBlank.Size Then
			translated.Initialize
			For Each o As String In outLines
				translated.Add(o)
			Next
		End If
	End If

	If translated = Null Then
		' Block run failed or line count mismatch: translate line by line.
		translated.Initialize
		For Each l As String In nonBlank
			Dim p As String = Instruction & l
			Wait For (RunBlock(p)) Complete (ok2 As Boolean)
			If ok2 = False Then Return Null
			translated.Add(CleanOne(LastStdOut, p))
		Next
	End If

	Dim sb As StringBuilder
	sb.Initialize
	Dim idx As Int = 0
	For i = 0 To lines.Length - 1
		If i > 0 Then sb.Append(Chr(10))
		If lines(i).Trim = "" Then
			sb.Append(lines(i))
		Else
			sb.Append(translated.Get(idx))
			idx = idx + 1
		End If
	Next
	Return sb.ToString
End Sub

' Starts llama-completion.exe with the given prompt and waits for it to exit.
' Returns True if it exited normally (exit code 0). LastStdOut / LastStdErr and
' LastError are updated either way.
Private Sub RunBlock(Prompt As String) As ResumableSub
	LastError = ""
	LastStdOut = ""
	LastStdErr = ""

	Dim exe As String = File.Combine(LlamaDir, "llama-completion.exe")
	If File.Exists(LlamaDir, "llama-completion.exe") = False Then
		LastError = "llama-completion.exe not found: " & exe
		Return False
	End If
	Dim parent As String = File.GetFileParent(ModelPath)
	Dim name As String = File.GetName(ModelPath)
	If File.Exists(parent, name) = False Then
		LastError = "model file not found: " & ModelPath
		Return False
	End If

	Dim args As List
	args.Initialize
	args.Add("-m")
	args.Add(ModelPath)
	args.Add("-p")
	args.Add(Prompt)
	args.Add("-n")
	args.Add(CalcMaxTokens(Prompt.Length).As(String))
	args.Add("-ngl")
	args.Add(GPULayers.As(String))
	args.Add("-t")
	args.Add(Threads.As(String))
	args.Add("--no-warmup")
	args.Add("-st") ' single turn: generate once, then exit
	args.Add("--jinja") ' use the model's embedded chat template
	args.Add("--no-display-prompt")
	args.Add("--log-disable")
	args.Add("--log-colors")
	args.Add("off")

	Dim shl As Shell
	' The prompt contains quotes/colons/non-ASCII characters; pass args as-is.
	shl.InitializeDoNotHandleQuotes("sh", exe, args)
	shl.WorkingDirectory = LlamaDir
	shl.Encoding = "UTF-8"
	sh = shl
	Running = True
	sh.Run(TimeoutMs)
	Wait For sh_ProcessCompleted (Success As Boolean, ExitCode As Int, StdOut As String, StdErr As String)
	Running = False
	LastStdOut = StdOut
	LastStdErr = StdErr
	If Success = False Or ExitCode <> 0 Then
		LastError = "llama-completion failed (exit " & ExitCode & "): " & StdErr
		Return False
	End If
	Return True
End Sub

Private Sub CalcMaxTokens(Chars As Int) As Int
	If MaxTokens > 0 Then Return MaxTokens
	Dim n As Int = Chars * 3
	If n < 128 Then n = 128
	Return n
End Sub

' Removes ANSI color codes, an echoed prompt (if a build prints it anyway) and
' the trailing " [end of text]" marker; trims the result.
Private Sub CleanOne(Raw As String, PromptTail As String) As String
	Dim s As String = StripMarkers(Raw)
	Dim idx As Int = s.IndexOf(PromptTail)
	If idx >= 0 Then s = s.SubString(idx + PromptTail.Length)
	Return s.Trim
End Sub

' Strips the end marker and ANSI color codes.
Private Sub StripMarkers(Raw As String) As String
	Dim s As String = Raw
	Dim endIdx As Int = s.IndexOf("[end of text]")
	If endIdx >= 0 Then s = s.SubString2(0, endIdx)
	s = Regex.Replace("\x1B\[[0-9;]*[A-Za-z]", s, "")
	Return s.Replace(Chr(13) & Chr(10), Chr(10))
End Sub

' Splits a block answer into non-empty trimmed lines.
Private Sub SplitLines(Raw As String) As String()
	Dim res As List
	res.Initialize
	For Each l As String In Regex.Split(Chr(10), StripMarkers(Raw))
		If l.Trim <> "" Then res.Add(l.Trim)
	Next
	Dim arr(res.Size) As String
	For i = 0 To res.Size - 1
		arr(i) = res.Get(i)
	Next
	Return arr
End Sub

Private Sub JoinList(Items As List) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 0 To Items.Size - 1
		If i > 0 Then sb.Append(Chr(10))
		sb.Append(Items.Get(i))
	Next
	Return sb.ToString
End Sub
