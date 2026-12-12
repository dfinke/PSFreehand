BeforeAll {
    $manifestPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'PSFreehand.psd1'
    Import-Module $manifestPath -Force
}

AfterAll {
    Remove-Module PSFreehand -Force -ErrorAction SilentlyContinue
}

Describe 'PSFreehand release smoke tests' {
    It 'has a valid manifest and declares PSAISuite 0.14.0 or newer' {
        $manifest = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop

        $manifest.Name | Should -Be 'PSFreehand'
        $manifest.RequiredModules.Name | Should -Contain 'PSAISuite'
        ($manifest.RequiredModules | Where-Object Name -eq 'PSAISuite').Version | Should -BeGreaterOrEqual ([version]'0.14.0')
    }

    It 'imports and exports the documented public commands' {
        Get-Command Invoke-PSFreehand -ErrorAction Stop | Should -Not -BeNullOrEmpty
        Get-Command Start-PSFreehand -ErrorAction Stop | Should -Not -BeNullOrEmpty
    }

    It 'validates the Gallery publish path in WhatIf mode' {
        $publishScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'PublishToGallery.ps1'

        { & $publishScript -NuGetApiKey 'smoke-test-placeholder' -WhatIf } | Should -Not -Throw
    }

    It 'records a successful model turn without making a network request' {
        $sessionPath = Join-Path ([IO.Path]::GetTempPath()) ('psfreehand-smoke-' + [guid]::NewGuid().ToString('N'))
        $mockResponse = [pscustomobject]@{
            id = 'resp_smoke_test'
            Output = @(
                [pscustomobject]@{
                    type = 'message'
                    content = @(
                        [pscustomobject]@{
                            type = 'output_text'
                            text = 'Smoke test response'
                        }
                    )
                }
            )
            Usage = [pscustomobject]@{
                input_tokens = 11
                output_tokens = 4
            }
        }

        Mock -CommandName Invoke-ModelTurn -ModuleName PSFreehand -MockWith { $mockResponse }

        try {
            $reply = Invoke-PSFreehand -Task 'Smoke test prompt' -Model 'openai:smoke-test' -Session $sessionPath -Quiet
            $transcript = Get-Content -LiteralPath (Join-Path $sessionPath 'transcript.json') -Raw | ConvertFrom-Json -AsHashtable
            $logEntries = Get-Content -LiteralPath (Join-Path $sessionPath 'session.jsonl') | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable }

            $reply | Should -Contain 'Smoke test response'
            $transcript.items.Count | Should -Be 2
            $transcript.items[0].content | Should -Be 'Smoke test prompt'
            $transcript.items[1].content[0].text | Should -Be 'Smoke test response'
            $logEntries.event | Should -Contain 'model_turn'
            $logEntries.usage_summary.input_tokens | Should -Be 11
        }
        finally {
            Remove-Item -LiteralPath $sessionPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
