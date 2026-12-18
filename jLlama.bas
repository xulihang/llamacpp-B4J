B4J=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=8.9
@EndOfDesignText@
' jLlama - translate text with a local GGUF model through llama.cpp.
'
' The llama-4.2.0.jar / jllama.dll bindings are too old to load the
' hunyuan-dense architecture used by Hy-MT3, so the llama.cpp CLI binaries do the work.
'
' Two modes:
'   UseServer = True  (default): keeps llama-server running with the model loaded
'       in memory. Each translation is one HTTP request to 127.0.0.1:ServerPort and the
'       prompt KV cache is reused, so calls after the first are ~0.25s. Call StopServer
'       (or let the app exit) to stop it.
'   UseServer = False: starts llama-completion for every call (slow, ~2.5s per call),
'       kept as a fallback.
'
' The model translates a newline-separated block line by line and keeps the line
' count, so several sentences can be translated in a single request.
'
' All translation methods are ResumableSubs, so the UI thread is never blocked.
'
' Example (local model):
'   Dim tr As jLlama
'   tr.Initialize
'   tr.ModelPath = "C:\Users\xulih\Downloads\Hy-MT3-1.8B-Q4_K_M.gguf"
'   tr.LlamaDir = "C:\Root\llama"   ' folder with llama-server(.exe) / llama-completion(.exe)
'   Wait For (tr.Translate("Hello")) Complete (text As String)
'   If tr.LastError <> "" Then Log(tr.LastError) Else Log(text)
'
' Example (remote OpenAI-compatible API, e.g. DeepSeek): no llama.cpp binaries needed,
' the local server is not started.
'   Dim tr As jLlama
'   tr.Initialize
'   tr.ApiUrl = "https://api.deepseek.com/chat/completions"
'   tr.ApiKey = "sk-..."
'   tr.ApiModel = "deepseek-flash"     ' or "deepseek-v4-pro"
'   Wait For (tr.Translate("Hello")) Complete (text As String)
' Thinking mode of reasoning models (DeepSeek V4 etc.) is disabled by default
' (DisableThinking = True); set DisableThinking = False to keep it.
'
' Target language:
'   tr.TargetLanguage = "en"          ' language code ("zh", "en", "ja", "zh-TW", ...) or English name
'   Wait For (tr.Translate("你好")) Complete (text As String)
'   Wait For (tr.TranslateTo("Hello", "Japanese")) Complete (text As String)   ' per call
' Setting Instruction to a non-empty string overrides the generated instruction for Translate*.
'
' PLaMo 3 Translate (plamo-3-translate-2b-GGUF) is supported natively: ModelFormat "auto"
' detects it from the file name (contains "plamo-3-translate") and switches the prompt to
' the model's PFML3 format. TargetLanguage takes the model's language codes ("zh" maps to
' zh-hans, "zh-TW"/"zh-Hant" to zh-hant, others as in the model README); Terms becomes the
' PFML3 glossary and TargetForm = "plain"/"polite" selects the Japanese style.
' For better pronoun handling when translating Japanese into English, split the text
' into sentences on the caller side (pass one sentence per List item to TranslateAll,
' or one per line to TranslateLines): a long run-on line makes the model merge speakers
' and omitted subjects. SourceLanguage = "ja", Context (scene / speakers) and History
' (previous source/translation pairs) are also available. See README.
'   tr.ModelPath = "C:\...\plamo-3-translate-2b-Q4_K_M.gguf"
'   tr.TargetLanguage = "zh"
'   Wait For (tr.Translate("Hello")) Complete (text As String)
'
' GPU: replace the files in LlamaDir with a GPU build of llama.cpp (e.g. the CUDA or
' Vulkan release archive; GPU binaries/DLLs must sit in the same folder as the exe).
' GPULayers (default 999 = offload as many layers as the GPU memory allows) is passed
' as -ngl; set GPULayers = 0 to force CPU. Changing GPULayers or Threads on a running
' server restarts it on the next translation.
Sub Class_Globals
	' Public settings (set before calling Translate*)
	' Target language for Translate / TranslateAll / TranslateLines: language code ("zh",
	' "en", "ja", "zh-TW", ...) or an English language name ("Chinese"). Converted to an
	' English name for the prompt (see LanguageName).
	Public TargetLanguage As String = "zh"
	' Optional custom instruction prefix. When non-empty it replaces the instruction
	' generated from TargetLanguage (for Translate*; TranslateTo* always uses the
	' language passed to it).
	Public Instruction As String = ""
	' How the local prompt is built:
	'   "auto" (default): PLaMo 3 Translate (ModelPath contains "plamo-3-translate") uses
	'       its native PFML3 prompt; other models use the instruction prompt below.
	'   "plamo": force PFML3 (Instruction is ignored; Terms -> glossary; TargetForm -> form).
	'   "instruct": force the instruction prompt (Hy-MT3 and other instruct models).
	Public ModelFormat As String = "auto"
	' PLaMo only: Japanese output style, "plain" (da/dearu) or "polite" (desu/masu).
	' Only applied when the target language is Japanese.
	Public TargetForm As String = ""
	' PLaMo only: source language code or name (e.g. "ja", "Japanese"). Empty = auto-detect.
	' Marking the source as Japanese helps with short sentences and omitted subjects
	' (pronouns). Needs a concrete TargetLanguage.
	Public SourceLanguage As String = ""
	' PLaMo only: reference context for interpreting the source text, e.g. the surrounding
	' text or a description of the situation / speakers ("女の子が友達のあかねに話して
	' います。おねーちゃんはあたしの姉です。"). Helps resolve omitted subjects and pronouns.
	Public Context As String = ""
	' PLaMo only: previous source/translation pairs, a List of Array As String(source,
	' translation) in document order. Lets the model follow earlier word choices, names
	' and pronouns when translating a document paragraph by paragraph. Put only the
	' translation body in each pair (no prompt/stop tokens).
	Public History As List
	' Optional terminology: a Map of source term -> target term (e.g. "Dragon" -> "巨龙").
	' When non-empty, the Hy-MT3 prompt uses the model card terminology format (see
	' BuildTermsPrompt); PLaMo models use the PFML3 glossary element instead (see
	' BuildPlamoPrompt).
	Public Terms As Map
	Public LlamaDir As String = ""
	Public ModelPath As String = ""
	' Remote OpenAI-compatible API (e.g. DeepSeek). When ApiUrl is non-empty, requests
	' go to ApiUrl instead of the local llama-server (put the full chat completions
	' URL, e.g. "https://api.deepseek.com/chat/completions").
	Public ApiUrl As String = ""
	Public ApiKey As String = ""
	Public ApiModel As String = "deepseek-flash"
	' Send "thinking":{"type":"disabled"} in API requests (DeepSeek V4 models support
	' it; other servers ignore unknown fields, or set this to False for them).
	Public DisableThinking As Boolean = True
	' Max output tokens for API requests (0 = automatic from input length).
	Public ApiMaxTokens As Int = 0
	' Local server only: start llama-server with --reasoning off so thinking models
	' (e.g. Qwen3.5) answer without reasoning. Needs llama.cpp b13413+; ignored by
	' non-thinking models. Changing it restarts the server on the next translation.
	Public DisableLocalThinking As Boolean = True
	Public Threads As Int = 8
	' Default: offload everything the GPU can hold (only active with a GPU-enabled
	' llama.cpp build; CPU-only builds just ignore it). Set to 0 to force CPU.
	Public GPULayers As Int = 999
	Public TimeoutMs As Long = 600000
	Public MaxTokens As Int = 0 ' 0 = automatic from input length
	Public UseServer As Boolean = True
	Public ServerPort As Int = 18080
	Public CtxSize As Int = 4096
	' Results of the last call
	Public LastError As String
	Public LastStdOut As String
	Public LastStdErr As String
	Public Running As Boolean
	Public ServerRunning As Boolean
	' True when ServerRunning was found already running on ServerPort (left over from
	' a crashed/force-killed previous run) and we are reusing it instead of restarting.
	Public AdoptedServer As Boolean
	Private sh As Shell
	Private serverShell As Shell
	Private startedWithGPULayers As Int
	Private startedWithThreads As Int
	Private startedWithNoThinking As Boolean
End Sub

'Initializes the object. You can add parameters to this method if needed.
Public Sub Initialize
	If IsWindows Then
		LlamaDir = "C:\Root\llama"
		ModelPath = "C:\Users\xulih\Downloads\Hy-MT3-1.8B-Q4_K_M.gguf"
	Else
		' Linux / macOS: expect a "llama" folder next to the jar and the model beside it.
		LlamaDir = File.Combine(File.DirApp, "llama")
		ModelPath = File.Combine(File.DirApp, "Hy-MT3-1.8B-Q4_K_M.gguf")
	End If
	Dim jo As JavaObject
	jo.InitializeStatic("java.lang.Runtime")
	Dim rt As Object = jo.RunMethod("getRuntime", Null)
	Dim joRt As JavaObject = rt
	Dim t As Int = joRt.RunMethod("availableProcessors", Null)
	If t < 1 Then t = 1
	If t > 8 Then t = 8
	Threads = t
End Sub

' Starts llama-server (if not running) and waits until the model is loaded and
' /health returns 200. Takes about 2-4 seconds on first call. Returns True on success.
'
' If a llama-server left over from a crashed/force-killed previous run is already
' listening on ServerPort:
'   - same model  -> it is taken over and reused (AdoptedServer = True)
'   - other model -> that process is killed and a fresh server is started
' If the port is used by something that is not llama-server, it returns False.
Public Sub StartServer As ResumableSub
	If ServerRunning Then
		' Make sure a server we started earlier is still alive.
		Wait For (ProbeHealth) Complete (h As Boolean)
		If h Then
			' A server we started ourselves (not adopted) is restarted when GPU layers
			' or threads changed, so those settings take effect at runtime.
			If AdoptedServer = False And (startedWithGPULayers <> GPULayers Or startedWithThreads <> Threads Or startedWithNoThinking <> DisableLocalThinking) Then
				StopServer
			Else
				Return True
			End If
		Else
			ServerRunning = False
			AdoptedServer = False
		End If
	End If
	Dim exeName As String = ExeFileName("llama-server")
	Dim exe As String = File.Combine(LlamaDir, exeName)
	If File.Exists(LlamaDir, exeName) = False Then
		LastError = exeName & " not found: " & exe
		Return False
	End If
	MakeExecutable(exe)
	Dim parent As String = File.GetFileParent(ModelPath)
	Dim name As String = File.GetName(ModelPath)
	If File.Exists(parent, name) = False Then
		LastError = "model file not found: " & ModelPath
		Return False
	End If

	' Clean up before starting: is something already on ServerPort?
	Wait For (ProbePort) Complete (portState As String)
	If portState = "ready" Then
		Wait For (GetServedModel) Complete (existingModel As String)
		If SameFile(existingModel, ModelPath) Then
			AdoptedServer = True
			ServerRunning = True
			LastError = ""
			Return True
		Else
			' A llama-server with a different model is holding the port: kill it.
			If KillPortOwner = False Then
				LastError = "port " & ServerPort & " is in use by another llama-server (model: " & existingModel & ")"
				Return False
			End If
			Sleep(500)
		End If
	Else If portState = "loading" Then
		' Someone is loading a model right now; wait for it and then apply the same check.
		Dim deadline0 As Long = DateTime.Now + 60000
		Do While DateTime.Now < deadline0
			Sleep(500)
			Wait For (ProbeHealth) Complete (h2 As Boolean)
			If h2 Then Exit
		Loop
		Wait For (ProbePort) Complete (portState2 As String)
		If portState2 = "ready" Then
			Wait For (GetServedModel) Complete (existingModel2 As String)
			If SameFile(existingModel2, ModelPath) Then
				AdoptedServer = True
				ServerRunning = True
				LastError = ""
				Return True
			Else
				If KillPortOwner = False Then
					LastError = "port " & ServerPort & " is in use by another llama-server (model: " & existingModel2 & ")"
					Return False
				End If
				Sleep(500)
			End If
		End If
	Else If portState = "busy" Then
		LastError = "port " & ServerPort & " is in use by another program (not llama-server); change ServerPort"
		Return False
	End If

	AdoptedServer = False
	Dim sCtx As String = CtxSize
	Dim sGpu As String = GPULayers
	Dim sThreads As String = Threads
	Dim sPort As String = ServerPort
	Dim args As List
	args.Initialize
	args.Add("-m")
	args.Add(ModelPath)
	args.Add("-c")
	args.Add(sCtx)
	args.Add("-np")
	args.Add("1")
	args.Add("-ngl")
	args.Add(sGpu)
	args.Add("-t")
	args.Add(sThreads)
	args.Add("--host")
	args.Add("127.0.0.1")
	args.Add("--port")
	args.Add(sPort)
	args.Add("--no-webui")
	args.Add("--log-disable")
	If DisableLocalThinking Then
		args.Add("--reasoning")
		args.Add("off")
	End If
	' Reinitialize with the current exe/args (overwrites the previous ones).
	serverShell.InitializeDoNotHandleQuotes("serverShell", exe, args)
	serverShell.WorkingDirectory = LlamaDir
	serverShell.Run(-1)

	' Wait for the model to load (first /health answers 503 while loading).
	Dim deadline As Long = DateTime.Now + 120000
	Do While DateTime.Now < deadline
		Sleep(250)
		Wait For (ProbeHealth) Complete (healthy As Boolean)
		If healthy Then
			ServerRunning = True
			startedWithGPULayers = GPULayers
			startedWithThreads = Threads
			startedWithNoThinking = DisableLocalThinking
			LastError = ""
			Return True
		End If
	Loop
	LastError = "llama-server did not become ready within 120 seconds"
	StopServer
	Return False
End Sub

' Stops the llama-server process (ours, or an adopted leftover one).
Public Sub StopServer
	Dim killed As Boolean = False
	' Keep the Shell object itself: setting it to Null leaves an uninitialized wrapper
	' behind, which can't be initialized again. IsInitialized tells whether it holds
	' a process we started.
	If serverShell <> Null Then
		If serverShell.IsInitialized Then
			Try
				serverShell.KillProcess
				killed = True
			Catch
				Log(LastException)
			End Try
		End If
	End If
	Dim wasRunning As Boolean = ServerRunning
	If killed = False And AdoptedServer Then
		' We only adopted it, so no Shell handle: find the PID by port and kill it.
		KillPortOwner
	Else If killed And wasRunning Then
		' KillProcess can leave the process alive (seen in plain-jar runs). Give the
		' process a moment to exit, then force-kill it by PID if it still holds the port.
		Dim pid As Int = 0
		Dim deadline As Long = DateTime.Now + 2000
		Do While DateTime.Now < deadline
			Sleep(200)
			pid = FindPortPid
			If pid = 0 Then Exit
		Loop
		If pid <> 0 Then KillPortOwner
	End If
	AdoptedServer = False
	ServerRunning = False
End Sub

' True if http://127.0.0.1:ServerPort/health answers 200.
Private Sub ProbeHealth As ResumableSub
	Dim job As HttpJob
	job.Initialize("", Me)
	job.Download("http://127.0.0.1:" & ServerPort & "/health")
	Wait For (job) JobDone(job As HttpJob)
	Dim ok As Boolean = job.Success
	job.Release
	Return ok
End Sub

' Classifies what is on ServerPort: "ready" (llama-server, 200), "loading" (llama-server
' still loading, 503), "free" (nothing listening) or "busy" (something else).
Private Sub ProbePort As ResumableSub
	Dim job As HttpJob
	job.Initialize("", Me)
	job.Download("http://127.0.0.1:" & ServerPort & "/health")
	Wait For (job) JobDone(job As HttpJob)
	Dim res As String = "free"
	If job.Success Then
		res = "ready"
	Else If job.Response <> Null Then
		Dim code As Int = job.Response.StatusCode
		If code = 503 Then
			res = "loading"
		Else If code > 0 Then
			' Some other HTTP server answered on this port (404, 401, ...).
			res = "busy"
		End If
		' code = 0 means the connection failed: nothing is listening.
	End If
	job.Release
	Return res
End Sub

' Returns the model path served by the llama-server on ServerPort ("" if unknown).
' llama-server's /v1/models reports {"models":[{"name":"<path>",...}]}.
Private Sub GetServedModel As ResumableSub
	Dim job As HttpJob
	job.Initialize("", Me)
	job.Download("http://127.0.0.1:" & ServerPort & "/v1/models")
	Wait For (job) JobDone(job As HttpJob)
	Dim model As String = ""
	If job.Success Then
		Dim body As String = job.GetString
		Dim key As String = """name"":"""
		Dim p As Int = body.IndexOf(key)
		If p >= 0 Then
			p = p + key.Length
			Dim e As Int = body.SubString(p).IndexOf("""")
			If e > 0 Then model = body.SubString2(p, p + e)
		End If
	End If
	job.Release
	Return model
End Sub

' Compares file paths as paths of the current OS: Windows/macOS are case-insensitive
' (and Windows accepts both slash styles), Linux is case-sensitive.
Private Sub SameFile(A As String, B As String) As Boolean
	If A = "" Or B = "" Then Return False
	Dim na As String = A.Replace("\", "/")
	Dim nb As String = B.Replace("\", "/")
	If IsLinux = False Then
		na = na.ToLowerCase
		nb = nb.ToLowerCase
	End If
	Return na = nb
End Sub

' Finds the PID listening on ServerPort (0 if none). Synchronous (~50ms).
Private Sub FindPortPid As Int
	If IsWindows Then Return FindPortPidWindows
	If IsMac Then Return FindPortPidMac
	Return FindPortPidLinux
End Sub

Private Sub FindPortPidWindows As Int
	Dim pid As Int = 0
	Dim shl As Shell
	shl.Initialize("ns", "netstat", Array("-ano", "-p", "TCP"))
	Dim res As ShellSyncResult = shl.RunSynchronous(5000)
	If res.Success Then
		Dim needle As String = "127.0.0.1:" & ServerPort
		For Each line As String In Regex.Split(Chr(10), res.StdOut.Replace(Chr(13), ""))
			Dim l As String = line.Trim
			If l.StartsWith("TCP") And l.Contains(needle & " ") And l.Contains("LISTENING") Then
				Dim parts() As String = Regex.Split("\s+", l)
				If parts.Length > 0 Then pid = parts(parts.Length - 1)
			End If
		Next
	End If
	Return pid
End Sub

' macOS: lsof (always installed, "lsof -t" prints just the PID).
Private Sub FindPortPidMac As Int
	Dim res As ShellSyncResult = RunToolSync("/usr/sbin/lsof|lsof", Array("-nP", "-iTCP:" & ServerPort, "-sTCP:LISTEN", "-t"))
	If res <> Null And res.Success Then
		For Each line As String In Regex.Split(Chr(10), res.StdOut.Replace(Chr(13), ""))
			Dim l As String = line.Trim
			If IsDigits(l) Then Return l
		Next
	End If
	Return 0
End Sub

' Linux: "ss -ltnp" (iproute2, standard on most distributions). Lines look like:
'   LISTEN 0 4096 127.0.0.1:18080 0.0.0.0:* users:(("llama-server",pid=12345,fd=9))
' Falls back to lsof if ss is not installed.
Private Sub FindPortPidLinux As Int
	Dim res As ShellSyncResult = RunToolSync("/usr/sbin/ss|/usr/bin/ss|/sbin/ss|/bin/ss|ss", Array("-ltnp"))
	If res <> Null And res.Success Then
		Dim needle As String = "127.0.0.1:" & ServerPort
		For Each line As String In Regex.Split(Chr(10), res.StdOut.Replace(Chr(13), ""))
			Dim l As String = line.Trim
			If l.Contains(needle) And l.Contains("pid=") Then
				Dim m As Matcher = Regex.Matcher("pid=(\d+)", l)
				If m.Find Then Return m.Group(1)
			End If
		Next
	End If
	Dim r2 As ShellSyncResult = RunToolSync("/usr/sbin/lsof|lsof", Array("-nP", "-iTCP:" & ServerPort, "-sTCP:LISTEN", "-t"))
	If r2 <> Null And r2.Success Then
		For Each line As String In Regex.Split(Chr(10), r2.StdOut.Replace(Chr(13), ""))
			Dim l As String = line.Trim
			If IsDigits(l) Then Return l
		Next
	End If
	Return 0
End Sub

' Runs a command synchronously, trying each "|"-separated candidate path until
' one exists and succeeds. Used for OS tools that may live outside the PATH of a
' GUI-launched app (found not via a login shell).
Private Sub RunToolSync(Candidates As String, Args As List) As ShellSyncResult
	Dim last As ShellSyncResult = Null
	For Each exe As String In Regex.Split("|", Candidates)
		Try
			Dim shl As Shell
			shl.Initialize("tool", exe, Args)
			Dim r As ShellSyncResult = shl.RunSynchronous(5000)
			If r.Success Then Return r
			last = r
		Catch
			' not found: try the next candidate
		End Try
	Next
	Return last
End Sub

Private Sub IsDigits(S As String) As Boolean
	If S = "" Then Return False
	Dim m As Matcher = Regex.Matcher("^[0-9]+$", S)
	Return m.Find
End Sub

' Kills the llama-server process listening on ServerPort. Returns True if a
' llama-server process was found and killed (or nothing was listening).
' Synchronous, so it also works from MainForm_CloseRequest while the app exits.
Private Sub KillPortOwner As Boolean
	Dim pid As Int = FindPortPid
	If pid = 0 Then Return True
	If IsWindows Then
		' Only kill it if it really is llama-server.exe.
		Dim shl As Shell
		shl.Initialize("tl", "tasklist", Array("/FI", "PID eq " & pid, "/FO", "CSV", "/NH"))
		Dim r1 As ShellSyncResult = shl.RunSynchronous(5000)
		If r1.StdOut.ToLowerCase.Contains("llama-server.exe") = False Then Return False
		Dim sPid As String = pid
		Dim shk As Shell
		shk.Initialize("tk", "taskkill", Array("/F", "/PID", sPid))
		Dim r2 As ShellSyncResult = shk.RunSynchronous(5000)
		Return r2.Success And r2.ExitCode = 0
	End If
	' Linux / macOS: check the process command, then kill it.
	Dim sPid2 As String = pid
	Dim rp As ShellSyncResult = RunToolSync("/bin/ps|/usr/bin/ps|ps", Array("-p", sPid2, "-o", "comm="))
	If rp = Null Then Return False
	If rp.Success = False Or rp.StdOut.ToLowerCase.Contains("llama-server") = False Then Return False
	Dim rk As ShellSyncResult = RunToolSync("/bin/kill|/usr/bin/kill|kill", Array("-9", sPid2))
	If rk = Null Then Return False
	Return rk.Success And rk.ExitCode = 0
End Sub

' Platform executable suffix: llama-server.exe on Windows, llama-server elsewhere.
Public Sub ExeFileName(Base As String) As String
	If IsWindows Then Return Base & ".exe"
	Return Base
End Sub

' Makes sure the binary is executable (needed on Linux/macOS when unpacked from a zip
' that lost the permission bit).
Private Sub MakeExecutable(Path As String)
	If IsWindows Then Return
	Try
		Dim f As JavaObject
		f.InitializeNewInstance("java.io.File", Array(Path))
		f.RunMethod("setExecutable", Array(True))
	Catch
		Log(LastException)
	End Try
End Sub

Public Sub IsWindows As Boolean
	Return GetSystemProperty("os.name", "").ToLowerCase.Contains("win")
End Sub

Public Sub IsMac As Boolean
	Return GetSystemProperty("os.name", "").ToLowerCase.Contains("mac")
End Sub

Public Sub IsLinux As Boolean
	Return IsWindows = False And IsMac = False
End Sub

' Instruction prefix for a target language: "Translate the following segment into
' <English language name>, without additional explanation："
Private Sub InstructionFor(Language As String) As String
	Dim name As String = LanguageName(Language)
	If name = "" Then name = "Chinese"
	Return "Translate the following segment into " & name & ", without additional explanation："
End Sub

' Builds the full prompt: instruction + separator + text.
'   - Instruction set (custom)        -> Instruction & Sep & Text
'   - Terms set                        -> Hy-MT3 terminology format (see BuildTermsPrompt)
'   - otherwise                        -> InstructionFor(Language) & Sep & Text
Private Sub BuildPrompt(Language As String, Text As String, Sep As String) As String
	If IsPlamoModel Then Return BuildPlamoPrompt(Language, Text)
	If Instruction <> "" Then Return Instruction & Sep & Text
	If Terms <> Null Then
		If Terms.IsInitialized Then
			If Terms.Size > 0 Then Return BuildTermsPrompt(Language, Text)
		End If
	End If
	Return InstructionFor(Language) & Sep & Text
End Sub

' True when the local model uses the PLaMo 3 Translate PFML3 prompt format.
Private Sub IsPlamoModel As Boolean
	Dim f As String = ModelFormat.Trim.ToLowerCase
	If f = "plamo" Then Return True
	If f = "instruct" Then Return False
	Dim p As String = ModelPath.ToLowerCase
	Return p.Contains("plamo-3-translate") Or p.Contains("plamo3-translate")
End Sub

' PLaMo 3 Translate native PFML3 prompt (from the model README):
'   <|plamo:tag|>dataset<|plamo:msg|>translation
'   [<|plamo:tag|>context<|plamo:msg|>{context}]
'   [<|plamo:tag|>input[<|plamo:key|>lang<|plamo:val|>{src}]<|plamo:msg|>{source}
'    <|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>{code}<|plamo:msg|>{translation}]...   (History)
'   [<|plamo:tag|>glossary<|plamo:index|>{source}<|plamo:item|>{target} ...]
'   <|plamo:tag|>input[<|plamo:key|>lang<|plamo:val|>{src}]<|plamo:msg|>{text}
'   <|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>{code}[<|plamo:key|>form<|plamo:val|>{form}]<|plamo:msg|>
' The translation is generated right after the final <|plamo:msg|>. The prompt contains
' no line breaks (llama.cpp adds the BOS token itself). Order follows the README:
' context right after dataset, then history pairs, glossary immediately before the
' current input.
Private Sub BuildPlamoPrompt(Language As String, Text As String) As String
	Dim code As String = PlamoLanguageCode(Language)
	Dim src As String = ""
	If SourceLanguage.Trim <> "" Then src = PlamoLanguageCode(SourceLanguage)
	Dim sb As StringBuilder
	sb.Initialize
	sb.Append("<|plamo:tag|>dataset<|plamo:msg|>translation")
	If Context.Trim <> "" Then
		sb.Append("<|plamo:tag|>context<|plamo:msg|>").Append(Context)
	End If
	If History <> Null Then
		If History.IsInitialized Then
			For i = 0 To History.Size - 1
				Dim pair() As String = History.Get(i)
				If pair <> Null Then
					If pair.Length >= 2 Then
						If pair(0).Trim <> "" And pair(1).Trim <> "" Then
							sb.Append("<|plamo:tag|>input")
							If src <> "" Then sb.Append("<|plamo:key|>lang<|plamo:val|>").Append(src)
							sb.Append("<|plamo:msg|>").Append(pair(0))
							sb.Append("<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>").Append(code).Append("<|plamo:msg|>").Append(pair(1))
						End If
					End If
				End If
			Next
		End If
	End If
	If Terms <> Null Then
		If Terms.IsInitialized Then
			If Terms.Size > 0 Then
				Dim hasTerm As Boolean = False
				For Each k As Object In Terms.Keys
					Dim v As Object = Terms.Get(k)
					If k <> Null And v <> Null Then
						Dim ks As String = k
						Dim vs As String = v
						ks = ks.Trim
						vs = vs.Trim
						If ks <> "" And vs <> "" Then
							If hasTerm = False Then sb.Append("<|plamo:tag|>glossary")
							hasTerm = True
							sb.Append("<|plamo:index|>").Append(ks).Append("<|plamo:item|>").Append(vs)
						End If
					End If
				Next
			End If
		End If
	End If
	sb.Append("<|plamo:tag|>input")
	If src <> "" Then sb.Append("<|plamo:key|>lang<|plamo:val|>").Append(src)
	sb.Append("<|plamo:msg|>").Append(Text)
	sb.Append("<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>").Append(code)
	If code = "ja" Then
		Dim fm As String = TargetForm.Trim.ToLowerCase
		If fm = "plain" Or fm = "polite" Then
			sb.Append("<|plamo:key|>form<|plamo:val|>").Append(fm)
		End If
	End If
	sb.Append("<|plamo:msg|>")
	Return sb.ToString
End Sub

' Converts a language code or English name to a PLaMo 3 Translate language code.
' "zh"/"zh-CN"/"zh-SG" -> zh-hans, "zh-TW"/"zh-HK"/"zh-MO" -> zh-hant; other codes
' ("ja", "en", "fr", ...) are returned lowercased. Names ("Chinese", "Japanese",
' "Traditional Chinese", ...) are matched through Java Locale, like LanguageName.
Private Sub PlamoLanguageCode(Language As String) As String
	Dim c As String = Language.Trim
	If c = "" Then c = "zh"
	If LooksLikeLanguageCode(c) Then
		Dim tag As String = c.Replace("_", "-").ToLowerCase
		If tag = "zh" Or tag.StartsWith("zh-cn") Or tag.StartsWith("zh-sg") Or tag.StartsWith("zh-hans") Then Return "zh-hans"
		If tag.StartsWith("zh-tw") Or tag.StartsWith("zh-hk") Or tag.StartsWith("zh-mo") Or tag.StartsWith("zh-hant") Then Return "zh-hant"
		If tag = "ja-jp" Then Return "ja"
		If tag.StartsWith("en-") Then Return "en"
		Return tag
	End If
	Dim lt As String = c.ToLowerCase
	Select Case lt
		Case "chinese", "simplified chinese", "chinese simplified", "chinese (simplified)"
			Return "zh-hans"
		Case "traditional chinese", "chinese traditional", "chinese (traditional)"
			Return "zh-hant"
	End Select
	' "Japanese" -> "ja", "French" -> "fr", ... via Java Locale display names.
	Try
		Dim localeCls As JavaObject
		localeCls.InitializeStatic("java.util.Locale")
		Dim en As Object = localeCls.GetField("ENGLISH")
		For Each code As String In PlamoLanguageCodes
			Dim loc As JavaObject = localeCls.RunMethod("forLanguageTag", Array(code))
			Dim name As String = loc.RunMethod("getDisplayLanguage", Array(en))
			If name <> "" And name.ToLowerCase = lt Then Return code
		Next
	Catch
		Log(LastException)
	End Try
	Return c.Replace("_", "-").ToLowerCase
End Sub

' Language codes supported by PLaMo 3 Translate (from the model README).
Private Sub PlamoLanguageCodes As String()
	Return Array As String("ja", "en", "zh-hans", "zh-hant", "ko", "ar", "az", "be", "bg", "bn", "ca", "ceb", "de", "es", "et", "eu", "fa", "fr", "gu", "he", "hi", "hr", "hu", "hy", "id", "it", "jv", "ka", "kk", "km", "lt", "lv", "ml", "mr", "ms", "my", "ne", "nl", "pa", "pl", "ru", "si", "sk", "sl", "sr", "sw", "ta", "te", "th", "tl", "ur", "uz", "vi")
End Sub

' Hy-MT3 terminology prompt (from the model card "Terminology" section):
'   Reference the following translations:
'   {term} translates to {translation}
'
'   Translate the following text into {target_lang}. Note that you must ONLY output
'   the translated result without any additional explanation:
'
'   {text}
Private Sub BuildTermsPrompt(Language As String, Text As String) As String
	Dim name As String = LanguageName(Language)
	If name = "" Then name = "Chinese"
	Dim sb As StringBuilder
	sb.Initialize
	sb.Append("Reference the following translations:")
	For Each k As Object In Terms.Keys
		Dim v As Object = Terms.Get(k)
		If k <> Null And v <> Null Then
			Dim ks As String = k
			Dim vs As String = v
			ks = ks.Trim
			vs = vs.Trim
			If ks <> "" And vs <> "" Then
				sb.Append(Chr(10)).Append(ks).Append(" translates to ").Append(vs)
			End If
		End If
	Next
	sb.Append(Chr(10)).Append(Chr(10))
	sb.Append("Translate the following text into ").Append(name).Append(". Note that you must ONLY output the translated result without any additional explanation:")
	sb.Append(Chr(10)).Append(Chr(10))
	sb.Append(Text)
	Return sb.ToString
End Sub

' Converts a language code ("zh", "en", "ja", "zh-TW", "zh_CN", "pt-BR", ...) to the
' English language name used in the instruction ("Chinese", "English", "Japanese",
' "Traditional Chinese", "Portuguese", ...). A value that is not a language code
' (for example "French" or "Brazilian Portuguese") is returned unchanged.
Public Sub LanguageName(Language As String) As String
	Dim c As String = Language.Trim
	If c = "" Then Return ""
	If LooksLikeLanguageCode(c) = False Then Return c
	Dim tag As String = c.Replace("_", "-")
	Dim lt As String = tag.ToLowerCase
	If lt = "zh" Or lt.StartsWith("zh-") Then
		' Java's Locale reports all Chinese variants as just "Chinese"; tell traditional
		' apart because the model treats the two differently.
		If lt = "zh-hant" Or lt.StartsWith("zh-hant-") Or lt = "zh-tw" Or lt.StartsWith("zh-tw-") Or lt = "zh-hk" Or lt = "zh-mo" Or lt = "zh-cht" Then
			Return "Traditional Chinese"
		End If
		Return "Chinese"
	End If
	Try
		Dim localeCls As JavaObject
		localeCls.InitializeStatic("java.util.Locale")
		Dim en As Object = localeCls.GetField("ENGLISH")
		Dim loc As JavaObject = localeCls.RunMethod("forLanguageTag", Array(tag))
		Dim name As String = loc.RunMethod("getDisplayLanguage", Array(en))
		If name <> "" And name.ToLowerCase <> "und" And name.ToLowerCase <> lt Then
			Return name
		End If
	Catch
		Log(LastException)
	End Try
	' Unknown code: pass it through as-is.
	Return c
End Sub

' True if the string looks like a BCP-47 language code or tag: 1-3 short parts of
' 2-4 ASCII letters (or a 3-digit numeric region), separated by "-" or "_".
Private Sub LooksLikeLanguageCode(S As String) As Boolean
	Dim parts() As String = Regex.Split("[-_]", S)
	If parts.Length < 1 Or parts.Length > 3 Then Return False
	For Each p As String In parts
		Dim letters As Matcher = Regex.Matcher("^[A-Za-z]{2,4}$", p)
		Dim digits As Matcher = Regex.Matcher("^[0-9]{3}$", p)
		If letters.Find = False And digits.Find = False Then Return False
	Next
	Return True
End Sub

' Translates a single sentence into TargetLanguage (the sentence is wrapped with the
' instruction prefix). Returns the translation, or "" on failure (see LastError).
Public Sub Translate(Sentence As String) As ResumableSub
	Dim prompt As String = BuildPrompt(TargetLanguage, Sentence, "")
	Wait For (RunPrompt(prompt)) Complete (text As String)
	Return text
End Sub

' Translates a single sentence into the given language ("zh", "en", "ja", "zh-TW",
' "French", ...). Returns the translation, or "" on failure (see LastError).
Public Sub TranslateTo(Sentence As String, Language As String) As ResumableSub
	Dim prompt As String = BuildPrompt(Language, Sentence, "")
	Wait For (RunPrompt(prompt)) Complete (text As String)
	Return text
End Sub

' Translates a single prompt as-is (no instruction prefix is added).
' Returns the translation, or "" on failure (see LastError).
Public Sub TranslateRaw(Prompt As String) As ResumableSub
	Wait For (RunPrompt(Prompt)) Complete (text As String)
	Return text
End Sub

' Translates several independent sentences (one per list item). All lines are sent
' as one newline-separated block, so the whole batch costs a single request.
' A sentence may itself contain newlines: it is split into its lines, translated
' with the rest of the batch, then merged back (lines joined by Chr(10)).
' Returns a List with one translation per input sentence in the same order, or
' Null on failure (see LastError).
Public Sub TranslateAll(Sentences As List) As ResumableSub
	Wait For (TranslateAllImpl(Sentences, TargetLanguage)) Complete (res As List)
	Return res
End Sub

' Same as TranslateAll, into the given language.
Public Sub TranslateAllTo(Sentences As List, Language As String) As ResumableSub
	Wait For (TranslateAllImpl(Sentences, Language)) Complete (res As List)
	Return res
End Sub

Private Sub TranslateAllImpl(Sentences As List, Language As String) As ResumableSub
	Dim out As List
	out.Initialize
	If Sentences.Size = 0 Then Return out

	' Split every sentence into non-blank lines, remembering how many lines each
	' input sentence has so the results can be merged back into the same shape.
	Dim lineCounts(Sentences.Size) As Int
	Dim allLines As List
	allLines.Initialize
	For i = 0 To Sentences.Size - 1
		Dim sent As String = Sentences.Get(i)
		Dim lines() As String = SplitNonBlankLines(sent)
		lineCounts(i) = lines.Length
		For Each l As String In lines
			allLines.Add(l)
		Next
	Next

	Dim translated As List
	translated.Initialize
	If allLines.Size > 0 Then
		Dim prompt As String = BuildPrompt(Language, JoinList(allLines), Chr(10))
		Wait For (RunPrompt(prompt)) Complete (text As String)
		Dim outLines() As String = Null
		If LastError = "" Then
			Dim lines2() As String = SplitText(text)
			If lines2.Length = allLines.Size Then outLines = lines2
		End If
		If outLines <> Null Then
			For Each o As String In outLines
				translated.Add(o)
			Next
		Else
			' Block run failed or line count mismatch: translate line by line.
			For Each l As String In allLines
				Dim p As String = BuildPrompt(Language, l, "")
				Wait For (RunPrompt(p)) Complete (one As String)
				If LastError <> "" Then Return Null
				translated.Add(one)
			Next
		End If
	End If

	' Merge the translated lines back into one string per input sentence.
	Dim k As Int = 0
	For i = 0 To Sentences.Size - 1
		Dim n As Int = lineCounts(i)
		If n = 0 Then
			Dim sent2 As String = Sentences.Get(i)
			out.Add(sent2)
		Else
			Dim sb As StringBuilder
			sb.Initialize
			For j = 0 To n - 1
				If j > 0 Then sb.Append(Chr(10))
				sb.Append(translated.Get(k))
				k = k + 1
			Next
			out.Add(sb.ToString)
		End If
	Next
	Return out
End Sub

' Normalizes line endings (CRLF / CR -> LF) and returns the non-blank trimmed lines.
Private Sub SplitNonBlankLines(Text As String) As String()
	Dim normalized As String = Text
	normalized = normalized.Replace(Chr(13) & Chr(10), Chr(10))
	normalized = normalized.Replace(Chr(13), Chr(10))
	Dim res As List
	res.Initialize
	For Each l As String In Regex.Split(Chr(10), normalized)
		If l.Trim <> "" Then res.Add(l)
	Next
	Dim arr(res.Size) As String
	For i = 0 To res.Size - 1
		arr(i) = res.Get(i)
	Next
	Return arr
End Sub

' Translates a multi-line text and keeps its line structure (blank lines stay
' blank). All non-blank lines are translated in a single request; if the
' model's output line count does not match, it falls back to one run per line.
' Returns the translated text, or Null on failure (see LastError).
Public Sub TranslateLines(Text As String) As ResumableSub
	Wait For (TranslateLinesImpl(Text, TargetLanguage)) Complete (res As String)
	Return res
End Sub

' Same as TranslateLines, into the given language.
Public Sub TranslateLinesTo(Text As String, Language As String) As ResumableSub
	Wait For (TranslateLinesImpl(Text, Language)) Complete (res As String)
	Return res
End Sub

Private Sub TranslateLinesImpl(Text As String, Language As String) As ResumableSub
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

	Dim prompt As String = BuildPrompt(Language, JoinList(nonBlank), Chr(10))
	Wait For (RunPrompt(prompt)) Complete (resText As String)
	Dim translated As List
	If LastError = "" Then
		Dim outLines() As String = SplitText(resText)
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
			Dim p As String = BuildPrompt(Language, l, "")
			Wait For (RunPrompt(p)) Complete (one As String)
			If LastError <> "" Then Return Null
			translated.Add(one)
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

' Runs one translation (server or CLI depending on UseServer).
' Returns the cleaned translation text; sets LastError on failure.
Private Sub RunPrompt(Prompt As String) As ResumableSub
	LastError = ""
	LastStdOut = ""
	LastStdErr = ""
	If ApiUrl.Trim <> "" Then
		Wait For (CallApi(Prompt)) Complete (text As String)
		If LastError <> "" Then Return ""
		Return CleanOne(text, Prompt)
	End If
	If UseServer Then
		Wait For (StartServer) Complete (ok As Boolean)
		If ok = False Then Return ""
		Wait For (WaitForChat(Prompt)) Complete (text As String)
		If LastError <> "" Then Return ""
		Return text
	End If
	' CLI fallback: llama-completion per call.
	Wait For (RunCli(Prompt)) Complete (ok As Boolean)
	If ok = False Then Return ""
	Return CleanOne(LastStdOut, Prompt)
End Sub

' Sends one chat completion request to a remote OpenAI-compatible API (ApiUrl).
' Returns the assistant content; sets LastError on failure. reasoning_content is
' ignored, so reasoning models work even when thinking is not disabled.
Private Sub CallApi(Prompt As String) As ResumableSub
	Dim maxTok As Int = ApiMaxTokens
	If maxTok <= 0 Then maxTok = CalcMaxTokens(Prompt.Length)
	Dim sb As StringBuilder
	sb.Initialize
	sb.Append("{""model"":").Append(JsonStr(ApiModel))
	sb.Append(",""messages"":[{""role"":""user"",""content"":").Append(JsonStr(Prompt)).Append("}]")
	If DisableThinking Then
		sb.Append(",""thinking"":{""type"":""disabled""}")
		sb.Append(",""chat_template_kwargs"":{""enable_thinking"":false}")
	End If
	If maxTok > 0 Then sb.Append(",""max_tokens"":").Append(maxTok)
	sb.Append("}")
	Dim job As HttpJob
	job.Initialize("", Me)
	job.PostString(ApiUrl.Trim, sb.ToString)
	job.GetRequest.SetContentType("application/json; charset=utf-8")
	If ApiKey.Trim <> "" Then job.GetRequest.SetHeader("Authorization", "Bearer " & ApiKey.Trim)
	job.GetRequest.Timeout = TimeoutMs
	Wait For (job) JobDone(job As HttpJob)
	If job.Success = False Then
		' On HTTP errors (4xx/5xx) GetString throws, so build the message from the
		' response without reading the body.
		Dim code As Int = 0
		If job.Response <> Null Then code = job.Response.StatusCode
		LastError = "API request failed (HTTP " & code & "): " & job.ErrorMessage
		job.Release
		Return ""
	End If
	Dim resp As String = job.GetString
	LastStdOut = resp
	job.Release
	Dim text As String = ExtractContent(resp)
	If text = Null Then
		LastError = "unexpected API response: " & resp
		Return ""
	End If
	Return text.Trim
End Sub

' Sends one chat completion request to the running llama-server.
Private Sub WaitForChat(Prompt As String) As ResumableSub
	Dim maxTok As Int = CalcMaxTokens(Prompt.Length)
	Dim body As String
	If IsPlamoModel Then
		' PLaMo 3 Translate: greedy decoding and the model's stop tokens (model README).
		' The PFML3 prompt in the user message is passed through verbatim by the chat template.
		body = "{""messages"":[{""role"":""user"",""content"":" & JsonStr(Prompt) & "}],""n_predict"":" & maxTok & ",""temperature"":0,""stop"":[""<|plamo:tag|>"",""<|plamo:bos|>""]}"
	Else
		body = "{""messages"":[{""role"":""user"",""content"":" & JsonStr(Prompt) & "}],""n_predict"":" & maxTok & ",""temperature"":0.7,""top_p"":0.8,""top_k"":20,""repeat_penalty"":1.05}"
	End If
	Dim job As HttpJob
	job.Initialize("", Me)
	job.PostString("http://127.0.0.1:" & ServerPort & "/v1/chat/completions", body)
	job.GetRequest.SetContentType("application/json; charset=utf-8")
	job.GetRequest.Timeout = TimeoutMs
	Wait For (job) JobDone(job As HttpJob)
	Dim resp As String = job.GetString
	LastStdOut = resp
	If job.Success = False Then
		LastError = "llama-server request failed: " & job.ErrorMessage
		job.Release
		Return ""
	End If
	job.Release
	Dim text As String = ExtractContent(resp)
	If text = Null Then
		LastError = "unexpected llama-server response: " & resp
		Return ""
	End If
	Return text.Trim
End Sub

' Starts llama-completion with the given prompt and waits for it to exit.
' Returns True if it exited normally (exit code 0).
Private Sub RunCli(Prompt As String) As ResumableSub
	Dim exeName As String = ExeFileName("llama-completion")
	Dim exe As String = File.Combine(LlamaDir, exeName)
	If File.Exists(LlamaDir, exeName) = False Then
		LastError = exeName & " not found: " & exe
		Return False
	End If
	MakeExecutable(exe)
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
	Dim sMax As String = CalcMaxTokens(Prompt.Length)
	Dim sGpu As String = GPULayers
	Dim sThreads As String = Threads
	args.Add("-n")
	args.Add(sMax)
	args.Add("-ngl")
	args.Add(sGpu)
	args.Add("-t")
	args.Add(sThreads)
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
' the trailing " [end of text]" marker; trims the result. (CLI mode only.)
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
Private Sub SplitText(Text As String) As String()
	Dim res As List
	res.Initialize
	For Each l As String In Regex.Split(Chr(10), Text.Replace(Chr(13) & Chr(10), Chr(10)))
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

' Quotes a string as a JSON string literal.
Private Sub JsonStr(S As String) As String
	Dim sb As StringBuilder
	sb.Initialize
	sb.Append("""")
	For i = 0 To S.Length - 1
		Dim c As String = S.CharAt(i)
		If c = """" Or c = "\" Then
			sb.Append("\" & c)
		Else If c = Chr(10) Then
			sb.Append("\n")
		Else If c = Chr(13) Then
			sb.Append("\r")
		Else If c = Chr(9) Then
			sb.Append("\t")
		Else If Asc(c) < 32 Then
			sb.Append("\u" & Hex4(Asc(c)))
		Else
			sb.Append(c)
		End If
	Next
	sb.Append("""")
	Return sb.ToString
End Sub

' Extracts choices[0].message.content from an OpenAI-style JSON response.
' Returns Null if the field is missing.
Private Sub ExtractContent(Json As String) As String
	Dim start As Int = Json.IndexOf("""content""")
	If start < 0 Then Return Null
	start = start + 9
	Dim p As Int = Json.SubString(start).IndexOf(":")
	If p < 0 Then Return Null
	p = p + start + 1
	Do While p < Json.Length And (Json.CharAt(p) = " " Or Json.CharAt(p) = Chr(10) Or Json.CharAt(p) = Chr(13) Or Json.CharAt(p) = Chr(9))
		p = p + 1
	Loop
	If p >= Json.Length Or Json.CharAt(p) <> """" Then Return Null
	p = p + 1
	Dim sb As StringBuilder
	sb.Initialize
	Do While p < Json.Length
		Dim ch As String = Json.CharAt(p)
		p = p + 1
		If ch = """" Then Exit
		If ch = "\" And p < Json.Length Then
			Dim e As String = Json.CharAt(p)
			p = p + 1
			If e = "n" Then
				sb.Append(Chr(10))
			Else If e = "r" Then
				sb.Append(Chr(13))
			Else If e = "t" Then
				sb.Append(Chr(9))
			Else If e = "u" And p + 4 <= Json.Length Then
				Dim code As Int = ParseHex(Json.SubString2(p, p + 4))
				p = p + 4
				sb.Append(Chr(code))
			Else
				sb.Append(e)
			End If
		Else
			sb.Append(ch)
		End If
	Loop
	Return sb.ToString
End Sub

Private Sub ParseHex(H As String) As Int
	Dim v As Int = 0
	For i = 0 To H.Length - 1
		Dim d As Int = Asc(H.CharAt(i))
		If d >= 48 And d <= 57 Then
			v = v * 16 + (d - 48)
		Else If d >= 65 And d <= 70 Then
			v = v * 16 + (d - 55)
		Else If d >= 97 And d <= 102 Then
			v = v * 16 + (d - 87)
		End If
	Next
	Return v
End Sub

Private Sub Hex4(v As Int) As String
	Dim s As String = ""
	For i = 3 To 0 Step -1
		Dim d As Int = Bit.And(Bit.ShiftRight(v, i * 4), 15)
		If d < 10 Then
			s = s & Chr(48 + d)
		Else
			s = s & Chr(55 + d)
		End If
	Next
	Return s
End Sub
