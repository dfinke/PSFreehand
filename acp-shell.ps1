# A persistent PowerShell runspace for one ACP conversation.
#requires -Version 7.0
param(
    [Parameter(Mandatory)][string]$PipeName,
    [Parameter(Mandatory)][string]$InitialDirectory
)

$ErrorActionPreference = 'Stop'
$runspace = [runspacefactory]::CreateRunspace()
$runspace.Open()
$runspace.SessionStateProxy.Path.SetLocation($InitialDirectory) | Out-Null
try {
    while ($true) {
        $pipe = [IO.Pipes.NamedPipeServerStream]::new($PipeName, [IO.Pipes.PipeDirection]::InOut, 1, [IO.Pipes.PipeTransmissionMode]::Byte, [IO.Pipes.PipeOptions]::None)
        try {
            $pipe.WaitForConnection()
            $reader = [IO.StreamReader]::new($pipe, [Text.UTF8Encoding]::new($false), $false, 4096, $true)
            $writer = [IO.StreamWriter]::new($pipe, [Text.UTF8Encoding]::new($false), 4096, $true)
            $writer.AutoFlush = $true
            $request = $reader.ReadLine() | ConvertFrom-Json -AsHashtable
            $ps = [powershell]::Create()
            $ps.Runspace = $runspace
            try {
                [void]$ps.AddScript([string]$request.command, $false)
                $async = $ps.BeginInvoke()
                $timeout = [Math]::Max(1, [int]$request.timeout_seconds)
                if (-not $async.AsyncWaitHandle.WaitOne($timeout * 1000)) {
                    $ps.Stop()
                    $result = @{ ok = $false; error = "Command timed out after $timeout seconds." }
                } else {
                    $objects = @($ps.EndInvoke($async))
                    $runspace.SessionStateProxy.SetVariable('PSFreehandLastResult', $objects)
                    $rendered = ($objects | Out-String -Width 180)
                    if ($rendered.Length -gt 40000) { $rendered = $rendered.Substring(0, 40000) + "`n[output truncated]" }
                    $errors = (@($ps.Streams.Error | ForEach-Object ToString) -join "`n")
                    $result = @{ ok = (-not $ps.HadErrors); output = $rendered; error = $errors }
                }
            } catch { $result = @{ ok = $false; error = $_.Exception.Message } }
            finally { $ps.Dispose() }
            $writer.WriteLine(($result | ConvertTo-Json -Depth 12 -Compress))
        } catch { [Console]::Error.WriteLine($_.Exception.Message) }
        finally { $pipe.Dispose() }
    }
} finally { $runspace.Dispose() }
