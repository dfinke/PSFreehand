# Start an ACP-backed PSFreehand conversation with an initial prompt.
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$Prompt
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$agentPath = Join-Path $PSScriptRoot 'acp-agent.ps1'
$start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
foreach ($arg in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $agentPath)) { [void]$start.ArgumentList.Add($arg) }
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
$start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
$start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
$agent = [Diagnostics.Process]::Start($start)
$agentError = $agent.StandardError.ReadToEndAsync()
$pendingRead = $null
$sessionId = $null
$requestId = 0

function Send-AgentMessage {
    param([Parameter(Mandatory)][hashtable]$Message)
    $agent.StandardInput.WriteLine(($Message | ConvertTo-Json -Depth 100 -Compress))
    $agent.StandardInput.Flush()
}

function Read-AgentMessage {
    param([int]$TimeoutMs = 50)
    if (-not $script:pendingRead) { $script:pendingRead = $agent.StandardOutput.ReadLineAsync() }
    if (-not $script:pendingRead.Wait($TimeoutMs)) { return $null }
    $line = $script:pendingRead.Result
    $script:pendingRead = $null
    if ($null -eq $line) { throw 'The PSFreehand ACP agent disconnected.' }
    return $line | ConvertFrom-Json -AsHashtable -Depth 100
}

function Wait-AgentReply {
    param([Parameter(Mandatory)][int]$Id)
    while ($true) {
        $message = Read-AgentMessage
        if ($null -eq $message) { continue }
        if ($message['method'] -eq 'session/update') {
            $update = $message['params'].update
            switch ($update.sessionUpdate) {
                'agent_message_chunk' { if ($update.content.text) { [Console]::Write([string]$update.content.text) } }
                'agent_thought_chunk' { if ($update.content.text) { [Console]::Write([string]$update.content.text) } }
                'tool_call' { if ($update.title) { [Console]::WriteLine("`n[$($update.title)]") } }
                'tool_call_update' { if ($update.content[0].content.text) { [Console]::WriteLine($update.content[0].content.text) } }
            }
            continue
        }
        if ($message['id'] -eq $Id) {
            if ($message['error']) { throw $message['error'].message }
            return $message['result']
        }
    }
}

function Invoke-AgentPrompt([string]$Text) {
    $script:requestId++
    $id = $script:requestId
    Send-AgentMessage @{ jsonrpc = '2.0'; id = $id; method = 'session/prompt'; params = @{ sessionId = $script:sessionId; prompt = @(@{ type = 'text'; text = $Text }) } }
    $null = Wait-AgentReply -Id $id
    [Console]::WriteLine()
}

try {
    $requestId++
    Send-AgentMessage @{ jsonrpc = '2.0'; id = $requestId; method = 'initialize'; params = @{ protocolVersion = 1; clientCapabilities = @{}; clientInfo = @{ name = 'psfreehand-terminal'; version = '0.1.0' } } }
    $null = Wait-AgentReply -Id $requestId

    $requestId++
    Send-AgentMessage @{ jsonrpc = '2.0'; id = $requestId; method = 'session/new'; params = @{ cwd = (Get-Location).Path; mcpServers = @() } }
    $sessionId = [string](Wait-AgentReply -Id $requestId).sessionId
    if (-not $sessionId) { throw 'The PSFreehand agent did not create an ACP session.' }

    Write-Host "PSFreehand ACP session $sessionId. Enter /exit to leave."
    Invoke-AgentPrompt -Text $Prompt
    while ($true) {
        $nextPrompt = Read-Host 'You'
        if ($null -eq $nextPrompt -or $nextPrompt.Trim() -in @('/exit', '/quit')) { break }
        if (-not [string]::IsNullOrWhiteSpace($nextPrompt)) { Invoke-AgentPrompt -Text $nextPrompt }
    }
}
catch {
    [Console]::Error.WriteLine("PSFreehand ACP launcher error: $($_.Exception.Message)")
    exit 1
}
finally {
    if ($sessionId -and -not $agent.HasExited) {
        try {
            $requestId++
            Send-AgentMessage @{ jsonrpc = '2.0'; id = $requestId; method = 'session/close'; params = @{ sessionId = $sessionId } }
        } catch { }
    }
    if (-not $agent.HasExited) {
        $agent.StandardInput.Close()
        if (-not $agent.WaitForExit(3000)) { $agent.Kill($true); $agent.WaitForExit() }
    }
    $details = $agentError.GetAwaiter().GetResult()
    if ($details) { [Console]::Error.WriteLine($details.Trim()) }
    $agent.Dispose()
}
