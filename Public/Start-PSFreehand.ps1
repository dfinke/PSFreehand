function Start-PSFreehand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory,Position=0)][ValidateNotNullOrEmpty()][string]$Prompt,
        [string]$Model = $env:PSFREEHAND_MODEL
    )

    $launcher = Join-Path $PSScriptRoot '..\Private\Start-PSFreehand.ps1'
    $arguments = @{ Prompt = $Prompt }
    if ($PSBoundParameters.ContainsKey('Model')) { $arguments.Model = $Model }
    & $launcher @arguments
}
