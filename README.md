# PSFreehand

PSFreehand is a native PowerShell 7 implementation of the core [Freehand](https://github.com/microsoft/Freehand) agent loop. The model gets one PowerShell command tool and chooses its own workflow. Its editable `transcript.json` holds the conversation context between turns.

## Requirements

- PowerShell 7.0 or newer
- PSAISuite 0.14.0 or newer
- An API key for the provider and access to the selected model

PSFreehand requires PSAISuite 0.14.0 or newer for its model-turn provider adapters.

## Install from PowerShell Gallery

After PSAISuite 0.14.0 or newer is available in your configured PowerShell repository, install both modules:

```powershell
Install-Module -Name PSAISuite -MinimumVersion 0.14.0
Install-Module -Name PSFreehand
Import-Module PSFreehand
```

The module manifest also declares PSAISuite as a required module. Install it explicitly first so the required version is clear and available before importing PSFreehand.

Provider credentials are read from environment variables:

| Provider | Model prefix | Key environment variable |
| --- | --- | --- |
| OpenAI | `openai:` | `OPENAI_API_KEY` or `OpenAIKey` |
| Anthropic | `anthropic:` | `AnthropicKey` |
| Google Gemini | `google:` | `GeminiKey` or `GEMINI_API_KEY` |

## Install from this repository

After PSAISuite 0.14.0 or newer is installed, clone this repository and copy PSFreehand into a directory on `PSModulePath`:

```powershell
git clone https://github.com/dfinke/PSFreehand.git
Set-Location .\PSFreehand
./InstallModule.ps1
Import-Module PSFreehand
Get-Command Invoke-PSFreehand, Start-PSFreehand
```

`InstallModule.ps1` installs into the first directory in `PSModulePath`. To choose another destination, pass `-Destination`.

## Run a task or chat interactively

Set a key for the provider you plan to use, import the module, and invoke it:

```powershell
$env:OPENAI_API_KEY = 'your-openai-api-key'
Import-Module PSFreehand
Invoke-PSFreehand 'Inspect this repository and summarize its purpose' -Model openai:gpt-6-luna
```

For Google Gemini, for example:

```powershell
$env:GeminiKey = 'your-gemini-api-key'
Invoke-PSFreehand 'What is the capital of France?' -Model google:gemini-4-neon
```

Run `Invoke-PSFreehand` without a task to enter interactive mode. To provide the first prompt and continue chatting afterward, use `-Interactive`:

```powershell
Invoke-PSFreehand -Interactive 'Review this project structure'
```

Enter `/exit` or `/quit` to leave interactive mode. The default model is `openai:gpt-6-luna`; choose another with `-Model` or set `PSFREEHAND_MODEL`. `-Quiet` hides turn, usage, and tool progress while leaving replies and errors visible. For an OpenAI-compatible gateway, set `PSFREEHAND_API_BASE` to its API base URL.

## Sessions and transcripts

By default, session files are stored in `.psfreehand` under the current directory. Set `PSFREEHAND_SESSION` or pass `-Session` to use another folder. A new invocation starts a fresh conversation and archives an existing transcript with a timestamp. Resume the saved transcript with:

```powershell
Invoke-PSFreehand -Continue
```

With `-Continue`, you can also provide a new task to append it to the existing conversation. `transcript.json` is the model context: PSFreehand reads it before each model request, so edits made while an interactive session is waiting are picked up on the next turn. `session.jsonl` records model usage, timings, and tool output lengths.

In the standard `Invoke-PSFreehand` loop, every requested command runs in a fresh `pwsh` process. Files persist between commands, but PowerShell variables and functions do not. Commands run with the current user's permissions; this harness does not sandbox them.

## Intelligent Terminal

There are two ways to use PSFreehand from Intelligent Terminal.

### Launch a new PSFreehand tab

From an Intelligent Terminal PowerShell tab, run:

```powershell
Import-Module PSFreehand
Start-PSFreehand 'Analyze the CSV files in this folder and write a reusable audit script' -Model openai:gpt-6-luna
```

This opens a new tab, starts the ACP session, sends the prompt, and leaves the tab ready for follow-up prompts. Enter `/exit` to leave. `Start-PSFreehand` requires Intelligent Terminal's `wtcli.exe` to be available on `PATH`. The new tab loads the PowerShell profile, so provider keys set there are inherited by its worker processes.

### Register PSFreehand as an ACP agent

To launch PSFreehand through a host's ACP agent configuration, set its command to `pwsh.exe` and pass the installed module's `acp-agent.ps1` as the script. For example, replace `<module-path>` with the path shown by `(Get-Module PSFreehand).ModuleBase`:

```text
pwsh.exe -NoLogo -NoProfile -NonInteractive -File "<module-path>\acp-agent.ps1"
```

The ACP agent stores session transcripts under `%LOCALAPPDATA%\PSFreehand\sessions` by default. Each ACP conversation has a persistent PowerShell runspace: variables, functions, working directory, and objects survive between tool calls. The latest command output objects are available through `$PSFreehandLastResult`. Set `PSFREEHAND_STATE_DIR` to change the ACP session storage location.

## Scope and publishing

PSFreehand provides a command-line agent loop with OpenAI Responses, Anthropic Messages, and Google Gemini GenerateContent adapters through PSAISuite. Additional providers can be registered through PSAISuite's `Register-ModelTurnProvider`. Streaming model responses, image input, automatic context compaction, and approval controls are not implemented.

`PublishToGallery.ps1` validates the module manifest and publishes the module when you are ready. Set `NugetAPIKey` or pass `-NuGetApiKey`; use `-WhatIf` to preview the publish action.

## Run the smoke regression tests

The offline smoke suite checks the manifest, module exports, and a mocked model turn without calling a provider API:

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser
Invoke-Pester ./tests
```

See [CHANGELOG.md](CHANGELOG.md) for release history.
