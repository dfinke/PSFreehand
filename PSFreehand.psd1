@{
    RootModule = 'PSFreehand.psm1'
    ModuleVersion = '0.2.1'
    GUID = 'c61dd5b7-9431-4df9-ae90-63a7e1809afe'
    Author = 'Doug Finke'
    Description = 'A PowerShell agent loop with editable transcript memory and PSAISuite model providers.'
    PowerShellVersion = '7.0'
    RequiredModules = @(@{ ModuleName = 'PSAISuite'; ModuleVersion = '0.14.0' })
    FunctionsToExport = @('Invoke-PSFreehand', 'Start-PSFreehand')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('AI', 'Agent', 'PowerShell', 'PSAISuite', 'Freehand')
            ProjectUri = 'https://github.com/dfinke/PSFreehand'
            LicenseUri = 'https://github.com/dfinke/PSFreehand/blob/main/LICENSE'
            ReleaseNotes = 'Requires PSAISuite 0.14.0 or newer and clarifies installation and ACP setup.'
        }
    }
}
