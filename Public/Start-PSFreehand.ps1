function Start-PSFreehand {
    <#
    .SYNOPSIS
    Starts a PSFreehand agent in an Intelligent Terminal tab.

    .DESCRIPTION
    Opens a new terminal tab and streams an ACP-backed interactive agent session there.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Prompt,
        [string]$Model = $env:PSFREEHAND_MODEL,
        [switch]$Quiet,
        [Parameter(DontShow)][switch]$AgentTab,
        [string]$JobPath
    )
    $moduleRoot = Split-Path $PSScriptRoot -Parent
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

    if ($JobPath) {
        $job = Get-Content -LiteralPath $JobPath -Raw | ConvertFrom-Json -AsHashtable
        Remove-Item -LiteralPath $JobPath -Force
        $Prompt = [string]$job.prompt
        if ($job.model) { $Model = [string]$job.model }
        if ($job.quiet) { $Quiet = $true }
        Set-Location -LiteralPath $job.cwd
    }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { throw 'Pass an initial prompt.' }
    if ([string]::IsNullOrWhiteSpace($Model)) { $Model = 'openai:gpt-6-luna' }
    if ($Model) { $env:PSFREEHAND_MODEL = $Model }

    if (-not $AgentTab) {
        $terminal = Get-Command wtcli.exe -CommandType Application -ErrorAction Stop
        $jobId = [guid]::NewGuid().ToString('N')
        $jobFile = Join-Path ([IO.Path]::GetTempPath()) "psfreehand-$jobId.json"
        $job = @{
            prompt = $Prompt
            model  = $Model
            cwd    = (Get-Location).Path
            quiet  = [bool]$Quiet
        }
        [IO.File]::WriteAllText($jobFile, ($job | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        $manifestPath = Join-Path $moduleRoot 'PSFreehand.psd1'
        $pwshPath = Join-Path $PSHOME 'pwsh.exe'
        # Load the user's profile in the visible tab so provider credentials set
        # there become environment variables inherited by the ACP worker tree.
        $manifestLiteral = $manifestPath.Replace("'", "''")
        $jobLiteral = $jobFile.Replace("'", "''")
        $command = '"{0}" -NoLogo -Command "Import-Module ''{1}''; Start-PSFreehand -AgentTab -JobPath ''{2}''"' -f $pwshPath, $manifestLiteral, $jobLiteral
        $result = & $terminal.Source '--json' 'new-tab' '--command' $command '--cwd' (Get-Location).Path '--title' 'PSFreehand' 2>&1
        if ($LASTEXITCODE -ne 0) {
            Remove-Item -LiteralPath $jobFile -Force -ErrorAction SilentlyContinue
            throw "Intelligent Terminal couldn't open a PSFreehand tab. $($result -join ' ')"
        }
        return
    }

    $agentPath = Join-Path $moduleRoot 'acp-agent.ps1'
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($arg in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $agentPath)) { [void]$start.ArgumentList.Add($arg) }
    if ($Quiet) { [void]$start.ArgumentList.Add('-Quiet') }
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
    $script:pendingRead = $null
    $sessionId = $null
    $script:requestId = 0

    function Send-AgentMessage {
        <#
        .SYNOPSIS
        Sends one JSON-RPC message to the ACP agent process.
        #>
        param(
            [Parameter(Mandatory)][hashtable]$Message
        )
        $agent.StandardInput.WriteLine(($Message | ConvertTo-Json -Depth 100 -Compress))
        $agent.StandardInput.Flush()
    }

    function Read-AgentMessage {
        <#
        .SYNOPSIS
        Reads one ACP message when it arrives before the timeout.
        #>
        param(
            [int]$TimeoutMs = 50
        )
        if (-not $script:pendingRead) { $script:pendingRead = $agent.StandardOutput.ReadLineAsync() }
        if (-not $script:pendingRead.Wait($TimeoutMs)) { return $null }
        $line = $script:pendingRead.Result
        $script:pendingRead = $null
        if ($null -eq $line) { throw 'The PSFreehand ACP agent disconnected.' }
        return $line | ConvertFrom-Json -AsHashtable -Depth 100
    }

    function Wait-AgentReply {
        <#
        .SYNOPSIS
        Waits for an ACP reply while forwarding session updates to the terminal.
        #>
        param(
            [Parameter(Mandatory)][int]$Id
        )
        while ($true) {
            $message = Read-AgentMessage
            if ($null -eq $message) { continue }
            if ($message['method'] -eq 'session/update') {
                $update = $message['params'].update
                switch ($update.sessionUpdate) {
                    'agent_message_chunk' { if ($update.content.text) { [Console]::Write([string]$update.content.text) } }
                    'agent_thought_chunk' { if ($update.content.text) { Set-TabStatus -State working -Message $update.content.text; [Console]::Write([string]$update.content.text) } }
                    'tool_call' { if ($update.title) { Set-TabStatus -State working -Message $update.title; [Console]::WriteLine("`n[$($update.title)]") } }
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

    function Set-TabStatus {
        <#
        .SYNOPSIS
        Updates the terminal tab's title, progress indicator, and status message.
        #>
        param(
            [ValidateSet('working', 'done', 'error', 'idle')][string]$State,
            [string]$Message = ''
        )
        if ($Quiet -and $State -ne 'error') { return }
        $progress = if ($State -eq 'working') { 3 } else { 0 }
        $caption = switch ($State) { working { 'Working' } done { 'Ready' } error { 'Error' } default { 'Ready' } }
        [Console]::Write("`e]0;PSFreehand · $caption`a`e]9;4;$progress;0`a")
        $safe = ($Message -replace '\s+', ' ' -replace '[\p{Cc}\p{Cf}]', '').Trim()
        if ($safe.Length -gt 100) { $safe = $safe.Substring(0, 97).TrimEnd() + '...' }
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($safe))
        [Console]::Write("`e]7501;state=$State`:msg=$encoded`a")
    }

    function Invoke-AgentPrompt {
        <#
        .SYNOPSIS
        Sends a prompt to the ACP session and waits for it to finish.
        #>
        param(
            [string]$Text,
            [string]$SessionId
        )
        $script:requestId++
        $id = $script:requestId
        Set-TabStatus -State working -Message 'Sending prompt to the model'
        Send-AgentMessage @{
            jsonrpc = '2.0'
            id      = $id
            method  = 'session/prompt'
            params  = @{
                sessionId = $SessionId
                prompt    = @(
                    @{
                        type = 'text'
                        text = $Text
                    }
                )
            }
        }
        try {
            $null = Wait-AgentReply -Id $id
            [Console]::WriteLine()
            Set-TabStatus -State done -Message 'Reply complete'
        }
        catch {
            Set-TabStatus -State error -Message $_.Exception.Message
            throw
        }
    }

    try {
        $requestId++
        Send-AgentMessage @{
            jsonrpc = '2.0'
            id      = $requestId
            method  = 'initialize'
            params  = @{
                protocolVersion    = 1
                clientCapabilities = @{}
                clientInfo         = @{
                    name    = 'psfreehand-terminal'
                    version = '0.1.0'
                }
            }
        }
        $null = Wait-AgentReply -Id $requestId

        $requestId++
        Send-AgentMessage @{
            jsonrpc = '2.0'
            id      = $requestId
            method  = 'session/new'
            params  = @{
                cwd        = (Get-Location).Path
                mcpServers = @()
            }
        }
        $sessionId = [string](Wait-AgentReply -Id $requestId).sessionId
        if (-not $sessionId) { throw 'The PSFreehand agent did not create an ACP session.' }

        if (-not $Quiet) { Write-Host "PSFreehand ACP session $sessionId. Enter /exit to leave." }
        Invoke-AgentPrompt -Text $Prompt -SessionId $sessionId
        while ($true) {
            $nextPrompt = Read-Host 'You'
            if ($null -eq $nextPrompt -or $nextPrompt.Trim() -in @('/exit', '/quit')) { break }
            if (-not [string]::IsNullOrWhiteSpace($nextPrompt)) { Invoke-AgentPrompt -Text $nextPrompt -SessionId $sessionId }
        }
    }
    catch {
        Set-TabStatus -State error -Message $_.Exception.Message
        [Console]::Error.WriteLine("PSFreehand ACP launcher error: $($_.Exception.Message)")
        throw "PSFreehand ACP launcher error: $($_.Exception.Message)"
    }
    finally {
        if ($sessionId -and -not $agent.HasExited) {
            try {
                $requestId++
                Send-AgentMessage @{
                    jsonrpc = '2.0'
                    id      = $requestId
                    method  = 'session/close'
                    params  = @{
                        sessionId = $sessionId
                    }
                }
            }
            catch { }
        }
        if (-not $agent.HasExited) {
            $agent.StandardInput.Close()
            if (-not $agent.WaitForExit(3000)) { $agent.Kill($true); $agent.WaitForExit() }
        }
        $details = $agentError.GetAwaiter().GetResult()
        if ($details) { [Console]::Error.WriteLine($details.Trim()) }
        $agent.Dispose()
    }
}
