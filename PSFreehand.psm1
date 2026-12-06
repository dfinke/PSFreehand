$publicFunctions = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'Public') -Filter '*.ps1' -File -ErrorAction SilentlyContinue
foreach ($functionFile in $publicFunctions) { . $functionFile.FullName }

Import-Module PSAISuite -MinimumVersion 0.13.0 -ErrorAction Stop
Register-PSAIModelCompleter -CommandName 'Invoke-PSFreehand', 'Start-PSFreehand'
Export-ModuleMember -Function 'Invoke-PSFreehand', 'Start-PSFreehand'
