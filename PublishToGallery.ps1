[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$NuGetApiKey = $env:NugetAPIKey
)

$ErrorActionPreference = 'Stop'
$manifest = Join-Path $PSScriptRoot 'PSFreehand.psd1'
$module = Test-ModuleManifest -Path $manifest -ErrorAction Stop
if (-not $NuGetApiKey) { throw 'Set NugetAPIKey or pass -NuGetApiKey.' }
if ($PSCmdlet.ShouldProcess('PowerShell Gallery', "Publish PSFreehand $($module.Version)")) {
    Publish-Module -Path $PSScriptRoot -NuGetApiKey $NuGetApiKey -ErrorAction Stop
}
