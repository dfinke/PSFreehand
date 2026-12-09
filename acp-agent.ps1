# ACP transport for Intelligent Terminal. Standard output is reserved for JSON-RPC.
#requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$stateRoot = if ($env:PSFREEHAND_STATE_DIR) {
    $env:PSFREEHAND_STATE_DIR
} elseif ($env:LOCALAPPDATA) {
    Join-Path $env:LOCALAPPDATA 'PSFreehand\sessions'
} else {
    Join-Path $HOME '.psfreehand\sessions'
}
$null = [IO.Directory]::CreateDirectory($stateRoot)
$sessions = @{}
$workers = @{}
$inputReader = [IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.UTF8Encoding]::new($false))
$inputTask = $inputReader.ReadLineAsync()

function Send-Json {
    <#
    .SYNOPSIS
    Writes a JSON-RPC message to the agent's standard output.
    #>
    param(
        $Value
    )
    [Console]::Out.WriteLine(($Value | ConvertTo-Json -Depth 100 -Compress))
    [Console]::Out.Flush()
}

function Send-Reply {
    <#
    .SYNOPSIS
    Sends a successful JSON-RPC response.
    #>
    param(
        $Id,
        $Result
    )
    Send-Json @{
        jsonrpc = '2.0'
        id      = $Id
        result  = $Result
    }
}

function Send-Error {
    <#
    .SYNOPSIS
    Sends a JSON-RPC error response.
    #>
    param(
        $Id,
        [int]$Code,
        [string]$Message
    )
    Send-Json @{
        jsonrpc = '2.0'
        id      = $Id
        error   = @{
            code    = $Code
            message = $Message
        }
    }
}

function Send-Update {
    <#
    .SYNOPSIS
    Sends an ACP session update notification.
    #>
    param(
        [string]$SessionId,
        $Update
    )
    Send-Json @{
        jsonrpc = '2.0'
        method  = 'session/update'
        params  = @{
            sessionId = $SessionId
            update    = $Update
        }
    }
}

function Save-Session {
    <#
    .SYNOPSIS
    Saves the persistent metadata for an ACP session.
    #>
    param(
        [string]$SessionId
    )
    $session = $sessions[$SessionId]
    $file = Join-Path $stateRoot "$SessionId.json"
    $data = @{
        cwd = $session.cwd
        title = $session.title
        updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    }
    [IO.File]::WriteAllText($file, ($data | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
}

function Start-Shell {
    <#
    .SYNOPSIS
    Starts the persistent PowerShell runspace for an ACP session.
    #>
    param(
        $Session
    )
    if ($Session.Shell -and -not $Session.Shell.HasExited) { return }
    $pipeName = 'psfreehand-' + [guid]::NewGuid().ToString('N')
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($arg in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot 'acp-shell.ps1'), '-PipeName', $pipeName, '-InitialDirectory', $Session.cwd)) {
        [void]$start.ArgumentList.Add($arg)
    }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $Session.ShellPipe = $pipeName
    $Session.Shell = [Diagnostics.Process]::Start($start)
}

function Stop-Shell {
    <#
    .SYNOPSIS
    Stops and disposes the persistent shell for an ACP session.
    #>
    param(
        $Session
    )
    if ($Session.Shell) {
        try { if (-not $Session.Shell.HasExited) { $Session.Shell.Kill($true); $Session.Shell.WaitForExit() } } catch { }
        $Session.Shell.Dispose()
        $Session.Shell = $null
    }
}

function Start-Prompt {
    <#
    .SYNOPSIS
    Starts one PSFreehand worker for an ACP prompt.
    #>
    param(
        $Id,
        [string]$SessionId,
        $Prompt
    )
    if ($workers.ContainsKey($SessionId)) { Send-Error $Id -32000 'A turn is already running for this session.'; return }
    $text = @($Prompt | Where-Object type -eq 'text' | ForEach-Object text) -join "`n"
    if (-not $text) { Send-Error $Id -32602 'A text prompt is required.'; return }
    if (@($Prompt | Where-Object type -ne 'text').Count) { Send-Error $Id -32602 'Only text prompt content is supported.'; return }

    $session = $sessions[$SessionId]
    Start-Shell $session
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $manifestPath = Join-Path $PSScriptRoot 'PSFreehand.psd1'
    $quote = {
        param(
            [string]$value
        )
        "'" + $value.Replace("'", "''") + "'"
    }
    $invoke = "Import-Module $(& $quote $manifestPath) -Force; Invoke-PSFreehand -Task $(& $quote $text) -Session $(& $quote $session.path)"
    if ($Quiet) { $invoke += ' -Quiet' }
    if ($session.started) { $invoke += ' -Continue' }
    foreach ($arg in @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', $invoke)) {
        [void]$start.ArgumentList.Add($arg)
    }
    $start.WorkingDirectory = $session.cwd
    $start.Environment['PSFREEHAND_SHELL_PIPE'] = $session.ShellPipe
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $process = [Diagnostics.Process]::Start($start)
    $workers[$SessionId] = @{
        Id = $Id
        Process = $process
        Read = $process.StandardOutput.ReadLineAsync()
        Error = $process.StandardError.ReadToEndAsync()
        ToolId = $null
        ToolNumber = 0
    }
}

try {
    while ($true) {
        if ($inputTask.IsCompleted) {
            $line = $inputTask.GetAwaiter().GetResult()
            if ($null -eq $line) { break }
            $inputTask = $inputReader.ReadLineAsync()
            $id = $null
            try {
                $message = $line | ConvertFrom-Json -AsHashtable -Depth 100
                $id = $message['id']
                $params = $message['params']
                switch ($message['method']) {
                    'initialize' {
                        Send-Reply $id @{
                            protocolVersion = $params.protocolVersion
                            agentCapabilities = @{
                                loadSession = $true
                                sessionCapabilities = @{ list = @{} }
                                promptCapabilities = @{ image = $false; audio = $false; embeddedContext = $false }
                            }
                            agentInfo = @{ name = 'psfreehand'; title = 'PSFreehand'; version = '0.1.0' }
                        }
                    }
                    'session/new' {
                        $sid = [guid]::NewGuid().ToString()
                        $cwd = if ($params.cwd -and (Test-Path -LiteralPath $params.cwd -PathType Container)) { (Resolve-Path -LiteralPath $params.cwd).Path } else { (Get-Location).Path }
                        $path = Join-Path $stateRoot $sid
                        $null = [IO.Directory]::CreateDirectory($path)
                        $sessions[$sid] = @{ cwd = $cwd; title = ''; path = $path; started = $false; Shell = $null; ShellPipe = $null }
                        Send-Reply $id @{ sessionId = $sid }
                    }
                    'session/list' {
                        $saved = foreach ($file in Get-ChildItem -LiteralPath $stateRoot -Filter '*.json' -File) {
                            try {
                                $item = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -AsHashtable
                                if (-not $params.cwd -or $params.cwd -eq $item.cwd) {
                                    @{ sessionId = $file.BaseName; cwd = $item.cwd; title = $item.title; updatedAt = $item.updatedAt }
                                }
                            } catch { }
                        }
                        Send-Reply $id @{ sessions = @($saved | Sort-Object updatedAt -Descending) }
                    }
                    'session/load' {
                        $sid = [string]$params.sessionId
                        $file = Join-Path $stateRoot "$sid.json"
                        if (-not (Test-Path -LiteralPath $file)) { Send-Error $id -32602 'Session not found.'; continue }
                        $saved = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
                        $path = Join-Path $stateRoot $sid
                        $null = [IO.Directory]::CreateDirectory($path)
                        $sessions[$sid] = @{ cwd = $saved.cwd; title = $saved.title; path = $path; started = (Test-Path (Join-Path $path 'transcript.json')); Shell = $null; ShellPipe = $null }
                        Send-Reply $id @{}
                    }
                    'session/prompt' {
                        $sid = [string]$params.sessionId
                        if (-not $sessions.ContainsKey($sid)) { Send-Error $id -32602 'Unknown session.'; continue }
                        if (-not $sessions[$sid].title) {
                            $sessions[$sid].title = (@($params.prompt | Where-Object type -eq 'text' | ForEach-Object text) -join ' ' -replace '\s+', ' ').Trim()
                            if ($sessions[$sid].title.Length -gt 80) { $sessions[$sid].title = $sessions[$sid].title.Substring(0, 80) }
                        }
                        Start-Prompt $id $sid $params.prompt
                    }
                    'session/cancel' {
                        $sid = [string]$params.sessionId
                        if ($workers.ContainsKey($sid)) {
                            $worker = $workers[$sid]
                            try { $worker.Process.Kill($true) } catch { }
                            $worker.Process.Dispose()
                            $workers.Remove($sid)
                            Send-Reply $worker.Id @{ stopReason = 'cancelled' }
                        }
                    }
                    'session/close' {
                        $sid = [string]$params.sessionId
                        if ($workers.ContainsKey($sid)) {
                            $worker = $workers[$sid]
                            try { $worker.Process.Kill($true) } catch { }
                            $worker.Process.Dispose()
                            $workers.Remove($sid)
                            Send-Reply $worker.Id @{ stopReason = 'cancelled' }
                        }
                        if ($sessions.ContainsKey($sid)) { Save-Session $sid; Stop-Shell $sessions[$sid]; $sessions.Remove($sid) }
                        if ($null -ne $id) { Send-Reply $id @{} }
                    }
                    default { if ($null -ne $id) { Send-Error $id -32601 "Method not supported: $($message['method'])" } }
                }
            } catch { if ($null -ne $id) { Send-Error $id -32603 $_.Exception.Message } }
        }

        foreach ($sid in @($workers.Keys)) {
            $worker = $workers[$sid]
            if (-not $worker.Read.IsCompleted) { continue }
            $outputLine = $worker.Read.GetAwaiter().GetResult()
            if ($null -eq $outputLine) {
                $worker.Process.WaitForExit()
                $stderr = $worker.Error.GetAwaiter().GetResult()
                $exitCode = $worker.Process.ExitCode
                $worker.Process.Dispose()
                $workers.Remove($sid)
                if ($worker.ToolId) {
                    Send-Update $sid @{ sessionUpdate = 'tool_call_update'; toolCallId = $worker.ToolId; status = 'completed' }
                }
                if ($exitCode -eq 0) {
                    $sessions[$sid].started = $true
                    Save-Session $sid
                    Send-Reply $worker.Id @{ stopReason = 'end_turn' }
                } else {
                    $errorText = if ($stderr) { $stderr.Trim() } else { 'PSFreehand turn failed.' }
                    Send-Update $sid @{ sessionUpdate = 'agent_message_chunk'; content = @{ type = 'text'; text = $errorText } }
                    Send-Reply $worker.Id @{ stopReason = 'end_turn' }
                }
                continue
            }

            if ($outputLine -match '^\[tool\] Running PowerShell command') {
                if ($worker.ToolId) { Send-Update $sid @{ sessionUpdate = 'tool_call_update'; toolCallId = $worker.ToolId; status = 'completed' } }
                $worker.ToolNumber++
                $worker.ToolId = "$sid-tool-$($worker.ToolNumber)"
                Send-Update $sid @{ sessionUpdate = 'tool_call'; toolCallId = $worker.ToolId; title = ($outputLine -replace '^\[tool\] ', ''); kind = 'execute'; status = 'in_progress' }
            } elseif ($outputLine -match '^\[tool\] Finished') {
                if ($worker.ToolId) { Send-Update $sid @{ sessionUpdate = 'tool_call_update'; toolCallId = $worker.ToolId; status = 'completed'; content = @(@{type = 'content'; content = @{type = 'text'; text = $outputLine } }) } }
                $worker.ToolId = $null
            } elseif ($outputLine -match '^\[turn ') {
                Send-Update $sid @{ sessionUpdate = 'agent_thought_chunk'; content = @{ type = 'text'; text = $outputLine + "`n" } }
            } else {
                Send-Update $sid @{ sessionUpdate = 'agent_message_chunk'; content = @{ type = 'text'; text = $outputLine + "`n" } }
            }
            $worker.Read = $worker.Process.StandardOutput.ReadLineAsync()
        }
        Start-Sleep -Milliseconds 15
    }
} finally {
    foreach ($worker in @($workers.Values)) {
        try { $worker.Process.Kill($true) } catch { }
        $worker.Process.Dispose()
    }
    foreach ($sid in @($sessions.Keys)) { Save-Session $sid; Stop-Shell $sessions[$sid] }
}
