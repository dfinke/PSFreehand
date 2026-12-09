# PSFreehand

A native PowerShell 7 implementation of the core Freehand agent loop. The model gets one PowerShell command tool and manages its own workflow. Conversation items live in an editable `transcript.json` file.

## Requirements

- PowerShell 7.0 or newer
- PSAISuite 0.14.0 or newer, including OpenAI Responses, Anthropic Messages, and Google Gemini model-turn adapters
- An API key for the selected provider

PSAISuite reads provider credentials from environment variables, including
`OPENAI_API_KEY` or `OpenAIKey` for OpenAI, `AnthropicKey` for Anthropic, and
`GeminiKey` or `GEMINI_API_KEY` for Google Gemini.
For the new-tab ACP launcher, set the key as an environment variable in your
PowerShell profile. `Start-PSFreehand` loads that profile in the new tab, and
the ACP workers inherit its environment.

Install PSAISuite 0.14.0 or newer with
`Install-Module PSAISuite -MinimumVersion 0.14.0`. PSFreehand imports it at startup.
Built-in model-turn adapters support OpenAI Responses, Anthropic Messages, and
Google Gemini GenerateContent.
Other providers can be added through `Register-ModelTurnProvider`.

## Run

Set your provider key, import the module, then run a task:

```powershell
$env:OPENAI_API_KEY = 'your-key'
Import-Module PSFreehand
Invoke-PSFreehand 'Inspect this repository and summarize its purpose' -Model openai:gpt-6-luna
```

To use Google Gemini instead, set `GeminiKey` or `GEMINI_API_KEY` and select a
Google model:

```powershell
$env:GeminiKey = 'your-gemini-api-key'
Invoke-PSFreehand 'What is the capital of France?' -Model google:gemini-4-neon
```

Install the module locally with `./InstallModule.ps1`. From an Intelligent
Terminal PowerShell tab, launch an ACP-backed run in a new tab:

```powershell
Import-Module PSFreehand
Start-PSFreehand 'Inspect this repository and summarize its purpose' -Model openai:gpt-6-luna
```

`Start-PSFreehand` requires Intelligent Terminal's `wtcli.exe` and its ACP
configuration to point at the installed `acp-agent.ps1`. It passes the selected
model into the new tab. Use `Invoke-PSFreehand` for a run in the current
PowerShell process.

The module manifest requires PSAISuite 0.14.0 or newer. Its built-in
`Invoke-ModelTurn` adapters support OpenAI Responses, Anthropic Messages, and Google
Gemini GenerateContent. Additional
providers can be registered in the session with `Register-ModelTurnProvider`.
`PublishToGallery.ps1` validates the manifest and publishes the module when
you are ready. Set `NugetAPIKey` before running it.

Run without a task to start an interactive terminal conversation:

```powershell
Invoke-PSFreehand
```

Enter `/exit` or `/quit` to end it. You can also provide a first task and continue chatting:

```powershell
Invoke-PSFreehand -Interactive 'Review this project structure'
```

Turn, usage, and tool progress are shown by default. Pass `-Quiet` to `Invoke-PSFreehand`
or `Start-PSFreehand` to hide that status chatter while keeping assistant replies and errors visible.

The default model is `openai:gpt-6-luna`. Override it with `-Model` or `PSFREEHAND_MODEL`. For an OpenAI-compatible gateway, set `PSFREEHAND_API_BASE` to its API base URL.

PSFreehand stores its session in `.psfreehand` under the current directory by default. Pass `-Session` or set `PSFREEHAND_SESSION` to choose another location. Continue a saved session with:

```powershell
Invoke-PSFreehand -Continue
```

Each invocation starts a fresh conversation by default. If a transcript already exists in the selected session folder, PSFreehand archives it with a timestamp before starting. Use `-Continue` to resume that transcript. With no task, the script enters interactive mode automatically. Pass another task with `-Continue` in one-shot mode to append it to the existing transcript. `transcript.json` contains the model context and can be edited between turns. `session.jsonl` records turn usage and tool output lengths.

Each model-requested command runs in a fresh `pwsh` process. Files persist between calls. PowerShell variables and functions do not. Commands execute with the current user's permissions and are not sandboxed.

## Scope

This project implements a command-line agent loop with OpenAI Responses, Anthropic Messages, and Google Gemini GenerateContent providers. It does not include a chat UI or desktop application. Streaming, image input, automatic context compaction, and approval controls are not implemented in this first version.

## Intelligent Terminal through ACP

Add a custom ACP agent in Intelligent Terminal with this command:

Configure the ACP agent to run the installed module's `acp-agent.ps1`, for example
`pwsh.exe -NoLogo -NoProfile -NonInteractive -File <PSFreehand-module-path>\acp-agent.ps1`.

The ACP adapter streams agent text and command progress to the host. It keeps the transcript for each ACP session under `%LOCALAPPDATA%\PSFreehand\sessions` and starts a persistent PowerShell runspace per conversation. Variables and objects remain available between tool calls in that ACP session, including through `$PSFreehandLastResult`. `Invoke-PSFreehand` uses a fresh process for each tool call.

After installing the module, from a PowerShell tab in Intelligent Terminal, open a new PSFreehand tab and submit its first prompt immediately:

```powershell
Start-PSFreehand 'Analyze the CSV files in this folder and write a reusable audit script'
```

The new tab shows terminal activity while the model is working and prints model and tool progress in the tab. It then stays open for follow-up prompts. Enter `/exit` to close it.
