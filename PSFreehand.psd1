@{
    RootModule = 'PSFreehand.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'c61dd5b7-9431-4df9-ae90-63a7e1809afe'
    Author = 'Doug Finke'
    Description = 'A PowerShell agent loop with editable transcript memory and PSAISuite model providers.'
    PowerShellVersion = '7.0'
    RequiredModules = @(@{ ModuleName = 'PSAISuite'; ModuleVersion = '0.13.0' })
    FunctionsToExport = @('Invoke-PSFreehand', 'Start-PSFreehand')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('AI', 'Agent', 'PowerShell', 'PSAISuite', 'Freehand')
            ProjectUri = 'https://github.com/dfinke/PSFreehand'
            LicenseUri = 'https://github.com/dfinke/PSFreehand/blob/main/LICENSE'
            ReleaseNotes = 'Initial PowerShell Gallery package.'
        }
    }
}
