# llamacpp-B4J (jLlama)

A B4J class that translates text with a local GGUF model through [llama.cpp](https://github.com/ggml-org/llama.cpp).
The class is `jLlama.bas`; `jLlama.b4j` is a small demo UI (text box, language field, Translate button) and also shows how to use the class.

It can also translate through a remote OpenAI-compatible API (tested with DeepSeek), see [Remote API](#remote-api).

## How it works

- The class starts `llama-server` from `LlamaDir` and keeps it running, so the model stays loaded in memory. Every translation is one HTTP request to `127.0.0.1:ServerPort` on `/v1/chat/completions`, and the prompt cache is reused. Calls after the first take about 0.25 s for a short sentence.
- Processes are started with the B4J `Shell` library (no JNA, no native bindings). This works with current llama.cpp builds, including model architectures that old Java bindings (such as `llama-4.2.0.jar`) cannot load.
- `UseServer = False` is a fallback that runs `llama-completion` once per call (~2.5 s per call).
- Works on Windows, Linux and macOS.
- All `Translate*` methods are `ResumableSub`s, so the UI thread is never blocked.

## Requirements

- B4J project libraries: `jcore`, `jfx`, `jxui`, `jshell`, `javaobject`, `jokhttputils2`.
- A llama.cpp release for your OS. Put the binaries in `LlamaDir`:
  - Windows: `llama-server.exe`, `llama-completion.exe` and all the DLLs from the release zip.
  - Linux / macOS: `llama-server`, `llama-completion` and the shared libraries. The class sets the execute permission if it is missing.
- A GGUF model file (tested with `Hy-MT3-1.8B-Q4_K_M.gguf` and `plamo-3-translate-2b-Q4_K_M.gguf`).

## Quick start

```b4j
Sub Class_Globals
    Private tr As jLlama
End Sub

Sub AppStart (Form1 As Form, Args() As String)
    tr.Initialize
    tr.LlamaDir = "C:\Root\llama"
    tr.ModelPath = "C:\Users\xulih\Downloads\Hy-MT3-1.8B-Q4_K_M.gguf"
    Wait For (tr.Translate("Hello")) Complete (text As String)
    If tr.LastError <> "" Then Log(tr.LastError) Else Log(text)
End Sub

Sub MainForm_CloseRequest (EventData As Event)
    tr.StopServer
End Sub
```

`Initialize` sets per-OS defaults: on Windows `LlamaDir = C:\Root\llama` and the model path above; on Linux/macOS a `llama` folder next to the jar (`File.DirApp`) and the model file beside the jar. Set `LlamaDir` and `ModelPath` before the first translation.

## Settings

Set these public fields before calling `Translate*`.

| Field | Default | Description |
|---|---|---|
| `TargetLanguage` | `"zh"` | Target language used by `Translate`, `TranslateAll`, `TranslateLines`. A language code (`zh`, `en`, `ja`, `zh-TW`, `zh-HK`, `fr`, ...) or an English name (`Chinese`). Codes are converted to English names for the prompt; `zh-TW`/`zh-HK`/`zh-Hant` map to Traditional Chinese. |
| `Instruction` | `""` | When non-empty, replaces the generated instruction for `Translate`, `TranslateAll`, `TranslateLines`. The text is appended after a newline: `Instruction & Chr(10) & Text`. `TranslateTo*` always uses the language argument instead. Ignored by PLaMo models (PFML3 prompt). |
| `ModelFormat` | `"auto"` | How the local prompt is built: `"auto"` detects PLaMo 3 Translate from the model file name (contains `plamo-3-translate`) and uses its native PFML3 prompt, otherwise the instruction prompt; `"plamo"` forces PFML3; `"instruct"` forces the instruction prompt (Hy-MT3 and other instruct models). Only affects the local llama-server; remote API requests are unchanged. |
| `TargetForm` | `""` | PLaMo only: Japanese output style, `"plain"` (da/dearu) or `"polite"` (desu/masu). Only applied when the target language is Japanese. |
| `SourceLanguage` | `""` | PLaMo only: source language code or name (`"ja"`, `"Japanese"`, ...). Empty = auto-detect. Marking the source (e.g. `"ja"`) helps with short sentences and omitted subjects; needs a concrete target language. |
| `Context` | `""` | PLaMo only: reference context for interpreting the source text — surrounding text or a description of the situation / speakers (e.g. `"女の子が友達のあかねに話しています。おねーちゃんはあたしの姉です。"`). Helps resolve omitted subjects and pronouns. |
| `History` | Null | PLaMo only: previous source/translation pairs, a `List` of `Array As String(source, translation)` in document order (translation body only, no prompt/stop tokens). Helps names, pronouns and style stay consistent across a document. |
| `Terms` | Null | Terminology map: source term → target term, e.g. `CreateMap("Dragon": "巨龙", "Magic Sword": "魔法之剑")`. When non-empty, the prompt uses the Hy-MT3 terminology format (see below), or the PLaMo PFML3 `glossary` element. |
| `LlamaDir` | see above | Folder that contains `llama-server(.exe)` and `llama-completion(.exe)`. |
| `ModelPath` | see above | Full path of the GGUF file. Any model supported by your llama.cpp build works. |
| `Threads` | min(CPU cores, 8) | `-t` value. |
| `GPULayers` | `999` | `-ngl` value. 999 = offload as many layers as the GPU memory allows; 0 = CPU only. CPU-only llama.cpp builds ignore it. Changing it (or `Threads`) restarts the server on the next translation (only for a server started by this class, not an adopted one). |
| `CtxSize` | `4096` | `-c` value (context size). Increase it for long texts. |
| `MaxTokens` | `0` | Generation limit (`n_predict` / `-n`). 0 = automatic from the input length (3 characters per token, at least 128). |
| `UseServer` | True | True = persistent `llama-server`; False = run `llama-completion` per call. |
| `ServerPort` | `18080` | Local port for `llama-server`. Change it if another program uses this port. |
| `TimeoutMs` | `600000` | Timeout for each request. |
| `ApiUrl` | `""` | Full chat completions URL of an OpenAI-compatible API, e.g. `https://api.deepseek.com/chat/completions`. When non-empty, requests go to this API instead of the local llama.cpp server (no llama.cpp binaries needed, the server is not started). |
| `ApiKey` | `""` | API key, sent as `Authorization: Bearer <key>`. |
| `ApiModel` | `deepseek-flash` | Model name for the API (`deepseek-flash`, `deepseek-v4-pro`, ...). |
| `DisableThinking` | `True` | Sends `"thinking":{"type":"disabled"}` (DeepSeek) and `"chat_template_kwargs":{"enable_thinking":false}` (Qwen3/3.5) so reasoning models answer without thinking. Set to `False` to keep thinking mode, or for API providers that reject unknown fields. |
| `ApiMaxTokens` | `0` | `max_tokens` for API requests. 0 = automatic from the input length. |
| `DisableLocalThinking` | `True` | Local server: starts `llama-server` with `--reasoning off` so thinking models (e.g. Qwen3.5) answer without reasoning. Needs llama.cpp b13413+; non-thinking models ignore it. Changing it restarts the server on the next translation. |

## Methods

| Method | Returns | Description |
|---|---|---|
| `StartServer` | Boolean | Starts `llama-server` and waits until the model is loaded. |
| `StopServer` | | Stops the server (ours or an adopted leftover one). Call it from `MainForm_CloseRequest`. |
| `Translate (Sentence)` | String | Translates one sentence into `TargetLanguage`. `""` on failure (see `LastError`). |
| `TranslateTo (Sentence, Language)` | String | Same, into the given language. |
| `TranslateRaw (Prompt)` | String | Sends the prompt as-is, without adding an instruction. |
| `TranslateAll (Sentences As List)` | List | Translates a list of sentences into `TargetLanguage` in one request. |
| `TranslateAllTo (Sentences As List, Language)` | List | Same, into the given language. |
| `TranslateLines (Text)` | String | Translates a multi-line text and keeps its line structure. |
| `TranslateLinesTo (Text, Language)` | String | Same, into the given language. |
| `LanguageName (Language)` | String | Converts a language code or name to the English name used in prompts, e.g. `zh` → `Chinese`. |

All translation methods except `LanguageName` are `ResumableSub`s:

```b4j
Wait For (tr.TranslateTo("Hello", "Japanese")) Complete (text As String)
```

### TranslateAll with multi-line sentences

`TranslateAll` / `TranslateAllTo` take a List where each item is one independent sentence. An item may contain newlines:

- Each item is split into its non-blank lines and all lines of the whole list are translated together in one request.
- Translated lines are merged back (joined with `Chr(10)`), so the result is a List with one translation per input sentence, in the same order.
- If the model's output line count does not match the input, it falls back to translating line by line. If that fails, the result is `Null` and `LastError` is set.
- An item with no non-blank lines (e.g. `""`) is returned unchanged.

### TranslateLines

Translates one multi-line text. Non-blank lines are sent in one request and blank lines are kept in place. Falls back to line-by-line translation when the output line count does not match. Returns `Null` on failure.

## Remote API

Set `ApiUrl`, `ApiKey` and `ApiModel`; everything else (language, `Instruction`, `Terms`, `TranslateAll`, `TranslateLines`, ...) works the same as with the local model.

```b4j
tr.ApiUrl = "https://api.deepseek.com/chat/completions"
tr.ApiKey = "sk-..."
tr.ApiModel = "deepseek-v4-pro"
Wait For (tr.TranslateAllTo(list, "en")) Complete (res As List)
```

- Thinking mode is off by default (`DisableThinking = True`): without it, `deepseek-flash` spends about 80-285 reasoning tokens per request; with it, only the translation is generated. When thinking is on, `reasoning_content` is ignored and only `content` is returned.
- When `ApiUrl` is set, `LlamaDir` / `ModelPath` are not used and `ServerRunning` stays `False`.
- HTTP errors (bad key, rate limit, ...) are reported in `LastError` with the status code and the server message.
- `Terms` uses the Hy-MT3 terminology prompt; DeepSeek models follow it correctly.
- The API key is stored in your code; do not commit it to a public repository.

## Prompts

By default the Hy-MT3 instruction is used:

```
Translate the following segment into {language}, without additional explanation：{text}
```

When `Terms` is not empty, the Hy-MT3 terminology prompt (from the Hy-MT3 model card) is used instead:

```
Reference the following translations:
{source term} translates to {target term}
...

Translate the following text into {language}. Note that you must ONLY output the translated result without any additional explanation:

{text}
```

The terminology prompt is written for Hy-MT3. With other models you can use `Instruction` to define your own prompt.

### PLaMo 3 Translate

For `plamo-3-translate-2b-GGUF` the class builds the model's native [PFML3](https://www.modelscope.cn/models/pfnet/plamo-3-translate-2b-GGUF) prompt instead of the instruction prompt (`ModelFormat = "auto"` detects it from the file name):

```
<|plamo:tag|>dataset<|plamo:msg|>translation
[<|plamo:tag|>glossary<|plamo:index|>{source}<|plamo:item|>{target} ...]
<|plamo:tag|>input<|plamo:msg|>{text}
<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>{code}[<|plamo:key|>form<|plamo:val|>{form}]<|plamo:msg|>
```

- The prompt is sent as the `user` message of `/v1/chat/completions` (the model's chat template passes it through verbatim) with `temperature: 0` and `stop: ["<|plamo:tag|>", "<|plamo:bos|>"]`.
- `TargetLanguage` / `TranslateTo*` accept the model's language codes: `zh` / `zh-CN` / `zh-SG` map to `zh-hans`, `zh-TW` / `zh-HK` / `zh-MO` / `zh-Hant` map to `zh-hant`; other codes (`ja`, `en`, `ko`, `fr`, ...) and English names (`Chinese`, `Traditional Chinese`, `Japanese`, ...) are converted too. `zh-hans` and `zh-hant` are separate languages for this model.
- `Terms` becomes the PFML3 `glossary` element (directional: source term → target term).
- `TargetForm = "plain"` or `"polite"` sets the Japanese output style (only for `ja`).
- `Instruction` is ignored for PLaMo models.

#### Pronouns when translating Japanese into English

Japanese omits subjects and pronouns, so the model can mis-assign "I / you / he / she".
Two things address this:

- **Split the text into sentences on the caller side.** Pass one sentence per `List`
  item to `TranslateAll` / `TranslateAllTo`, or one sentence per line to `TranslateLines`
  (the class sends one item/line per PFML3 input line). A long run-on line makes the
  model merge speakers and omitted subjects: `破っ!!あー、調子いい.…あたしはおねーちゃんと違って男なんか、大っ嫌いなの.…`
  passed as one item gives "…it's because she does nothing but that she's never popular…
  Unlike me, I absolutely hate guys", while split into sentences (`破っ!!` / `あー、` /
  `調子いい.` / … / `あたしはおねーちゃんと違って男なんか、` / `大っ嫌いなの.`) it gives
  "…that's why you're never popular… Unlike you, big sister, I absolutely hate guys."
  (`おねーちゃん` here addresses the listener — "you, big sister" — not a third person).
  The demo app shows a `SplitSentences` helper (breaks after `。` `．` `！` `？` `!` `?`
  `.` `、` `,`, not inside `...` or `3.14`, keeping closing quotes with the sentence);
  adapt it to your own text source.
- **Model options for the remaining ambiguities.**
  - `SourceLanguage = "ja"` marks the input as Japanese; short sentences with omitted
    subjects are then more often rendered with the right person.
  - `Context` describes the scene / speakers, e.g. `"女の子が友達のあかねに話しています。"`,
    for word-sense and reference ambiguities the sentence alone cannot resolve.
  - `Terms` (glossary) pins names and address terms directionally for the target language,
    e.g. `CreateMap("あかね": "Akane", "おねーちゃん": "you")`; `History` feeds previous
    source/translation pairs so names and pronouns stay consistent across a document.

## Server lifecycle

- The first translation starts `llama-server` and waits for `/health` to return 200 (about 2-4 s).
- If the B4J app crashes or is force-killed, `llama-server` may still be running. On the next start the class checks `ServerPort`:
  - Another program is using the port → `LastError` is set ("not llama-server; change ServerPort") and the call fails.
  - A `llama-server` with the same model is running → it is adopted and reused (`AdoptedServer = True`).
  - A `llama-server` with a different model is running → that process is killed and a new server is started.
- `StopServer` stops a server started by the class and also an adopted one (found by port with `netstat`/`lsof`/`ss`). If `KillProcess` leaves the process alive, it waits a moment and force-kills the PID.
- `StartServer` is called automatically by `Translate*`; you normally only need `StopServer` on app close.

## GPU

To use the GPU, replace the files in `LlamaDir` with a GPU build of llama.cpp, for example `llama-bXXXX-bin-win-vulkan-x64.zip` (Windows, Vulkan) or a CUDA build (NVIDIA). Put the GPU DLLs (e.g. `ggml-vulkan.dll`, `vulkan-1.dll`) in the same folder as the exe. No code changes are needed.

See [Performance](#performance) for measured numbers.
For a small 1.8B model the difference is small. CPU (`GPULayers = 0`) is the safer default for this model; GPU builds are more useful with larger models (7B+), and even then a 9B model is slow on an integrated GPU.

## Performance

Test machine: Ryzen 5 7640HS (6 cores / 12 threads, 8 threads used), AMD Radeon 760M iGPU, 16 GB DDR5-5600 **single channel** (1 of 2 SO-DIMM slots used), Windows 11. llama.cpp b13413 (CPU build) and b13417 (Vulkan build), `-c 4096 -np 1`, thinking disabled (`--reasoning off`).

Generation speed (tok/s):

| Model (Q4_K_M) | CPU build | Vulkan build (all layers on GPU) |
|---|---|---|
| Hy-MT3-1.8B (~1.2 GB) | ~16 | ~24 |
| Qwen3.5-9B (~5.7 GB) | ~4 | ~6.3 |

Short sentence translation (`Hello, how are you?`):

| Model | CPU | Vulkan |
|---|---|---|
| Hy-MT3-1.8B | 0.37 s | 0.26 s |
| Qwen3.5-9B | 2.6 s | 1.2 s |

Other observations:

| | Hy-MT3-1.8B CPU | Hy-MT3-1.8B Vulkan | Qwen3.5-9B CPU | Qwen3.5-9B Vulkan |
|---|---|---|---|---|
| Model load | ~2 s | ~3-6 s | ~6 s | ~15 s |
| Prompt processing | ~200 tok/s | ~23 tok/s | ~20-40 tok/s | ~15 tok/s |

- Vulkan GPU memory for Qwen3.5-9B: 33/33 layers offloaded, ~4.9 GB model buffer.
- The 1.8B Vulkan build repeated its output on a long paragraph (6x repeated ~60-word text) while the CPU build stopped normally; Qwen3.5-9B translated a 3x repeated paragraph in ~9.6 s without repeating.
- The machine is limited by **memory bandwidth**: single-channel DDR5-5600 gives ~30 GB/s usable, so reading a 5.7 GB model once per token caps generation at ~5-6 tok/s. Both measurements above are close to that limit. The motherboard has 2 SO-DIMM slots (max 64 GB); adding a second 16 GB DDR5-5600 module for dual channel should roughly double generation speed (estimated: ~40-50 tok/s for 1.8B, ~10-12 tok/s for 9B on Vulkan).
- Remote API (DeepSeek, thinking disabled): 0.45-0.7 s per short sentence including network round trip.

## Notes

- With `MaxTokens = 0` and long inputs the model may repeat text. Typical translation units (sentences, short paragraphs) work best.
- If llama.cpp reports `unknown model architecture`, update llama.cpp; the class does not need to change.
- GitHub release downloads can be slow in some regions; a GitHub proxy prefix (e.g. `https://gh-proxy.com/` + the original URL) can be used to download the llama.cpp release zip. In our test `ghfast.top` and `mirror.ghproxy.com` did not connect.
