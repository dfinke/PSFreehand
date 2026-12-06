[CmdletBinding()]
param(
    [string]$Destination = (Join-Path (($env:PSModulePath -split [IO.Path]::PathSeparator)[0]) 'PSFreehand')
)

$ErrorActionPreference = 'Stop'
$source = $PSScriptRoot
$null = New-Item -ItemType Directory -Path $Destination -Force
$exclude = @('.git', '.psfreehand', 'data', 'test', 'tests', '__tests__')
Get-ChildItem -LiteralPath $source -Force | Where-Object { $_.Name -notin $exclude } | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $Destination -Recurse -Force
}
Write-Host "Installed PSFreehand to $Destination"
