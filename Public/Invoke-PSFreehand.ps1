function Invoke-PSFreehand {
    [CmdletBinding()]
    param(
        [Parameter(Position=0)][string]$Task,
        [string]$Model = $env:PSFREEHAND_MODEL,
        [string]$ApiBase = $env:PSFREEHAND_API_BASE,
        [string]$Session = $env:PSFREEHAND_SESSION,
        [int]$MaxTurns = 100,
        [switch]$Continue,
        [switch]$Interactive
    )

    $runner = Join-Path $PSScriptRoot '..\Private\PSFreehand.ps1'
    $args = @{}
    foreach ($name in 'Task','Model','ApiBase','Session','MaxTurns','Continue','Interactive') {
        if ($PSBoundParameters.ContainsKey($name)) { $args[$name] = $PSBoundParameters[$name] }
    }
    & $runner @args
}
