function Invoke-PSFreehand {
    <#
    .SYNOPSIS
    Runs an interactive or task-driven Freehand session.

    .DESCRIPTION
    Sends model turns, executes requested PowerShell commands, and records transcript and usage data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Task,
        [string]$Model = $env:PSFREEHAND_MODEL,
        [string]$ApiBase = $env:PSFREEHAND_API_BASE,
        [string]$Session = $env:PSFREEHAND_SESSION,
        [int]$MaxTurns = 100,
        [switch]$Continue,
        [switch]$Interactive,
        [switch]$Quiet
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (-not $Model) { $Model = 'openai:gpt-6-luna' }
    if (-not $Session) { $Session = Join-Path (Get-Location) '.psfreehand' }
    $interactiveMode = $Interactive -or (-not $Task)
    $sessionPath = [IO.Path]::GetFullPath($Session)
    $null = New-Item -ItemType Directory -Path $sessionPath -Force
    $transcriptPath = Join-Path $sessionPath 'transcript.json'
    $logPath = Join-Path $sessionPath 'session.jsonl'

    $shellBehavior = if ($env:PSFREEHAND_SHELL_PIPE) {
        'Commands run in a persistent PowerShell 7 runspace for this ACP conversation. Variables, functions, working directory, and objects persist between commands. The most recent output objects are available in $PSFreehandLastResult.'
    }
    else {
        'Commands run in a fresh PowerShell process. Files persist between commands, while variables and functions do not.'
    }

    $systemPrompt = @"
You are Freehand, a general-purpose agent running in PowerShell 7. You have one tool named powershell that runs a PowerShell command in the working directory. Choose your own workflow and use the tool when useful.

Your editable conversation context is stored at $transcriptPath. The runtime reads this JSON file before each model request. You may inspect, shorten, reorganize, or summarize its items with PowerShell to manage what remains in context. Keep the transcript valid JSON with an items array. After each tool call, the runtime appends the tool result to the file. Do not remove the current task or information needed to finish it.

$shellBehavior Work in $((Get-Location).Path).
"@

    if ($Continue -and (Test-Path -LiteralPath $transcriptPath)) {
        try {
            $loaded = Get-Content -LiteralPath $transcriptPath -Raw | ConvertFrom-Json -AsHashtable
            if ($loaded -isnot [System.Collections.IDictionary] -or $loaded.items -isnot [array]) {
                throw 'Expected a JSON object containing an items array.'
            }
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $loaded.items) { $items.Add($item) }
        }
        catch {
            throw "Could not read transcript at '$transcriptPath'. $($_.Exception.Message)"
        }
    }
    else {
        if (Test-Path -LiteralPath $transcriptPath) {
            $archiveName = 'transcript-{0}.json' -f [DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmssfff')
            $archivePath = Join-Path $sessionPath $archiveName
            Copy-Item -LiteralPath $transcriptPath -Destination $archivePath
            if (-not $Quiet) { Write-Host "Starting a fresh conversation. Previous transcript saved to $archivePath" }
        }
        $items = [System.Collections.Generic.List[object]]::new()
    }

    if ($Task) {
        $items.Add(@{
                role    = 'user'
                content = $Task
            }
        )
    }

    if ($interactiveMode -and -not $Task) {
        if (-not $Quiet) { Write-Host 'PSFreehand interactive session. Enter /exit to end the session.' }
        $firstMessage = Read-Host 'You'
        if ($firstMessage -and $firstMessage -ne '/exit' -and $firstMessage -ne '/quit') {
            $items.Add(@{
                    role    = 'user'
                    content = $firstMessage
                }
            )
        }
    }

    if (-not $items.Count) {
        if ($interactiveMode) { return }
        throw 'The transcript is empty. Pass a task to start a session.'
    }

    function Save-Transcript {
        <#
        .SYNOPSIS
        Writes the current conversation items to transcript.json.
        #>
        $json = @{
            items = @($items.ToArray())
        } | ConvertTo-Json -Depth 100
        [IO.File]::WriteAllText($transcriptPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }

    function Add-LogEntry {
        <#
        .SYNOPSIS
        Appends a timestamped event to the session log.
        #>
        param(
            [Parameter(Mandatory)][hashtable]$Entry
        )

        $Entry.time = [DateTimeOffset]::UtcNow.ToString('o')
        $line = $Entry | ConvertTo-Json -Compress -Depth 30
        [IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }

    function Get-UsageCount {
        <#
        .SYNOPSIS
        Reads a token count from one of the supported provider usage fields.
        #>
        param(
            $Usage,
            [string[]]$Paths
        )

        foreach ($path in $Paths) {
            $value = $Usage
            foreach ($part in $path.Split('.')) {
                if ($null -eq $value) { break }
                if ($value -is [System.Collections.IDictionary]) {
                    if ($value.Contains($part)) {
                        $value = $value[$part]
                    }
                    else {
                        $value = $null
                    }
                }
                else {
                    $property = $value.PSObject.Properties[$part]
                    if ($property) {
                        $value = $property.Value
                    }
                    else {
                        $value = $null
                    }
                }
            }
            if ($null -ne $value) {
                try { return [long]$value }
                catch { }
            }
        }
        return [long]0
    }

    $usageTotals = @{
        input_tokens       = [long]0
        output_tokens      = [long]0
        cached_tokens      = [long]0
        cache_write_tokens = [long]0
    }
    $lastUsageNote = $null
    $sessionTimer = [Diagnostics.Stopwatch]::StartNew()

    function Invoke-PowerShellTool {
        <#
        .SYNOPSIS
        Runs a model-requested command in the session's PowerShell environment.
        #>
        param(
            [string]$Command,
            [int]$TimeoutSeconds = 120
        )
        if ($TimeoutSeconds -lt 1 -or $TimeoutSeconds -gt 86400) {
            return 'timeout_seconds must be between 1 and 86400.'
        }
        if ($env:PSFREEHAND_SHELL_PIPE) {
            $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $env:PSFREEHAND_SHELL_PIPE, [IO.Pipes.PipeDirection]::InOut)
            try {
                $pipe.Connect(15000)
                $writer = [IO.StreamWriter]::new($pipe, [Text.UTF8Encoding]::new($false), 4096, $true)
                $reader = [IO.StreamReader]::new($pipe, [Text.UTF8Encoding]::new($false), $false, 4096, $true)
                $writer.AutoFlush = $true
                $writer.WriteLine(
                    (
                        @{
                            command         = $Command
                            timeout_seconds = $TimeoutSeconds
                        } | ConvertTo-Json -Compress
                    )
                )

                $line = $reader.ReadLine()
                if (-not $line) { return 'Persistent PowerShell session disconnected.' }
                $sessionResult = $line | ConvertFrom-Json -AsHashtable
                if ($sessionResult.ok) { return [string]$sessionResult.output }
                return [string]$sessionResult.error
            }
            catch {
                return "Persistent PowerShell command failed. $($_.Exception.Message)"
            }
            finally { $pipe.Dispose() }
        }
        $psi = [Diagnostics.ProcessStartInfo]::new((Get-Command pwsh).Source)
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.ArgumentList.Add('-NoLogo')
        $psi.ArgumentList.Add('-NoProfile')
        $psi.ArgumentList.Add('-NonInteractive')
        $psi.ArgumentList.Add('-Command')
        $psi.ArgumentList.Add($Command)
        $psi.WorkingDirectory = (Get-Location).Path
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $psi
        try {
            $null = $process.Start()
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
                $process.Kill($true)
                $process.WaitForExit()
                return "Command timed out after $TimeoutSeconds seconds."
            }
            $stdout = $stdoutTask.GetAwaiter().GetResult()
            $stderr = $stderrTask.GetAwaiter().GetResult()
            $result = $stdout
            if ($stderr) { $result += "`n[stderr]`n$stderr" }
            if (-not $result) { $result = '(no output)' }
            if ($process.ExitCode -ne 0) { $result += "`n[exit code $($process.ExitCode)]" }
            if ($result.Length -gt 40000) { $result = $result.Substring(0, 40000) + "`n[output truncated]" }
            return $result
        }
        catch {
            return "PowerShell command failed to start or finish. $($_.Exception.Message)"
        }
        finally {
            $process.Dispose()
        }
    }

    $tool = @{
        type        = 'function'
        name        = 'powershell'
        description = 'Run a PowerShell 7 command in the current working directory.'
        parameters  = @{
            type                 = 'object'
            properties           = @{
                command = @{
                    type        = 'string'
                    description = 'PowerShell code to run.'
                }
                timeout_seconds = @{
                    type        = 'integer'
                    description = 'Maximum runtime in seconds. Defaults to 120.'
                }
            }
            required             = @('command', 'timeout_seconds')
            additionalProperties = $false
        }
        strict      = $true
    }

    Save-Transcript

    while ($true) {
        for ($turn = 1; $turn -le $MaxTurns; $turn++) {
            # Adopt model-authored transcript edits before constructing each request.
            $edited = Get-Content -LiteralPath $transcriptPath -Raw | ConvertFrom-Json -AsHashtable
            if ($edited -isnot [System.Collections.IDictionary] -or $edited.items -isnot [array]) {
                throw "Transcript was edited into an invalid shape. Expected { items: [...] } in $transcriptPath"
            }
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $edited.items) { $items.Add($item) }

            $modelTimer = [Diagnostics.Stopwatch]::StartNew()
            if (-not $Quiet) { Write-Host "[turn $turn] Asking $Model..." }
            try {
                $turnInstructions = $systemPrompt
                if ($lastUsageNote) { $turnInstructions += "`n`n$lastUsageNote" }
                $response = Invoke-ModelTurn -Model $Model -Messages @($items.ToArray()) -Tools @($tool) -Instructions $turnInstructions -ApiBase $ApiBase -TimeoutSec 600
            }
            catch {
                $modelTimer.Stop()
                Write-Host "[turn $turn] Model request failed after $([math]::Round($modelTimer.Elapsed.TotalSeconds, 1))s." -ForegroundColor Red
                Add-LogEntry @{
                    event   = 'api_error'
                    message = $_.Exception.Message
                }
                throw
            }
            $modelTimer.Stop()

            $calls = @($response.Output | Where-Object { $_.type -eq 'function_call' })
            $elapsedSeconds = [math]::Round($modelTimer.Elapsed.TotalSeconds, 1)
            $sessionElapsedSeconds = [math]::Round($sessionTimer.Elapsed.TotalSeconds, 1)
            $usageProperty = $response.PSObject.Properties['Usage']
            $usage = if ($usageProperty) { $usageProperty.Value } else { $null }
            $inputTokens = Get-UsageCount -Usage $usage -Paths @('input_tokens', 'prompt_tokens')
            $outputTokens = Get-UsageCount -Usage $usage -Paths @('output_tokens', 'completion_tokens')
            $cachedTokens = Get-UsageCount -Usage $usage -Paths @('input_tokens_details.cached_tokens', 'cache_read_input_tokens')
            $cacheWriteTokens = Get-UsageCount -Usage $usage -Paths @('input_tokens_details.cache_write_tokens', 'cache_creation_input_tokens')
            $hasUsage = $null -ne $usage
            if ($hasUsage) {
                $usageTotals.input_tokens += $inputTokens
                $usageTotals.output_tokens += $outputTokens
                $usageTotals.cached_tokens += $cachedTokens
                $usageTotals.cache_write_tokens += $cacheWriteTokens
                $lastUsageNote = '[harness] Previous model call usage: context/input {0:N0} tokens; output {1:N0}; cached input {2:N0}; cache write {3:N0}; cumulative input {4:N0} (cached {5:N0}), output {6:N0}; request {7:N1}s; session {8:N1}s elapsed.' -f `
                    $inputTokens, $outputTokens, $cachedTokens, $cacheWriteTokens, $usageTotals.input_tokens, $usageTotals.cached_tokens, $usageTotals.output_tokens, $elapsedSeconds, $sessionElapsedSeconds
                if (-not $Quiet) {
                    Write-Host "[usage] Context/input $($inputTokens.ToString('N0')); output $($outputTokens.ToString('N0')); cached $($cachedTokens.ToString('N0')); total in $($usageTotals.input_tokens.ToString('N0')), out $($usageTotals.output_tokens.ToString('N0')); session ${sessionElapsedSeconds}s."
                }
            }
            else {
                $lastUsageNote = "[harness] Token usage was not reported for the previous model call; request time was ${elapsedSeconds}s and session time is ${sessionElapsedSeconds}s."
                if (-not $Quiet) { Write-Host '[usage] Provider did not report token counts.' }
            }
            if (-not $Quiet) { Write-Host "[turn $turn] Response received in ${elapsedSeconds}s. Tool calls: $($calls.Count)." }
            foreach ($outputItem in $response.Output) {
                if ($outputItem.type -eq 'message') {
                    foreach ($part in $outputItem.content) {
                        if ($part.type -eq 'output_text' -and $part.text) { Write-Output $part.text }
                    }
                }
                $items.Add($outputItem)
            }
            Save-Transcript
            Add-LogEntry @{
                event           = 'model_turn'
                turn            = $turn
                response_id     = $response.id
                calls           = $calls.Count
                usage           = $usage
                usage_summary   = @{
                    input_tokens             = $inputTokens
                    output_tokens            = $outputTokens
                    cached_tokens            = $cachedTokens
                    cache_write_tokens       = $cacheWriteTokens
                    cumulative_input_tokens  = $usageTotals.input_tokens
                    cumulative_cached_tokens = $usageTotals.cached_tokens
                    cumulative_output_tokens = $usageTotals.output_tokens
                }
                elapsed_seconds = [math]::Round($modelTimer.Elapsed.TotalSeconds, 3)
            }

            if (-not $calls.Count) { break }
            foreach ($call in $calls) {
                $toolTimer = [Diagnostics.Stopwatch]::StartNew()
                $arguments = $call.arguments | ConvertFrom-Json -AsHashtable
                $commandPreview = ([string]$arguments.command -replace '\s+', ' ').Trim()
                if ($commandPreview.Length -gt 100) { $commandPreview = $commandPreview.Substring(0, 97) + '...' }
                $timeoutSeconds = [int]($arguments.timeout_seconds ?? 120)
                if (-not $Quiet) { Write-Host "[tool] Running PowerShell command (timeout ${timeoutSeconds}s): $commandPreview" }
                try {
                    $result = Invoke-PowerShellTool -Command ([string]$arguments.command) -TimeoutSeconds $timeoutSeconds
                }
                catch {
                    $result = "Tool call error: $($_.Exception.Message)"
                }
                $toolTimer.Stop()
                if (-not $Quiet) { Write-Host "[tool] Finished in $([math]::Round($toolTimer.Elapsed.TotalSeconds, 1))s. Output: $($result.Length) characters." }
                # A command may have edited transcript.json to manage context. Preserve that edit before adding its result.
                $edited = Get-Content -LiteralPath $transcriptPath -Raw | ConvertFrom-Json -AsHashtable
                if ($edited -isnot [System.Collections.IDictionary] -or $edited.items -isnot [array]) {
                    throw "Transcript was edited into an invalid shape. Expected { items: [...] } in $transcriptPath"
                }
                $items = [System.Collections.Generic.List[object]]::new()
                foreach ($item in $edited.items) { $items.Add($item) }
                $items.Add(@{
                        type    = 'function_call_output'
                        call_id = $call.call_id
                        output  = $result
                    }
                )
                Add-LogEntry @{
                    event           = 'tool'
                    name            = $call.name
                    call_id         = $call.call_id
                    output_chars    = $result.Length
                    elapsed_seconds = [math]::Round($toolTimer.Elapsed.TotalSeconds, 3)
                }
            }
            Save-Transcript
        }
        if ($turn -gt $MaxTurns) { Write-Warning "Reached the maximum of $MaxTurns model turns. Resume with -Continue." }
        if (-not $interactiveMode) { break }
        $nextMessage = Read-Host 'You'
        if (-not $nextMessage -or $nextMessage -eq '/exit' -or $nextMessage -eq '/quit') { break }
        # Adopt edits made while Read-Host was waiting before adding the next user message.
        $edited = Get-Content -LiteralPath $transcriptPath -Raw | ConvertFrom-Json -AsHashtable
        if ($edited -isnot [System.Collections.IDictionary] -or $edited.items -isnot [array]) {
            throw "Transcript was edited into an invalid shape. Expected { items: [...] } in $transcriptPath"
        }
        $items = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $edited.items) { $items.Add($item) }
        $items.Add(@{
                role    = 'user'
                content = $nextMessage
            }
        )
        Save-Transcript
    }
}
