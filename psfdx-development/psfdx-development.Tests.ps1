# Ensure clean slate and load local dependency module first
Get-Module -Name 'psfdx-development','psfdx-metadata','psfdx','psfdx-data' -All | ForEach-Object {
    try { Remove-Module -ModuleInfo $_ -Force -ErrorAction Stop } catch { }
}

# Import local psfdx-metadata so RequiredModules resolves from repo
$metadataManifest = Join-Path -Path $PSScriptRoot -ChildPath '..\psfdx-metadata\psfdx-metadata.psd1'
Import-Module $metadataManifest -Force | Out-Null

# Import base psfdx module used by shared helpers
$psfdxManifest = Join-Path -Path $PSScriptRoot -ChildPath '..\psfdx\psfdx.psd1'
Import-Module $psfdxManifest -Force | Out-Null

# The Apex and code coverage queries run through Select-SalesforceRecords, which lives in psfdx-data. -Global: a module only sees another module's commands when they are global.
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../psfdx-data/psfdx-data.psd1') -Force -Global | Out-Null

# Import module under test so InModuleScope can find it
$moduleManifest = Join-Path -Path $PSScriptRoot -ChildPath 'psfdx-development.psd1'
Import-Module $moduleManifest -Force | Out-Null

Describe 'psfdx-development basics' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce {
                $text = $FilePath + ' ' + ($Arguments -join ' ')
                switch -Regex ($text) {
                    'sf plugins --core --json' {
                        return '[{"name":"@salesforce/plugin-lightning-dev","version":"1.0.0"}]'
                    }
                    'sf config get target-dev-hub' {
                        return '{"status":0,"result":{"target-dev-hub":[{"name":"target-dev-hub","value":"DevHub"}]}}'
                    }
                    Default {
                        return '{"status":0,"result":{"successes":[{"name":"target-config"}]}}'
                    }
                }
            }
        }
        It 'starts LWC dev server with sf command' {
            Start-SalesforceLwcDevServer | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|app' }
        }
        It 'starts LWC dev server in component mode with name and target org' {
            Start-SalesforceLwcDevServer -Mode Component -Name 'my comp' -TargetOrg me | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|component|--name|my comp|--target-org|me' }
        }
        It 'starts LWC dev server in site mode' {
            Start-SalesforceLwcDevServer -Mode Site -Name 'My Site' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|site|--name|My Site' }
        }
        It 'starts LWC dev server app with device type' {
            Start-SalesforceLwcDevServer -Mode App -Name MyApp -DeviceType ios | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|app|--name|MyApp|--device-type|ios' }
        }
        It 'rejects device type outside app mode' {
            { Start-SalesforceLwcDevServer -Mode Site -DeviceType ios } | Should -Throw -ExpectedMessage '-DeviceType is only supported with -Mode App.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'lightning|dev*' }
        }
        It 'throws an actionable error when the lightning dev plugin is missing' {
            Mock Invoke-Salesforce { return '[{"name":"@salesforce/plugin-apex"}]' }
            { Start-SalesforceLwcDevServer } | Should -Throw -ExpectedMessage "*Install-SalesforceLwcDevServer*"
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'lightning|dev*' }
        }
        It 'installs the lightning dev plugin' {
            Install-SalesforceLwcDevServer | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'plugins|install|@salesforce/plugin-lightning-dev' }
        }
        It 'scaffolds a Jest test without calling sf' {
            $project = Join-Path $TestDrive 'my project'
            $lwc = Join-Path $project 'force-app/main/default/lwc/myComp'
            New-Item -ItemType Directory -Path $lwc -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $lwc 'myComp.js') -Value '// component'
            $file = New-SalesforceJestTest -LwcName myComp -ProjectPath $project
            $file.Name | Should -Be 'myComp.test.js'
            $text = Get-Content -LiteralPath $file.FullName -Raw
            $text | Should -Match "import myComp from 'c/myComp';"
            $text | Should -Match "createElement\('c-my-comp'"
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
        It 'refuses to overwrite an existing Jest test without -Force' {
            $project = Join-Path $TestDrive 'proj2'
            $lwc = Join-Path $project 'force-app/main/default/lwc/abc'
            New-Item -ItemType Directory -Path (Join-Path $lwc '__tests__') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $lwc 'abc.js') -Value '// component'
            Set-Content -LiteralPath (Join-Path $lwc '__tests__/abc.test.js') -Value 'old'
            { New-SalesforceJestTest -LwcName abc -ProjectPath $project } | Should -Throw -ExpectedMessage '*already exists*'
            New-SalesforceJestTest -LwcName abc -ProjectPath $project -Force | Out-Null
            (Get-Content -LiteralPath (Join-Path $lwc '__tests__/abc.test.js') -Raw) | Should -Match 'createElement'
        }
        It 'throws when the LWC component file is absent' {
            $project = Join-Path $TestDrive 'proj3'
            New-Item -ItemType Directory -Path $project -Force | Out-Null
            { New-SalesforceJestTest -LwcName missing -ProjectPath $project } | Should -Throw -ExpectedMessage '*does not exist*'
        }
        It 'sets project target org with equals syntax' {
            Set-SalesforceTargetOrg -Value 'user@example' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|set|target-org=user@example|--json' }
        }
        It 'removes project target org' {
            Remove-SalesforceTargetOrg | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|unset|target-org|--json' }
        }
        It 'removes project target org globally' {
            Remove-SalesforceTargetOrg -Global | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|unset|target-org|--global|--json' }
        }
        It 'sets default dev hub with equals syntax' {
            Set-SalesforceTargetDevHub -Value 'DevHubAlias' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|set|target-dev-hub=DevHubAlias|--json' }
        }
        It 'sets default dev hub globally' {
            Set-SalesforceTargetDevHub -Value 'DevHubAlias' -Global | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|set|target-dev-hub=DevHubAlias|--global|--json' }
        }
        It 'gets default dev hub' {
            Get-SalesforceTargetDevHub | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|get|target-dev-hub|--json' }
        }
        It 'gets default dev hub globally without passing --global, which sf config get does not accept' {
            Get-SalesforceTargetDevHub -Global | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|get|target-dev-hub|--json' }
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like '*--global*' }
        }
        Context 'Get-SalesforceTargetOrg and Get-SalesforceTargetDevHub with -Global' {
            It 'returns the entry only when it is set globally' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"name":"target-org","value":"me@example.com","location":"Global","success":true}]}' }
                $r = @(Get-SalesforceTargetOrg -Global)
                $r.Count | Should -Be 1
                $r[0].value | Should -Be 'me@example.com'
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|get|target-org|--json' }
            }
            It 'returns nothing when the value is only set locally' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"name":"target-dev-hub","value":"hub","location":"Local","success":true}]}' }
                @(Get-SalesforceTargetDevHub -Global).Count | Should -Be 0
            }
            It 'returns the entry whatever its location when -Global is not given' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"name":"target-org","value":"me@example.com","location":"Local","success":true}]}' }
                $r = @(Get-SalesforceTargetOrg)
                $r.Count | Should -Be 1
                $r[0].location | Should -Be 'Local'
            }
        }
        It 'removes default dev hub' {
            Remove-SalesforceTargetDevHub | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|unset|target-dev-hub|--json' }
        }
        It 'removes default dev hub globally' {
            Remove-SalesforceTargetDevHub -Global | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'config|unset|target-dev-hub|--global|--json' }
        }
    }
}

Describe 'Test-SalesforceApex command building' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce {
                '{"status":0,"result":{"tests":[],"summary":{"outcome":"Passed","testRunCoverage":"100%"}}}'
            }
        }
        It 'runs specified class synchronously with target org and json' {
            Test-SalesforceApex -ClassName 'MyClass' -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { (($Arguments -join '|') -like 'apex|run|test|*') -and (($Arguments -join '|') -like '*|--tests|MyClass*') -and (($Arguments -join '|') -like '*|--target-org|me*') -and (($Arguments -join '|') -like '*|--result-format|json*') }
        }
        It 'throws if output directory does not exist' {
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            $threw = $false
            try {
                Test-SalesforceApex -OutputDirectory $missing | Out-Null
            }
            catch {
                $threw = $true
                $_.Exception.Message | Should -Be "Output directory '$missing' does not exist."
            }
            $threw | Should -BeTrue "Expected Test-SalesforceApex to throw when output directory is missing."
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
        It 'passes output directory when path exists' {
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Test-SalesforceApex -OutputDirectory $existing.FullName | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -like "apex|run|test*|--output-dir|$($existing.FullName)*" }
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }
        It 'throws if TestsInProject has no apex tests' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            Push-Location $tempRoot.FullName
            try {
                $clsPath = Join-Path (Get-Location).Path 'NotATest.cls'
                Set-Content -Path $clsPath -Value 'public class NotATest {}' -Encoding UTF8
                $threw = $false
                try {
                    Test-SalesforceApex -TestsInProject | Out-Null
                }
                catch {
                    $threw = $true
                    $_.Exception.Message | Should -Be "No Apex test classes found in the project."
                }
                $threw | Should -BeTrue "Expected Test-SalesforceApex to throw when no Apex tests found."
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            finally {
                Pop-Location
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }
        It 'adds tests from project folder as repeated --tests parameters' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            Push-Location $tempRoot.FullName
            try {
                $first = Join-Path (Get-Location).Path 'first.cls'
                $secondFolder = Join-Path (Get-Location).Path 'sub'
                $second = Join-Path $secondFolder 'second.cls'
                New-Item -Path $secondFolder -ItemType Directory -Force | Out-Null
                Set-Content -Path $first -Value '@isTest public class first {}' -Encoding UTF8
                Set-Content -Path $second -Value '@isTest private class second {}' -Encoding UTF8

                Test-SalesforceApex -TestsInProject | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter {
                    (($Arguments -join '|') -like 'apex|run|test|*') -and
                    (($Arguments -join '|') -like '*|--tests|first*') -and
                    (($Arguments -join '|') -like '*|--tests|second*')
                }
            }
            finally {
                Pop-Location
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }
    }
}

Describe 'New-SalesforceApexClass' {
    InModuleScope 'psfdx-development' {
        It 'throws if output directory does not exist' {
            Mock Invoke-Salesforce {}
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            $threw = $false
            try {
                New-SalesforceApexClass -Name 'MyClass' -OutputDirectory $missing
            }
            catch {
                $threw = $true
                $_.Exception.Message | Should -Be "Output directory '$missing' does not exist."
            }
            $threw | Should -BeTrue "Expected New-SalesforceApexClass to throw when output directory is missing."
            Assert-MockCalled Invoke-Salesforce -Times 0
        }

        It 'passes output directory when path exists' {
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Mock Invoke-Salesforce {}
                New-SalesforceApexClass -Name 'MyClass' -OutputDirectory $existing.FullName
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "template|generate|apex|class|--name|MyClass|--template|DefaultApexClass|--output-dir|$($existing.FullName)" }
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }

        It 'passes an output directory with spaces as one argument' {
            Mock Invoke-Salesforce {}
            $dir = New-Item -Path (Join-Path $TestDrive 'my classes dir') -ItemType Directory
            New-SalesforceApexClass -Name 'MyClass' -OutputDirectory $dir.FullName
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { $Arguments.Count -eq 10 -and $Arguments[9] -eq $dir.FullName }
        }

        It 'omits output directory validation when not provided' {
            Mock Invoke-Salesforce {}
            Mock Test-Path { throw "Test-Path should not be called" }
            New-SalesforceApexClass -Name 'DefaultClass'
            $expected = 'template|generate|apex|class|--name|DefaultClass|--template|DefaultApexClass'
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
    }
}

Describe 'New-SalesforceApexTrigger' {
    InModuleScope 'psfdx-development' {
        It 'throws if output directory does not exist' {
            Mock Invoke-Salesforce {}
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            $threw = $false
            try {
                New-SalesforceApexTrigger -Name 'MyTrigger' -OutputDirectory $missing
            }
            catch {
                $threw = $true
                $_.Exception.Message | Should -Be "Output directory '$missing' does not exist."
            }
            $threw | Should -BeTrue "Expected New-SalesforceApexTrigger to throw when output directory is missing."
            Assert-MockCalled Invoke-Salesforce -Times 0
        }

        It 'passes options when path exists' {
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Mock Invoke-Salesforce {}
                New-SalesforceApexTrigger -Name 'MyTrigger' -SObject 'Account' -OutputDirectory $existing.FullName
                $expected = "template|generate|apex|trigger|--name|MyTrigger|--event|before insert|--sobject|Account|--output-dir|$($existing.FullName)"
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq $expected }
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }

        It 'passes an output directory with spaces as one argument' {
            Mock Invoke-Salesforce {}
            $dir = New-Item -Path (Join-Path $TestDrive 'my classes dir') -ItemType Directory
            New-SalesforceApexClass -Name 'MyClass' -OutputDirectory $dir.FullName
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { $Arguments.Count -eq 10 -and $Arguments[9] -eq $dir.FullName }
        }

        It 'omits output directory validation when not provided' {
            Mock Invoke-Salesforce {}
            Mock Test-Path { throw "Test-Path should not be called" }
            New-SalesforceApexTrigger -Name 'DefaultTrigger'
            $expected = 'template|generate|apex|trigger|--name|DefaultTrigger|--event|before insert'
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
    }
}

Describe 'Watch-SalesforceApexAction' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Describe-SalesforceMetadataTypes { @('ApexClass', 'ApexTrigger') } -ModuleName 'psfdx-metadata'
        }

        It 'deploys component and runs tests when apex class changes' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $file = Join-Path $tempRoot.FullName 'Sample.cls'
                Set-Content -Path $file -Value 'public class Sample {}' -Encoding UTF8

                Mock Invoke-Salesforce {
                    return '{"status":0,"result":{"command":"deploy","details":{"tests":{"successes":[{"name":"SampleTest"}]}}}}'
                }
                Mock Get-SalesforceApexTestClassNames { param($FilePath,$ProjectFolder) return @('SampleTest') }

                $result = Watch-SalesforceApexAction -FilePath $file -ProjectFolder $tempRoot.FullName -IgnoreErrors

                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { (($Arguments -join '|') -like 'project|deploy|start|--metadata|ApexClass:Sample*') -and (($Arguments -join '|') -like '*--tests|SampleTest*') -and (($Arguments -join '|') -like '*--test-level|RunSpecifiedTests*') -and (($Arguments -join '|') -like '*--ignore-errors*') }
                $result.command | Should -Be 'deploy'
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }

        It 'skips non-apex files' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $file = Join-Path $tempRoot.FullName 'README.txt'
                Set-Content -Path $file -Value 'not apex' -Encoding UTF8

                Mock Invoke-Salesforce { throw 'Should not deploy' }

                $result = Watch-SalesforceApexAction -FilePath $file -ProjectFolder $tempRoot.FullName
                $result | Should -BeNullOrEmpty
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }

        It 'deploys but skips tests when no apex tests exist' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $file = Join-Path $tempRoot.FullName 'Sample.trigger'
                Set-Content -Path $file -Value 'trigger Sample on Account (before insert) {}' -Encoding UTF8

                Mock Invoke-Salesforce {
                    return '{"status":0,"result":{"command":"deploy"}}'
                }
                Mock Get-SalesforceApexTestClassNames { param($FilePath,$ProjectFolder) return @() }

                $result = Watch-SalesforceApexAction -FilePath $file -ProjectFolder $tempRoot.FullName
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { (($Arguments -join '|') -like 'project|deploy|start|--metadata|ApexTrigger:Sample*') -and (($Arguments -join '|') -notlike '*--tests*') -and (($Arguments -join '|') -notlike '*--ignore-errors*') }
                $result.command | Should -Be 'deploy'
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Get-SalesforceApexTestClassNames' {
    InModuleScope 'psfdx-development' {
        It 'returns all test classes within a project folder' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $testOne = Join-Path $tempRoot.FullName 'SampleTest.cls'
                $nested = Join-Path $tempRoot.FullName 'nested'
                New-Item -Path $nested -ItemType Directory | Out-Null
                $testTwo = Join-Path $nested 'AnotherTest.cls'
                Set-Content -Path $testOne -Value '@isTest public class SampleTest { @isTest static void exerciseSample() { Sample.handle(); } }' -Encoding UTF8
                Set-Content -Path $testTwo -Value '@isTest private class AnotherTest { @isTest static void exerciseSampleDependency() { Sample.handle(); } }' -Encoding UTF8

                $result = Get-SalesforceApexTestClassNames -ProjectFolder $tempRoot.FullName
                $result | Should -Contain 'SampleTest'
                $result | Should -Contain 'AnotherTest'
                $result.Count | Should -Be 2
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Get-SalesforceApexTestClassNamesFromFile' {
    InModuleScope 'psfdx-development' {
        It 'returns only the class when file is a test class' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $grand = Join-Path $tempRoot.FullName 'grand'
                $parent = Join-Path $grand 'parent'
                New-Item -Path $parent -ItemType Directory -Force | Out-Null

                $file = Join-Path $parent 'SampleTest.cls'
                Set-Content -Path $file -Value '@isTest public class SampleTest {}' -Encoding UTF8

                $result = Get-SalesforceApexTestClassNamesFromFile -FilePath $file
                $result | Should -Be @('SampleTest')
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }

        It 'returns all discovered test classes when file is not a test class' {
            $tempRoot = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                $grand = Join-Path $tempRoot.FullName 'grand'
                $parent = Join-Path $grand 'parent'
                New-Item -Path $parent -ItemType Directory -Force | Out-Null

                $classFile = Join-Path $parent 'Sample.cls'
                Set-Content -Path $classFile -Value 'public class Sample {}' -Encoding UTF8

                $testOne = Join-Path $grand 'SampleTest.cls'
                $nested = Join-Path $grand 'nested'
                New-Item -Path $nested -ItemType Directory -Force | Out-Null
                $testTwo = Join-Path $nested 'AnotherTest.cls'
                Set-Content -Path $testOne -Value '@isTest public class SampleTest {}' -Encoding UTF8
                Set-Content -Path $testTwo -Value '@isTest private class AnotherTest {}' -Encoding UTF8

                $result = Get-SalesforceApexTestClassNamesFromFile -FilePath $classFile
                $result | Should -Contain 'SampleTest'
                $result.Count | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tempRoot.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Test-SalesforceApexTestReference' {
    # Lives in psfdx-shared, which is imported into the psfdx-development module scope
    InModuleScope 'psfdx-development' {
        It 'does not treat a substring match as a reference' {
            # 'AccountHelperTest' contains 'Account' but tests AccountHelper, not Account
            $dir = Join-Path $TestDrive 'classes'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $file = Join-Path $dir 'AccountHelperTest.cls'
            Set-Content -Path $file -Value '@isTest public class AccountHelperTest { AccountHelper h; }' -Encoding UTF8

            Test-SalesforceApexTestReference -Path $file -ClassName 'Account'       | Should -BeFalse
            Test-SalesforceApexTestReference -Path $file -ClassName 'AccountHelper' | Should -BeTrue
        }

        It 'matches the <Class>Test / <Class>Tests / Test<Class> naming conventions' {
            $dir = Join-Path $TestDrive 'conv'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            foreach ($name in 'SampleTest', 'SampleTests', 'TestSample') {
                $file = Join-Path $dir "$name.cls"
                Set-Content -Path $file -Value "@isTest public class $name {}" -Encoding UTF8
                Test-SalesforceApexTestReference -Path $file -ClassName 'Sample' | Should -BeTrue -Because "$name follows the convention"
            }
        }

        It 'matches a whole-word reference in the test body' {
            $dir = Join-Path $TestDrive 'body'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $file = Join-Path $dir 'SomeOtherSuite.cls'
            Set-Content -Path $file -Value '@isTest public class SomeOtherSuite { Order o = Order.build(); }' -Encoding UTF8
            Test-SalesforceApexTestReference -Path $file -ClassName 'Order'    | Should -BeTrue
            Test-SalesforceApexTestReference -Path $file -ClassName 'OrderXyz' | Should -BeFalse
        }
    }
}

Describe 'Get-SalesforceApexTestClassNamesFromFile false positives' {
    InModuleScope 'psfdx-development' {
        It 'excludes a test class that merely shares a name prefix' {
            $root = Join-Path $TestDrive 'force-app'
            $classes = Join-Path $root 'classes'
            New-Item -ItemType Directory -Path $classes -Force | Out-Null
            Set-Content -Path (Join-Path $classes 'Account.cls') -Value 'public class Account {}' -Encoding UTF8
            Set-Content -Path (Join-Path $classes 'AccountHelperTest.cls') -Value '@isTest public class AccountHelperTest { AccountHelper h; }' -Encoding UTF8

            $result = Get-SalesforceApexTestClassNamesFromFile -FilePath (Join-Path $classes 'Account.cls')
            @($result) | Should -Not -Contain 'AccountHelperTest'
        }
    }
}

Describe 'Watcher helpers tolerate missing files' {
    InModuleScope 'psfdx-development' {
        It 'Get-SalesforceType returns empty for a null file name' {
            Get-SalesforceType -FileName $null | Should -Be ''
        }
        It 'Get-SalesforceName parses the path without touching the filesystem' {
            # The watcher also fires for files already renamed or deleted
            Get-SalesforceName -FileName (Join-Path $TestDrive 'never-existed\Deleted.cls') | Should -Be 'Deleted'
        }
    }
}

Describe 'Test-SalesforceApex with an unusable CLI response' {
    InModuleScope 'psfdx-development' {
        It 'reports a missing summary instead of a null method call' {
            Mock Invoke-Salesforce { '{"status":0,"result":{}}' }
            { Test-SalesforceApex -ClassName 'Foo' -ErrorAction Stop } |
                Should -Throw -ExpectedMessage '*no test summary*'
        }

        # PSF-64: with --json (added by Invoke-Salesforce) a failed run returns the CLI's JSON error body.
        It 'reports the CLI message when the run fails, for example for an unknown class' {
            Mock Invoke-Salesforce { '{"status":1,"name":"INVALID_INPUT","message":"This class name''s value is invalid: NoSuchTest. Provide the name of an Apex class that has test methods.","exitCode":1}' }
            { Test-SalesforceApex -ClassName 'NoSuchTest' -ErrorAction Stop } |
                Should -Throw -ExpectedMessage "*This class name's value is invalid: NoSuchTest*"
        }
    }
}

Describe 'New-SalesforceProject -DefaultUserName' {
    InModuleScope 'psfdx-development' {
        It 'sets the target org by value from inside the generated project' {
            $work = Join-Path $TestDrive 'work'
            $project = Join-Path $work 'DemoProj'
            New-Item -ItemType Directory -Path $project -Force | Out-Null

            Mock Invoke-Salesforce { '{"status":0,"result":{"outputDir":"' + ($work -replace '\\', '\\') + '"}}' }
            Mock Set-SalesforceTargetOrg { }

            New-SalesforceProject -Name 'DemoProj' -DefaultUserName 'me@example.com' | Out-Null

            # -Value is the only parameter Set-SalesforceTargetOrg accepts; the old code
            # passed -DefaultUserName/-ProjectFolder and always failed to bind.
            Assert-MockCalled Set-SalesforceTargetOrg -Times 1 -ParameterFilter { $Value -eq 'me@example.com' }
        }

        It 'runs the current sf template generate project command' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"outputDir":"x"}}' }
            New-SalesforceProject -Name 'DemoProj' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -like 'template|generate|project|--name|DemoProj*' }
        }
    }
}

Describe 'New-SalesforceProject compute template' {
    InModuleScope 'psfdx-development' {
        BeforeEach { Mock Invoke-Salesforce { '{"status":0,"result":{"outputDir":"x"}}' } }
        It 'passes the compute template, language and contact email' {
            New-SalesforceProject -Name mycompute -Template compute -ComputeLanguage python -ComputeContactEmail dev@example.com | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|project|--name|mycompute|--compute-language|python|--compute-contact-email|dev@example.com|--template|compute|--json' }
        }
        It 'passes the compute template with a Node.js app and no email' {
            New-SalesforceProject -Name mycompute -Template compute -ComputeLanguage node | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|project|--name|mycompute|--compute-language|node|--template|compute|--json' }
        }
        It 'requires -ComputeLanguage with the compute template' {
            { New-SalesforceProject -Name mycompute -Template compute } | Should -Throw -ExpectedMessage '*-ComputeLanguage is required*'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'rejects the compute flags with another template' {
            { New-SalesforceProject -Name p -ComputeLanguage node } | Should -Throw -ExpectedMessage '*valid only with -Template compute*'
            { New-SalesforceProject -Name p -ComputeContactEmail a@b.c } | Should -Throw -ExpectedMessage '*valid only with -Template compute*'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'rejects an unknown compute language' {
            { New-SalesforceProject -Name p -Template compute -ComputeLanguage java } | Should -Throw
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
    }
}

Describe 'New-SalesforceComputeApp' {
    InModuleScope 'psfdx-development' {
        BeforeEach { Mock Invoke-Salesforce { '{"status":0,"result":{"created":["a"]}}' } }
        It 'builds the Node.js example' {
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|compute|--name|mycompute|--compute-language|node|--json' }
        }
        It 'builds the Python example with a contact email' {
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage python -ComputeContactEmail dev@example.com -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|compute|--name|mycompute|--compute-language|python|--compute-contact-email|dev@example.com|--json' }
        }
        It 'passes an existing output directory' {
            $dir = Join-Path $TestDrive 'computeApps'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -OutputDirectory $dir -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|compute|--name|mycompute|--compute-language|node|--output-dir|$dir|--json" }
        }
        It 'leaves a missing output directory to the CLI' {
            $dir = Join-Path $TestDrive 'not-yet/computeApps'
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -ComputeContactEmail dev@example.com -OutputDirectory $dir -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|compute|--name|mycompute|--compute-language|node|--compute-contact-email|dev@example.com|--output-dir|$dir|--json" }
        }
        It 'stops when the app folder already exists, unless -Force' {
            $dir = Join-Path $TestDrive 'existing/computeApps'
            New-Item -ItemType Directory -Path (Join-Path $dir 'mycompute') -Force | Out-Null
            { New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -OutputDirectory $dir -Confirm:$false } | Should -Throw -ExpectedMessage '*already exists*'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -OutputDirectory $dir -Force -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|compute|--name|mycompute|--compute-language|node|--output-dir|$dir|--json" }
        }
        It 'makes no CLI call with -WhatIf' {
            New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'rejects an unknown language' {
            { New-SalesforceComputeApp -Name mycompute -ComputeLanguage java } | Should -Throw
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'checks the default package directory of the project, from a subfolder of it' {
            $root = Join-Path $TestDrive 'custom-project'
            $sub = Join-Path $root 'scripts'
            New-Item -ItemType Directory -Path $sub, (Join-Path $root 'src/main/default/computeApps/mycompute') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $root 'sfdx-project.json') -Value '{"packageDirectories":[{"path":"other"},{"path":"src","default":true}]}'
            Push-Location -LiteralPath $sub
            try {
                { New-SalesforceComputeApp -Name mycompute -ComputeLanguage node -Confirm:$false } | Should -Throw -ExpectedMessage '*already exists*'
            } finally { Pop-Location }
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'is exported' {
            (Get-Module psfdx-development).ExportedFunctions.Keys | Should -Contain 'New-SalesforceComputeApp'
        }
    }
}

Describe 'Get-SalesforceApexClass' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            $json = '{"status":0,"result":{"records":[{"Id":"01pxx0000000001AAA","Name":"MyClass"}]}}'
            Mock Invoke-Salesforce { $json } -ModuleName 'psfdx-data'
        }
        It 'returns first record by name' {
            $rec = Get-SalesforceApexClass -Name 'MyClass' -TargetOrg 'me'
            $rec.Id   | Should -Be '01pxx0000000001AAA'
            $rec.Name | Should -Be 'MyClass'
        }
        It 'escapes the name in the query' {
            Get-SalesforceApexClass -Name "My'Class\" -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ModuleName 'psfdx-data' -ParameterFilter {
                ($Arguments -join '|') -eq 'data|query|--query|SELECT Id, Name, Body FROM ApexClass WHERE Name = ''My\''Class\\'' LIMIT 1|--target-org|me|--use-tooling-api|--result-format|json'
            }
        }
        It 'refuses a control character in the name and runs nothing' {
            { Get-SalesforceApexClass -Name ('a' + [char]1) } | Should -Throw -ExpectedMessage '*control character*'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ModuleName 'psfdx-data'
        }
    }
}

# SOQL builder and `sf data query --json` regression coverage (#172).
# Fixtures are sanitised copies of real `sf data query --json` output shapes: no tokens, no real org data.
Describe 'psfdx-development SOQL regression' {
    InModuleScope 'psfdx-development' {
        BeforeAll {
            $script:Empty = '{"status":0,"result":{"records":[],"totalSize":0,"done":true},"warnings":[]}'
            $script:NoAuth = '{"name":"NoAuthFoundError","message":"No authorization information found for nobody@example.com.","exitCode":1,"status":1,"warnings":[]}'
            $script:Malformed = '{"name":"MALFORMED_QUERY","message":"\nSELECT Id FROM\n          ^\nERROR at Row:1:Column:11\nunexpected token: FROM","exitCode":1,"status":1,"warnings":[]}'
        }

        Context 'Get-SalesforceApexClass' {
            It 'escapes the name <Name>' -ForEach @(
                @{ Name = 'apostrophe'; Value = "My'Class";         Literal = "'My\'Class'" }
                @{ Name = 'backslash';  Value = 'My\Class';         Literal = "'My\\Class'" }
                @{ Name = 'injection';  Value = "x' OR Name != '";  Literal = "'x\' OR Name != \''" }
                @{ Name = 'unicode';    Value = 'Klasse日本';         Literal = "'Klasse日本'" }
                @{ Name = 'percent';    Value = '100%_Class';       Literal = "'100%_Class'" }
            ) {
                Mock Invoke-Salesforce { $script:Empty } -ModuleName 'psfdx-data'
                Get-SalesforceApexClass -Name $Value | Out-Null
                $expected = "data|query|--query|SELECT Id, Name, Body FROM ApexClass WHERE Name = $Literal LIMIT 1|--use-tooling-api|--result-format|json"
                Assert-MockCalled Invoke-Salesforce -Times 1 -ModuleName 'psfdx-data' -ParameterFilter { ($Arguments -join '|') -eq $expected }
            }

            It 'returns nothing for zero records' {
                Mock Invoke-Salesforce { $script:Empty } -ModuleName 'psfdx-data'
                @(Get-SalesforceApexClass -Name 'Nope').Count | Should -Be 0
            }

            It 'throws the CLI message on an authentication error' {
                Mock Invoke-Salesforce { $script:NoAuth } -ModuleName 'psfdx-data'
                { Get-SalesforceApexClass -Name 'A' -TargetOrg 'nobody@example.com' } | Should -Throw -ExpectedMessage '*No authorization information found*'
            }
        }

        Context 'Get-SalesforceCodeCoverage' {
            It 'queries ApexCodeCoverage through the tooling API' {
                Mock Invoke-Salesforce { $script:Empty } -ModuleName 'psfdx-data'
                Get-SalesforceCodeCoverage -TargetOrg 'me' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ModuleName 'psfdx-data' -ParameterFilter {
                    ($Arguments -join '|') -eq 'data|query|--query|SELECT ApexTestClass.Name, TestMethodName, ApexClassOrTrigger.Name, NumLinesUncovered, NumLinesCovered, Coverage FROM ApexCodeCoverage |--target-org|me|--use-tooling-api|--result-format|json'
                }
            }

            It 'returns nothing for zero records' {
                Mock Invoke-Salesforce { $script:Empty } -ModuleName 'psfdx-data'
                @(Get-SalesforceCodeCoverage).Count | Should -Be 0
            }

            It 'throws the CLI message for a malformed query' {
                Mock Invoke-Salesforce { $script:Malformed } -ModuleName 'psfdx-data'
                { Get-SalesforceCodeCoverage } | Should -Throw -ExpectedMessage '*unexpected token: FROM*'
            }

            It 'throws the CLI message on an authentication error' {
                Mock Invoke-Salesforce { $script:NoAuth } -ModuleName 'psfdx-data'
                { Get-SalesforceCodeCoverage -TargetOrg 'nobody@example.com' } | Should -Throw -ExpectedMessage '*No authorization information found*'
            }
        }

        Context 'Get-SalesforceCodeCoverage -Aggregate' {
            BeforeEach {
                # Per-test rows would average to 50% for ServiceA (100% and 0%); the aggregate says 9 of 10 lines.
                $script:AggregateJson = '{"status":0,"result":{"records":[' +
                    '{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01p000000000001AAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"ServiceA"},"NumLinesCovered":9,"NumLinesUncovered":1},' +
                    '{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01q000000000002AAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"AccountTrigger"},"NumLinesCovered":2,"NumLinesUncovered":1},' +
                    '{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01p000000000003AAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"Constants"},"NumLinesCovered":0,"NumLinesUncovered":0},' +
                    '{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01p000000000004AAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"Untested"},"NumLinesCovered":0,"NumLinesUncovered":8},' +
                    '{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01p000000000006AAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"Exactly"},"NumLinesCovered":3,"NumLinesUncovered":1}' +
                    '],"totalSize":5,"done":true}}'
                $script:ClassJson = '{"status":0,"result":{"records":[' +
                    '{"attributes":{"type":"ApexClass"},"Id":"01p000000000001AAA","Name":"ServiceA","NamespacePrefix":"acme"},' +
                    '{"attributes":{"type":"ApexClass"},"Id":"01p000000000003AAA","Name":"Constants","NamespacePrefix":null},' +
                    '{"attributes":{"type":"ApexClass"},"Id":"01p000000000004AAA","Name":"Untested","NamespacePrefix":null},' +
                    '{"attributes":{"type":"ApexClass"},"Id":"01p000000000005AAA","Name":"NeverRun","NamespacePrefix":null},' +
                    '{"attributes":{"type":"ApexClass"},"Id":"01p000000000006AAA","Name":"Exactly","NamespacePrefix":null}' +
                    '],"totalSize":5,"done":true}}'
                $script:TriggerJson = '{"status":0,"result":{"records":[{"attributes":{"type":"ApexTrigger"},"Id":"01q000000000002AAA","Name":"AccountTrigger","NamespacePrefix":null}],"totalSize":1,"done":true}}'
                Mock Invoke-Salesforce -ModuleName 'psfdx-data' {
                    $query = $Arguments[3]
                    if ($query -like '*FROM ApexCodeCoverageAggregate*') { return $script:AggregateJson }
                    if ($query -like '*FROM ApexClass*') { return $script:ClassJson }
                    if ($query -like '*FROM ApexTrigger*') { return $script:TriggerJson }
                    throw "unexpected query $query"
                }
            }

            It 'queries the aggregate, classes and triggers through the tooling API' {
                Get-SalesforceCodeCoverage -Aggregate -TargetOrg 'me' | Out-Null
                foreach ($query in @(
                    'SELECT ApexClassOrTriggerId, ApexClassOrTrigger.Name, NumLinesCovered, NumLinesUncovered FROM ApexCodeCoverageAggregate',
                    'SELECT Id, Name, NamespacePrefix FROM ApexClass',
                    'SELECT Id, Name, NamespacePrefix FROM ApexTrigger')) {
                    $expected = "data|query|--query|$query|--target-org|me|--use-tooling-api|--result-format|json"
                    Assert-MockCalled Invoke-Salesforce -Times 1 -ModuleName 'psfdx-data' -ParameterFilter { ($Arguments -join '|') -eq $expected }
                }
            }

            It 'calculates coverage from the aggregate line counts, with name, Id, type and namespace' {
                $rows = @(Get-SalesforceCodeCoverage -Aggregate)
                $rows.Count | Should -Be 5
                $service = $rows | Where-Object Name -eq 'ServiceA'
                $service.CoveragePercent | Should -Be 90
                $service.CoveragePercent | Should -BeOfType [decimal]
                $service.NumLines | Should -Be 10
                $service.Type | Should -Be 'ApexClass'
                $service.NamespacePrefix | Should -Be 'acme'
                $service.Id | Should -Be '01p000000000001AAA'
                $service.Status | Should -Be 'Covered'
                $trigger = $rows | Where-Object Name -eq 'AccountTrigger'
                $trigger.Type | Should -Be 'ApexTrigger'
                $trigger.CoveragePercent | Should -Be 66.67
                ($rows | Where-Object Name -eq 'Untested').CoveragePercent | Should -Be 0
            }

            It 'gives no percentage, not 0 or 100, when there are no executable lines' {
                $constants = Get-SalesforceCodeCoverage -Aggregate -ApexClassOrTrigger 'constants'
                $constants.Status | Should -Be 'NoExecutableLines'
                $constants.CoveragePercent | Should -BeNullOrEmpty
                $constants.NumLines | Should -Be 0
            }

            It 'leaves out classes with no coverage data unless -IncludeMissing is given, and then marks them' {
                @(Get-SalesforceCodeCoverage -Aggregate).Name | Should -Not -Contain 'NeverRun'
                $missing = Get-SalesforceCodeCoverage -Aggregate -IncludeMissing | Where-Object Name -eq 'NeverRun'
                $missing.Status | Should -Be 'NoCoverageData'
                $missing.CoveragePercent | Should -BeNullOrEmpty
                $missing.NumLinesCovered | Should -BeNullOrEmpty
            }

            It 'returns only rows strictly below -Threshold, never rows without executable lines' {
                $below = @(Get-SalesforceCodeCoverage -Aggregate -Threshold 75)
                ($below.Name | Sort-Object) -join ',' | Should -Be 'AccountTrigger,Untested'
                $below.Name | Should -Not -Contain 'Exactly' -Because '75 percent is not below a threshold of 75'
                $below.Name | Should -Not -Contain 'Constants'
                $withMissing = @(Get-SalesforceCodeCoverage -Aggregate -Threshold 75 -IncludeMissing)
                $withMissing.Name | Should -Contain 'NeverRun'
            }

            It 'refuses -Threshold and -IncludeMissing without -Aggregate, before querying' {
                { Get-SalesforceCodeCoverage -Threshold 75 } | Should -Throw -ExpectedMessage '*-Threshold needs -Aggregate*'
                { Get-SalesforceCodeCoverage -IncludeMissing } | Should -Throw -ExpectedMessage '*-IncludeMissing needs -Aggregate*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -ModuleName 'psfdx-data'
            }

            It 'keeps classes whose 15-character Ids differ only by letter case apart' {
                $script:AggregateJson = '{"status":0,"result":{"records":[{"attributes":{"type":"ApexCodeCoverageAggregate"},"ApexClassOrTriggerId":"01p00000000000aAAA","ApexClassOrTrigger":{"attributes":{"type":"Name"},"Name":"Lower"},"NumLinesCovered":1,"NumLinesUncovered":1}],"totalSize":1,"done":true}}'
                $script:ClassJson = '{"status":0,"result":{"records":[{"attributes":{"type":"ApexClass"},"Id":"01p00000000000aAAA","Name":"Lower","NamespacePrefix":"low"},{"attributes":{"type":"ApexClass"},"Id":"01p00000000000AAAA","Name":"Upper","NamespacePrefix":"up"}],"totalSize":2,"done":true}}'
                $script:TriggerJson = '{"status":0,"result":{"records":[],"totalSize":0,"done":true}}'
                $rows = @(Get-SalesforceCodeCoverage -Aggregate -IncludeMissing)
                $rows.Count | Should -Be 2
                ($rows | Where-Object Name -eq 'Lower').NamespacePrefix | Should -Be 'low'
                ($rows | Where-Object Name -eq 'Upper').Status | Should -Be 'NoCoverageData'
            }

            It 'keeps the existing positional order: name, then target org' {
                $row = Get-SalesforceCodeCoverage 'ServiceA' 'me' -Aggregate
                $row.Name | Should -Be 'ServiceA'
                Assert-MockCalled Invoke-Salesforce -Times 1 -ModuleName 'psfdx-data' -ParameterFilter { ($Arguments -join '|') -like '*FROM ApexCodeCoverageAggregate|--target-org|me|*' }
            }

            It 'surfaces a query failure instead of returning empty coverage' {
                Mock Invoke-Salesforce -ModuleName 'psfdx-data' { $script:NoAuth }
                { Get-SalesforceCodeCoverage -Aggregate -TargetOrg 'nobody@example.com' } | Should -Throw -ExpectedMessage '*No authorization information found*'
            }
        }
    }
}

Describe 'Flow and logic test commands' {
    InModuleScope 'psfdx-development' {
        BeforeAll {
            $script:Passed = '{"status":0,"result":{"summary":{"outcome":"Passed","testsRan":2,"passing":2,"failing":0,"skipped":0},"tests":[{"FullName":"Flow1.Test1","Outcome":"Pass"},{"FullName":"Flow1.Test2","Outcome":"Pass"}]}}'
            $script:Failed = '{"status":100,"result":{"summary":{"outcome":"Failed","testsRan":2,"passing":1,"failing":1,"skipped":0},"tests":[{"FullName":"Flow1.Test1","Outcome":"Pass"},{"FullName":"Flow1.Test2","Outcome":"Fail"}]}}'
            $script:Queued = '{"status":0,"result":{"testRunId":"707xx0000000001AAA"}}'
            $script:RunId = '707xx0000000001'
        }
        BeforeEach {
            $script:Reply = $script:Passed
            Mock Invoke-Salesforce { $script:Reply }
        }

        Context 'Test-SalesforceFlow arguments' {
            It 'builds the exact command for named flows, level and org' {
                Test-SalesforceFlow -FlowName 'Flow1', 'Flow2' -TestLevel RunSpecifiedTests -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--class-names|Flow1|--class-names|Flow2|--test-level|RunSpecifiedTests|--target-org|me|--result-format|json|--json' }
            }
            It 'builds the exact command for specific tests, synchronously with coverage and concise output' {
                Test-SalesforceFlow -TestName 'Flow1.Test1' -Synchronous -CodeCoverage -Concise | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--tests|Flow1.Test1|--synchronous|--concise|--code-coverage|--result-format|json' }
            }
            It 'runs the local tests with no selection and does not add --target-org' {
                Test-SalesforceFlow | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--result-format|json|--json' }
            }
            It 'passes names with spaces and quotes as single arguments' {
                Test-SalesforceFlow -SuiteName "My Suite's `"x`"" | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Arguments -contains "My Suite's `"x`"" }
            }
            It 'writes text formats through unchanged and does not ask for --json' {
                $script:Reply = '<testsuites/>'
                $out = Test-SalesforceFlow -ResultFormat junit
                $out | Should -Be '<testsuites/>'
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--result-format|junit' }
            }
            It 'checks the output directory exists' {
                $missing = Join-Path $TestDrive 'nope'
                { Test-SalesforceFlow -OutputDirectory $missing } | Should -Throw -ExpectedMessage '*does not exist*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'passes an existing output directory' {
                $dir = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'out') -Force
                Test-SalesforceFlow -OutputDirectory $dir.FullName | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Arguments -contains '--output-dir' -and $Arguments -contains $dir.FullName }
            }
            It 'rejects <Case> without calling the CLI' -ForEach @(
                @{ Case = 'flows with suites';          Splat = @{ FlowName = 'F'; SuiteName = 'S' };                       Message = '*only one of*' }
                @{ Case = 'tests with flows';           Splat = @{ FlowName = 'F'; TestName = 'F.T' };                      Message = '*only one of*' }
                @{ Case = 'a named flow at another level'; Splat = @{ FlowName = 'F'; TestLevel = 'RunLocalTests' };        Message = '*needs -TestLevel RunSpecifiedTests*' }
                @{ Case = 'a synchronous suite';        Splat = @{ SuiteName = 'S'; Synchronous = $true };                  Message = '*only one flow*' }
                @{ Case = 'a synchronous run of two flows'; Splat = @{ FlowName = 'A', 'B'; Synchronous = $true };          Message = '*only one flow*' }
                @{ Case = 'an unknown test level';      Splat = @{ TestLevel = 'RunEverything' };                           Message = '*RunEverything*' }
            ) {
                $params = $Splat
                { Test-SalesforceFlow @params } | Should -Throw -ExpectedMessage $Message
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'results: finished, asynchronous, failed and not run' {
            It 'returns the tests of a passing run' {
                $res = Test-SalesforceFlow -FlowName Flow1 -Synchronous
                $res.Summary.outcome | Should -Be 'Passed'
                $res.Tests.Count | Should -Be 2
                $res.Tests[0].FullName | Should -Be 'Flow1.Test1'
            }
            It 'returns the coverage when the CLI reports it' {
                $script:Reply = '{"status":0,"result":{"summary":{"outcome":"Passed","testsRan":1,"failing":0,"testRunId":"707xx0000000009","testRunCoverage":"82%"},"tests":[],"coverage":{"coverage":[{"name":"Flow1","coveredPercent":82}]}}}'
                $res = Test-SalesforceFlow -FlowName Flow1 -Synchronous -CodeCoverage
                $res.Coverage.coverage[0].name | Should -Be 'Flow1'
                $res.Summary.testRunCoverage | Should -Be '82%'
                $res.TestRunId | Should -Be '707xx0000000009'
                $script:Reply = $script:Passed
                (Test-SalesforceFlow -FlowName Flow1 -Synchronous).Coverage | Should -BeNullOrEmpty
            }
            It 'does not ask for --json on a synchronous run, because the CLI then returns a run ID at once' {
                Test-SalesforceFlow -Synchronous -TestLevel RunLocalTests | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--test-level|RunLocalTests|--synchronous|--result-format|json' }
                Test-SalesforceFlow -TestLevel RunLocalTests | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|run|test|--test-level|RunLocalTests|--result-format|json|--json' }
            }
            It 'returns the test run ID of an asynchronous run' {
                $script:Reply = $script:Queued
                $res = Test-SalesforceFlow
                $res.TestRunId | Should -Be '707xx0000000001AAA'
            }
            It 'writes the tests, then throws PsfdxTestsFailed with the summary, for failing tests' {
                $script:Reply = $script:Failed
                $emitted = @()
                $err = $null
                try { $emitted = @(Test-SalesforceFlow -FlowName Flow1 -Synchronous) } catch { $err = $_ }
                $err | Should -Not -BeNullOrEmpty
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestsFailed'
                $err.Exception.Message | Should -BeLike '*1 failing of 2 run*'
                $err.TargetObject.failing | Should -Be 1
            }
            It 'throws PsfdxTestRunInvocationFailed, not a test failure, when the command could not run' {
                $script:Reply = '{"status":1,"name":"NamedOrgNotFoundError","message":"No authorization information found for nobody."}'
                $err = $null
                try { Test-SalesforceFlow -TargetOrg nobody | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestRunInvocationFailed'
                $err.Exception.Message | Should -BeLike '*No authorization information found*'
            }
            It 'explains how to install a missing plugin' {
                $script:Reply = '{"status":1,"name":"CommandNotFound","message":"flow run test is not a sf command."}'
                { Test-SalesforceFlow } | Should -Throw -ExpectedMessage "*sf plugins install @salesforce/plugin-flow*"
            }
            It 'rejects empty output' {
                $script:Reply = ''
                { Test-SalesforceFlow } | Should -Throw -ExpectedMessage '*returned no output*'
            }
            It 'rejects output that is not JSON' {
                $script:Reply = 'Warning: something odd'
                { Test-SalesforceFlow } | Should -Throw -ExpectedMessage '*not valid JSON*'
            }
        }

        Context 'Get-SalesforceFlowTestResult' {
            It 'builds the exact command' {
                Get-SalesforceFlowTestResult -TestRunId $script:RunId -CodeCoverage -CodeCoverageDetailed -Concise -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'flow|get|test|--test-run-id|707xx0000000001|--concise|--code-coverage|--detailed-coverage|--target-org|me|--result-format|json|--json' }
            }
            It 'returns the tests, and throws PsfdxTestsFailed when they failed' {
                (Get-SalesforceFlowTestResult -TestRunId $script:RunId).Tests.Count | Should -Be 2
                $script:Reply = $script:Failed
                $err = $null
                try { Get-SalesforceFlowTestResult -TestRunId $script:RunId | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestsFailed'
            }
            It 'rejects a malformed run ID and a detailed coverage request without coverage' {
                { Get-SalesforceFlowTestResult -TestRunId '001xx0000000001' } | Should -Throw
                { Get-SalesforceFlowTestResult -TestRunId "707xx0000000001; calc" } | Should -Throw
                { Get-SalesforceFlowTestResult -TestRunId $script:RunId -CodeCoverageDetailed } | Should -Throw -ExpectedMessage '*needs -CodeCoverage*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Test-SalesforceLogic' {
            It 'builds the exact command for both categories, waiting' {
                Test-SalesforceLogic -TestCategory Apex, Flow -TestLevel RunLocalTests -WaitMinutes 10 -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'logic|run|test|--test-category|Apex|--test-category|Flow|--test-level|RunLocalTests|--wait|10|--target-org|me|--result-format|json|--json' }
            }
            It 'builds the exact command for a mixed list of Apex and Flow tests, synchronously' {
                Test-SalesforceLogic -TestName 'OrderFlow.Test1', 'OrderTest.testSave' -Synchronous -CodeCoverage -CodeCoverageDetailed | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'logic|run|test|--tests|OrderFlow.Test1|--tests|OrderTest.testSave|--synchronous|--code-coverage|--detailed-coverage|--result-format|json' }
            }
            It 'sends --wait 0 when asked' {
                Test-SalesforceLogic -WaitMinutes 0 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'logic|run|test|--wait|0|--result-format|json|--json' }
            }
            It 'returns an asynchronous run ID, mixed results, and a failed-test error' {
                $script:Reply = $script:Queued
                (Test-SalesforceLogic).TestRunId | Should -Be '707xx0000000001AAA'
                $script:Reply = $script:Passed
                (Test-SalesforceLogic -Synchronous).Tests.Count | Should -Be 2
                $script:Reply = $script:Failed
                $err = $null
                try { Test-SalesforceLogic -Synchronous | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestsFailed'
            }
            It 'reports a missing plugin with the apex plugin name' {
                $script:Reply = '{"status":1,"message":"logic run test is not a sf command."}'
                { Test-SalesforceLogic } | Should -Throw -ExpectedMessage '*sf plugins install @salesforce/plugin-apex*'
            }
            It 'rejects <Case> without calling the CLI' -ForEach @(
                @{ Case = 'a category without a test level'; Splat = @{ TestCategory = 'Flow' };                    Message = '*-TestCategory needs -TestLevel*' }
                @{ Case = 'a synchronous run of two classes'; Splat = @{ ClassName = 'A', 'B'; Synchronous = $true }; Message = '*only one class or flow*' }
                @{ Case = 'two selectors';                 Splat = @{ ClassName = 'C'; TestCategory = 'Flow'; TestLevel = 'RunSpecifiedTests' };         Message = '*only one of*' }
                @{ Case = 'a class at another level';      Splat = @{ ClassName = 'C'; TestLevel = 'RunAllTestsInOrg' }; Message = '*needs -TestLevel RunSpecifiedTests*' }
                @{ Case = 'detailed coverage alone';       Splat = @{ CodeCoverageDetailed = $true };                   Message = '*needs -CodeCoverage*' }
                @{ Case = 'an unknown category';           Splat = @{ TestCategory = 'Lightning' };                     Message = '*Lightning*' }
                @{ Case = 'a negative wait';               Splat = @{ WaitMinutes = -1 };                               Message = '*-1*' }
            ) {
                $params = $Splat
                { Test-SalesforceLogic @params } | Should -Throw -ExpectedMessage $Message
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Get-SalesforceLogicTestResult' {
            It 'builds the exact command' {
                Get-SalesforceLogicTestResult -TestRunId $script:RunId -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'logic|get|test|--test-run-id|707xx0000000001|--target-org|me|--result-format|json|--json' }
            }
            It 'throws PsfdxTestRunInvocationFailed for an invalid run' {
                $script:Reply = '{"status":1,"message":"The requested resource does not exist"}'
                $err = $null
                try { Get-SalesforceLogicTestResult -TestRunId $script:RunId | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestRunInvocationFailed'
            }
        }

        Context 'module surface' {
            It 'exports the four commands from the manifest, and keeps the helper private' {
                $exports = (Import-PowerShellDataFile -Path (Join-Path (Get-Module -Name psfdx-development).ModuleBase 'psfdx-development.psd1')).FunctionsToExport
                $exports | Should -Contain 'Test-SalesforceFlow'
                $exports | Should -Contain 'Get-SalesforceFlowTestResult'
                $exports | Should -Contain 'Test-SalesforceLogic'
                $exports | Should -Contain 'Get-SalesforceLogicTestResult'
                $exports | Should -Not -Contain 'ConvertFrom-SalesforceTestRunOutput'
            }
            It 'has help examples' {
                foreach ($name in 'Test-SalesforceFlow', 'Get-SalesforceFlowTestResult', 'Test-SalesforceLogic', 'Get-SalesforceLogicTestResult') {
                    @((Get-Help $name -Examples).examples.example).Count | Should -BeGreaterThan 0
                }
            }
            It 'does not change Test-SalesforceApex' {
                Test-SalesforceApex -ClassName C -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -like 'apex|run|test|*' }
            }
        }
    }
}

Describe 'Apex test run lifecycle' {
    InModuleScope 'psfdx-development' {
        BeforeAll {
            $script:RunId = '707xx0000000001'
            $script:Queued = '{"status":0,"result":{"testRunId":"707xx0000000001AAA"}}'
            $script:Passed = '{"status":0,"result":{"summary":{"outcome":"Passed","testsRan":2,"passing":2,"failing":0,"skipped":0,"testRunId":"707xx0000000001AAA","testTotalTime":"120 ms"},"tests":[{"FullName":"MyTest.a","Outcome":"Pass","RunTime":40},{"FullName":"MyTest.b","Outcome":"Pass","RunTime":80}]}}'
            $script:Failed = '{"status":100,"result":{"summary":{"outcome":"Failed","testsRan":2,"passing":1,"failing":1,"skipped":0,"testRunId":"707xx0000000001AAA"},"tests":[{"FullName":"MyTest.a","Outcome":"Pass","RunTime":40},{"FullName":"MyTest.b","Outcome":"Fail","RunTime":80,"Message":"System.AssertException: expected 1","StackTrace":"Class.MyTest.b: line 9"}]}}'
            $script:Running = '{"status":0,"result":{"summary":{"outcome":"Processing","testsRan":1,"passing":1,"failing":0,"skipped":0,"testRunId":"707xx0000000001AAA"},"tests":[{"FullName":"MyTest.a","Outcome":"Pass","RunTime":40}]}}'
        }
        BeforeEach {
            $script:Replies = @($script:Passed)
            $script:Calls = 0
            Mock Invoke-Salesforce {
                $i = [math]::Min($script:Calls, $script:Replies.Count - 1)
                $script:Calls++
                $script:Replies[$i]
            }
            Mock Start-Sleep { }
            # The run's queue items. Empty means every test has finished; a Processing item means the run is still going.
            $script:Queue = @()
            Mock Select-SalesforceRecords { $script:QueryParams = @{ Query = $Query; TargetOrg = $TargetOrg }; $script:QueueCalls++; @($script:Queue | Select-Object -First 100) }
            $script:QueueCalls = 0
        }

        Context 'Start-SalesforceApexTest' {
            It 'builds the exact command for classes and returns the run ID without waiting' {
                $script:Replies = @($script:Queued)
                $res = Start-SalesforceApexTest -ClassName MyTest, OtherTest -TestLevel RunSpecifiedTests -TargetOrg me
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--class-names|MyTest|--class-names|OtherTest|--test-level|RunSpecifiedTests|--target-org|me|--result-format|json|--json' }
                $res.TestRunId | Should -Be '707xx0000000001AAA'
                $res.Completed | Should -BeFalse
            }
            It 'builds the command for specific tests, a suite, and the local tests' {
                $script:Replies = @($script:Queued)
                Start-SalesforceApexTest -TestName 'MyTest.a' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--tests|MyTest.a|--result-format|json|--json' }
                Start-SalesforceApexTest -SuiteName Smoke | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--suite-names|Smoke|--result-format|json|--json' }
                Start-SalesforceApexTest | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--result-format|json|--json' }
            }
            It 'asks for code coverage when the run starts, because it cannot be added later' {
                $script:Replies = @($script:Queued)
                Start-SalesforceApexTest -ClassName MyTest -TestLevel RunSpecifiedTests -CodeCoverage | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--class-names|MyTest|--test-level|RunSpecifiedTests|--code-coverage|--result-format|json|--json' }
            }
            It 'rejects <Case> without calling the CLI' -ForEach @(
                @{ Case = 'two kinds of selection';  Run = { Start-SalesforceApexTest -ClassName A -SuiteName B };                       Message = '*only one of*' }
                @{ Case = 'a class at another level'; Run = { Start-SalesforceApexTest -ClassName A -TestLevel RunLocalTests };          Message = '*needs -TestLevel RunSpecifiedTests*' }
                @{ Case = 'an unknown level';         Run = { Start-SalesforceApexTest -TestLevel RunEverything };                       Message = '*RunEverything*' }
            ) {
                { & $Run } | Should -Throw -ExpectedMessage $Message
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'fails when the CLI returns no run ID, or an error' {
                $script:Replies = @('{"status":0,"result":{}}')
                { Start-SalesforceApexTest } | Should -Throw
                $script:Calls = 0
                $script:Replies = @('{"status":1,"name":"NamedOrgNotFoundError","message":"No authorization information found for nobody."}')
                $err = $null
                try { Start-SalesforceApexTest -TargetOrg nobody } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestRunInvocationFailed'
            }
        }

        Context 'Get-SalesforceApexTestResult' {
            It 'builds the exact command and returns per-test outcome and run time' {
                $res = Get-SalesforceApexTestResult -TestRunId $script:RunId -CodeCoverage -CodeCoverageDetailed -Concise -TargetOrg me
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|test|--test-run-id|707xx0000000001|--concise|--code-coverage|--detailed-coverage|--target-org|me|--result-format|json|--json' }
                $res.Completed | Should -BeTrue
                $res.Summary.outcome | Should -Be 'Passed'
                $res.Tests.Count | Should -Be 2
                $res.Tests[1].RunTime | Should -Be 80
                $res.Tests[0].Outcome | Should -Be 'Pass'
            }
            It 'returns coverage when the CLI reports it' {
                $script:Replies = @('{"status":0,"result":{"summary":{"outcome":"Passed","testsRan":1,"failing":0,"testRunId":"707xx0000000001AAA","testRunCoverage":"85%"},"tests":[],"coverage":{"coverage":[{"name":"MyClass","coveredPercent":85}]}}}')
                $res = Get-SalesforceApexTestResult -TestRunId $script:RunId -CodeCoverage
                $res.Coverage.coverage[0].name | Should -Be 'MyClass'
                $res.Summary.testRunCoverage | Should -Be '85%'
            }
            It 'writes the results and then throws PsfdxTestsFailed for failing tests, with message and stack trace available' {
                $script:Replies = @($script:Failed)
                $err = $null
                try { Get-SalesforceApexTestResult -TestRunId $script:RunId | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestsFailed'
                $err.TargetObject.failing | Should -Be 1
                $err.Exception.Message | Should -BeLike '*1 failing of 2*'
            }
            It 'returns Completed = false at once, without calling the blocking CLI command, for a run still processing' {
                $script:Queue = @([pscustomobject]@{ Status = 'Completed' }, [pscustomobject]@{ Status = 'Processing' }, [pscustomobject]@{ Status = 'Queued' })
                $res = Get-SalesforceApexTestResult -TestRunId $script:RunId -TargetOrg me
                $res.Completed | Should -BeFalse
                $res.PendingTests | Should -Be 2
                $res.TotalTests | Should -Be 3
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Assert-MockCalled Select-SalesforceRecords -Times 1 -Exactly
                $script:QueryParams['Query'] | Should -Be "SELECT Status FROM ApexTestQueueItem WHERE ParentJobId = '707xx0000000001'"
                $script:QueryParams['TargetOrg'] | Should -Be 'me'
            }
            It 'fetches the results once every queue item has finished' {
                $script:Queue = @([pscustomobject]@{ Status = 'Completed' }, [pscustomobject]@{ Status = 'Failed' })
                (Get-SalesforceApexTestResult -TestRunId $script:RunId).Completed | Should -BeTrue
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
            It 'throws PsfdxTestRunInvocationFailed for an unknown run and for malformed output' {
                $script:Replies = @('{"status":1,"message":"The requested resource does not exist"}')
                $err = $null
                try { Get-SalesforceApexTestResult -TestRunId $script:RunId | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestRunInvocationFailed'
                $script:Calls = 0
                $script:Replies = @('not json')
                { Get-SalesforceApexTestResult -TestRunId $script:RunId } | Should -Throw -ExpectedMessage '*not valid JSON*'
                $script:Calls = 0
                $script:Replies = @('{"status":0,"result":{"unexpected":true}}')
                { Get-SalesforceApexTestResult -TestRunId $script:RunId } | Should -Throw
            }
            It 'rejects a malformed run ID, missing output directory and detailed coverage alone without calling the CLI' {
                { Get-SalesforceApexTestResult -TestRunId '001xx0000000001' } | Should -Throw
                { Get-SalesforceApexTestResult -TestRunId '707xx0000000001; calc' } | Should -Throw
                { Get-SalesforceApexTestResult -TestRunId $script:RunId -OutputDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Get-SalesforceApexTestResult -TestRunId $script:RunId -CodeCoverageDetailed } | Should -Throw -ExpectedMessage '*needs -CodeCoverage*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Wait-SalesforceApexTest' {
            It 'polls until the run finishes and returns the results' {
                $script:QueueSequence = @(@([pscustomobject]@{ Status = 'Processing' }), @([pscustomobject]@{ Status = 'Processing' }), @())
                Mock Select-SalesforceRecords { $i = [math]::Min($script:QueueCalls, $script:QueueSequence.Count - 1); $script:QueueCalls++; $script:QueueSequence[$i] }
                $script:Replies = @($script:Passed)
                $res = Wait-SalesforceApexTest -TestRunId $script:RunId -TimeoutMinutes 5 -PollSeconds 10 -TargetOrg me
                $res.Completed | Should -BeTrue
                $res.Tests.Count | Should -Be 2
                Assert-MockCalled Select-SalesforceRecords -Times 3 -Exactly
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
                Assert-MockCalled Start-Sleep -Times 2 -Exactly -ParameterFilter { $Seconds -eq 10 }
            }
            It 'passes coverage options and the org to the result fetch' {
                $script:Replies = @($script:Passed)
                Wait-SalesforceApexTest -TestRunId $script:RunId -CodeCoverage -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|test|--test-run-id|707xx0000000001|--code-coverage|--target-org|me|--result-format|json|--json' }
            }
            It 'throws PsfdxTestRunTimeout, with the run ID, when the run does not finish in time' {
                $script:Queue = @([pscustomobject]@{ Status = 'Processing' })
                $err = $null
                try { Wait-SalesforceApexTest -TestRunId $script:RunId -TimeoutMinutes 1 -PollSeconds 30 | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestRunTimeout'
                $err.TargetObject | Should -Be $script:RunId
                Assert-MockCalled Select-SalesforceRecords -Times 2 -Exactly
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Assert-MockCalled Start-Sleep -Times 1 -Exactly
            }
            It 'throws PsfdxTestsFailed straight away when the finished run has failures' {
                $script:Replies = @($script:Failed)
                $err = $null
                try { Wait-SalesforceApexTest -TestRunId $script:RunId | Out-Null } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxTestsFailed'
            }
            It 'rejects out-of-range waits and a malformed run ID without calling the CLI' {
                { Wait-SalesforceApexTest -TestRunId $script:RunId -TimeoutMinutes 0 } | Should -Throw
                { Wait-SalesforceApexTest -TestRunId $script:RunId -PollSeconds 0 } | Should -Throw
                { Wait-SalesforceApexTest -TestRunId 'abc' } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'compatibility and surface' {
            It 'leaves Test-SalesforceApex as it was' {
                Mock Invoke-Salesforce { '{"status":0,"result":{"summary":{"outcome":"Passed","testsRan":1,"failing":0},"tests":[{"FullName":"A.b","Outcome":"Pass"}]}}' }
                $res = @(Test-SalesforceApex -ClassName MyTest -TargetOrg me)
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--tests|MyTest|--wait|10|--target-org|me|--result-format|json' }
                $res[0].FullName | Should -Be 'A.b'
                Mock Invoke-Salesforce { '{"status":100,"result":{"summary":{"outcome":"Failed","failing":2,"testsRan":3},"tests":[]}}' }
                { Test-SalesforceApex -ClassName MyTest } | Should -Throw -ExpectedMessage '2 Tests Failed'
            }
            It 'exports the three commands and has help examples, including the start-now-read-later one' {
                $exports = (Import-PowerShellDataFile -Path (Join-Path (Get-Module -Name psfdx-development).ModuleBase 'psfdx-development.psd1')).FunctionsToExport
                foreach ($name in 'Start-SalesforceApexTest', 'Get-SalesforceApexTestResult', 'Wait-SalesforceApexTest') {
                    $exports | Should -Contain $name
                    @((Get-Help $name -Examples).examples.example).Count | Should -BeGreaterThan 0
                }
                ((Get-Help Start-SalesforceApexTest -Examples | Out-String)) | Should -BeLike '*Later, in another shell*'
            }
            It 'tells Flow users where the Flow commands are' {
                (Get-Help Get-SalesforceApexTestResult).description.Text -join ' ' | Should -Not -BeNullOrEmpty
                (Get-Content -LiteralPath (Join-Path (Get-Module -Name psfdx-development).ModuleBase 'psfdx-development.psm1') -Raw) | Should -BeLike '*Test-SalesforceFlow and Test-SalesforceLogic (#191)*'
            }
        }
    }
}

Describe 'Code Analyzer' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            $script:Report = '{"runDir":"/work/","violationCounts":{"total":2,"sev1":0,"sev2":1,"sev3":1,"sev4":0,"sev5":0},"versions":{"code-analyzer":"5.0.0"},"violations":[{"rule":"ApexCRUDViolation","engine":"pmd","severity":2,"tags":["Security"],"primaryLocationIndex":1,"locations":[{"file":"a.cls","startLine":1},{"file":"force-app/My Class.cls","startLine":10,"startColumn":5,"endLine":10,"endColumn":9}],"message":"Validate CRUD","resources":["https://example.com/r"]},{"rule":"no-unused-vars","engine":"eslint","severity":3,"tags":[],"primaryLocationIndex":0,"locations":[{"file":"b.js","startLine":3}],"message":"Unused"}]}'
            $script:Stdout = 'Results written'
            $script:Exit = 0
            $script:WriteReport = $true
            Mock Invoke-Salesforce {
                $global:LASTEXITCODE = $script:Exit
                if ($script:WriteReport) {
                    $i = [array]::IndexOf($Arguments, '--output-file')
                    if ($i -ge 0) { Set-Content -LiteralPath $Arguments[$i + 1] -Value $script:Report -Encoding UTF8 }
                }
                $script:Stdout
            }
        }

        Context 'Invoke-SalesforceCodeAnalyzer' {
            It 'builds the exact command with a temporary JSON report and returns structured findings' {
                $ws = Join-Path $TestDrive 'my project'; New-Item -ItemType Directory -Path $ws | Out-Null
                $r = Invoke-SalesforceCodeAnalyzer -Workspace $ws -Target 'force-app/**/*.cls' -RuleSelector 'Recommended', 'Security' -SeverityThreshold 3
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter {
                    $a = $Arguments
                    $a.Count -eq 14 -and ($a[0..9] -join '|') -eq "code-analyzer|run|--workspace|$ws|--target|force-app/**/*.cls|--rule-selector|Recommended|--rule-selector|Security" -and
                    ($a[10..11] -join '|') -eq '--severity-threshold|3' -and $a[12] -eq '--output-file' -and $a[13] -like '*psfdx-code-analyzer-*.json'
                }
                $r.Passed | Should -BeTrue
                $r.ThresholdExceeded | Should -BeFalse
                $r.ViolationCount | Should -Be 2
                $r.High | Should -Be 1
                $r.Moderate | Should -Be 1
                $r.RunDirectory | Should -Be '/work/'
                $r.Violations.Count | Should -Be 2
                $r.Violations[0].Rule | Should -Be 'ApexCRUDViolation'
                $r.Violations[0].File | Should -Be 'force-app/My Class.cls'
                $r.Violations[0].StartLine | Should -Be 10
                $r.Violations[0].EndColumn | Should -Be 9
                $r.Violations[0].Tags | Should -Contain 'Security'
                $r.Violations[1].File | Should -Be 'b.js'
            }
            It 'builds the minimal command' {
                Invoke-SalesforceCodeAnalyzer | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Arguments.Count -eq 4 -and ($Arguments[0..2] -join '|') -eq 'code-analyzer|run|--output-file' }
            }
            It 'removes the temporary report afterwards' {
                $script:Seen = $null
                Mock Invoke-Salesforce { $i = [array]::IndexOf($Arguments, '--output-file'); $script:Seen = $Arguments[$i + 1]; Set-Content -LiteralPath $script:Seen -Value $script:Report; $script:Stdout }
                Invoke-SalesforceCodeAnalyzer | Out-Null
                $script:Seen | Should -Not -BeNullOrEmpty
                Test-Path -LiteralPath $script:Seen | Should -BeFalse
            }
            It 'returns a threshold failure as a result, not an error' {
                $script:Exit = 1; $script:Stdout = 'Violations at or above the threshold.'
                $r = Invoke-SalesforceCodeAnalyzer -SeverityThreshold 2
                $r.Passed | Should -BeFalse
                $r.ThresholdExceeded | Should -BeTrue
                $r.Violations.Count | Should -Be 2
            }
            It 'throws a distinct error carrying the result when -ThrowOnThreshold is set' {
                $script:Exit = 1; $script:Stdout = 'Violations at or above the threshold.'
                $err = $null
                try { Invoke-SalesforceCodeAnalyzer -SeverityThreshold 2 -ThrowOnThreshold } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxCodeAnalyzerThresholdExceeded'
                $err.TargetObject.ViolationCount | Should -Be 2
            }
            It 'treats a failure with no report as a startup failure, not a threshold failure' {
                $script:WriteReport = $false
                $script:Exit = 1; $script:Stdout = 'The pmd engine could not start: Java was not found.'
                $err = $null
                try { Invoke-SalesforceCodeAnalyzer -SeverityThreshold 2 } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxCodeAnalyzerFailed'
                $err.Exception.Message | Should -BeLike '*Java was not found*'
            }
            It 'gives install guidance when the plugin is missing, even with non-JSON output' {
                $script:WriteReport = $false
                $script:Exit = 2; $script:Stdout = ' >   Error: code-analyzer is not a sf command.'
                { Invoke-SalesforceCodeAnalyzer } | Should -Throw -ExpectedMessage '*Install-SalesforcePlugin -Name code-analyzer*'
            }
            It 'rejects bad inputs without calling the CLI' {
                { Invoke-SalesforceCodeAnalyzer -Workspace (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Invoke-SalesforceCodeAnalyzer -ConfigurationFile (Join-Path $TestDrive 'nope.yml') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Invoke-SalesforceCodeAnalyzer -SeverityThreshold 9 } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'still accepts the old -ConfigFile name on every code analyzer command' {
                { Invoke-SalesforceCodeAnalyzer -ConfigFile (Join-Path $TestDrive 'nope.yml') } | Should -Throw -ExpectedMessage '*does not exist*'
                foreach ($name in 'Invoke-SalesforceCodeAnalyzer', 'Get-SalesforceCodeAnalyzerRule', 'Get-SalesforceCodeAnalyzerConfiguration') {
                    (Get-Command $name).Parameters['ConfigurationFile'].Aliases | Should -Contain 'ConfigFile'
                }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Get-SalesforceCodeAnalyzerRule' {
            BeforeEach {
                $script:Report = '{"runDir":"/w/","rules":[{"name":"ApexCRUDViolation","engine":"pmd","severity":2,"tags":["Security"],"description":"d","resources":[]},{"name":"no-undef","engine":"eslint","severity":3,"tags":[],"description":"e","resources":[]}]}'
            }
            It 'builds the exact command and returns one object per rule' {
                $rules = Get-SalesforceCodeAnalyzerRule -RuleSelector 'pmd:Security' -Workspace $TestDrive
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments[0..4] -join '|') -eq "code-analyzer|rules|--rule-selector|pmd:Security|--workspace" -and $Arguments[5] -eq $TestDrive.ToString() -and $Arguments[6] -eq '--output-file' -and $Arguments.Count -eq 8 }
                $rules.Count | Should -Be 2
                $rules[0].name | Should -Be 'ApexCRUDViolation'
                $rules[1].engine | Should -Be 'eslint'
            }
            It 'returns nothing for an empty rule list and also reads a bare array report' {
                $script:Report = '{"runDir":"/w/","rules":[]}'
                @(Get-SalesforceCodeAnalyzerRule).Count | Should -Be 0
                $script:Report = '[{"name":"r1","engine":"pmd"}]'
                @(Get-SalesforceCodeAnalyzerRule).Count | Should -Be 1
            }
            It 'throws the CLI output for an engine failure and guides when the plugin is missing' {
                $script:WriteReport = $false
                $script:Exit = 1; $script:Stdout = 'Config file is invalid.'
                { Get-SalesforceCodeAnalyzerRule } | Should -Throw -ExpectedMessage '*Config file is invalid*'
                $script:Exit = 2; $script:Stdout = 'Error: code-analyzer is not a sf command.'
                { Get-SalesforceCodeAnalyzerRule } | Should -Throw -ExpectedMessage '*sf plugins install code-analyzer*'
            }
            It 'throws when the CLI exits cleanly but writes no report' {
                $script:WriteReport = $false
                $script:Stdout = ''
                { Get-SalesforceCodeAnalyzerRule } | Should -Throw -ExpectedMessage '*no output*'
            }
        }

        Context 'module surface' {
            It 'exports both cmdlets with examples and keeps helpers private' {
                $exports = (Import-PowerShellDataFile -Path (Join-Path (Get-Module -Name psfdx-development).ModuleBase 'psfdx-development.psd1')).FunctionsToExport
                $exports | Should -Contain 'Invoke-SalesforceCodeAnalyzer'
                $exports | Should -Contain 'Get-SalesforceCodeAnalyzerRule'
                $exports | Should -Not -Contain 'Read-SalesforceCodeAnalyzerReport'
                foreach ($n in 'Invoke-SalesforceCodeAnalyzer', 'Get-SalesforceCodeAnalyzerRule') { @((Get-Help $n -Examples).examples.example).Count | Should -BeGreaterThan 0 }
            }
        }
    }
}

Describe 'psfdx-development local changes honour -WhatIf' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"successes":[{"name":"target-org"}]}}' }
            Mock Get-Command { [pscustomobject]@{ Name = 'yarn' } } -ParameterFilter { $Name -eq 'yarn' }
        }
        It '<Name> runs nothing with -WhatIf and runs once without it' -TestCases @(
            @{ Name = 'Set-SalesforceTargetOrg'; Params = @{ Value = 'dev1' }; Expected = 'config|set|target-org=dev1|--json' }
            @{ Name = 'Set-SalesforceTargetDevHub'; Params = @{ Value = 'hub'; Global = $true }; Expected = 'config|set|target-dev-hub=hub|--global|--json' }
            @{ Name = 'Remove-SalesforceTargetOrg'; Params = @{}; Expected = 'config|unset|target-org|--json' }
            @{ Name = 'Remove-SalesforceTargetDevHub'; Params = @{ Global = $true }; Expected = 'config|unset|target-dev-hub|--global|--json' }
            @{ Name = 'Install-SalesforceJest'; Params = @{}; Expected = 'add|-D|@salesforce/sfdx-lwc-jest' }
            @{ Name = 'Install-SalesforceLwcDevServer'; Params = @{}; Expected = 'plugins|install|@salesforce/plugin-lightning-dev' }
        ) {
            param($Name, $Params, $Expected)
            & $Name @Params -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            & $Name @Params | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $Expected }
            # -Confirm must not be forwarded to Invoke-Salesforce, which has no ShouldProcess.
            & $Name @Params -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 2 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $Expected }
        }
    }
}

Describe 'psfdx-development sf org parity (issue 248)' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"ok":true}}' }
        }

        Context 'source tracking' {
            It 'Enable-SalesforceSourceTracking builds the command and honours -WhatIf' {
                Enable-SalesforceSourceTracking -TargetOrg dev1 -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|enable|tracking|--target-org|dev1|--json' }
                Enable-SalesforceSourceTracking -TargetOrg dev1 -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
            It 'Disable-SalesforceSourceTracking asks first, and -NoPrompt does not turn -WhatIf off' {
                Disable-SalesforceSourceTracking -TargetOrg dev1 -WhatIf | Out-Null
                Disable-SalesforceSourceTracking -TargetOrg dev1 -NoPrompt -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Disable-SalesforceSourceTracking -TargetOrg dev1 -NoPrompt | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|disable|tracking|--target-org|dev1|--json' }
            }
            It 'uses the default org when no -TargetOrg is given' {
                Enable-SalesforceSourceTracking -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|enable|tracking|--json' }
            }
            It 'reports a CLI failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Source tracking cannot be enabled for this org."}' }
                { Enable-SalesforceSourceTracking -TargetOrg prod -Confirm:$false } | Should -Throw -ExpectedMessage '*cannot be enabled*'
            }
        }

        Context 'org shapes' {
            It 'New-SalesforceOrgShape builds the command and honours -WhatIf' {
                New-SalesforceOrgShape -TargetOrg prod -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|create|shape|--target-org|prod|--json' }
                New-SalesforceOrgShape -TargetOrg prod -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
            It 'Get-SalesforceOrgShapes lists shapes' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"orgId":"00D000000000001","shapeId":"3SR000000000001","status":"Active"},{"orgId":"00D000000000002","shapeId":"3SR000000000002","status":"Active"}]}' }
                $shapes = @(Get-SalesforceOrgShapes)
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|shape|--json' }
                $shapes.Count | Should -Be 2
                $shapes[0].shapeId | Should -Be '3SR000000000001'
            }
            It 'Remove-SalesforceOrgShape confirms first and always passes --no-prompt to the CLI' {
                Remove-SalesforceOrgShape -TargetOrg prod -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Remove-SalesforceOrgShape -TargetOrg prod -NoPrompt | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|delete|shape|--no-prompt|--target-org|prod|--json' }
            }
        }

        Context 'org snapshots' {
            It 'New-SalesforceOrgSnapshot passes the name, source org, description and Dev Hub' {
                New-SalesforceOrgSnapshot -SourceOrg my-scratch -SnapshotName 'Release 1' -Description "Before 'the' upgrade" -TargetDevHub hub -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "org|create|snapshot|--source-org|my-scratch|--name|Release 1|--description|Before 'the' upgrade|--target-dev-hub|hub|--json" }
            }
            It 'New-SalesforceOrgSnapshot needs a source org and a name, and honours -WhatIf' {
                { New-SalesforceOrgSnapshot -SourceOrg x -SnapshotName $null } | Should -Throw
                New-SalesforceOrgSnapshot -SourceOrg x -SnapshotName y -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'Get-SalesforceOrgSnapshot and Get-SalesforceOrgSnapshots build their commands' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"SnapshotName":"Release1","Status":"Active"}]}' }
                @(Get-SalesforceOrgSnapshots -TargetDevHub hub)[0].SnapshotName | Should -Be 'Release1'
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|snapshot|--target-dev-hub|hub|--json' }
                Get-SalesforceOrgSnapshot -Snapshot Release1 -TargetDevHub hub | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|get|snapshot|--snapshot|Release1|--target-dev-hub|hub|--json' }
            }
            It 'Remove-SalesforceOrgSnapshot confirms first and always passes --no-prompt to the CLI' {
                Remove-SalesforceOrgSnapshot -Snapshot Release1 -TargetDevHub hub -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Remove-SalesforceOrgSnapshot -Snapshot Release1 -TargetDevHub hub -NoPrompt | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|delete|snapshot|--snapshot|Release1|--no-prompt|--target-dev-hub|hub|--json' }
            }
            It 'reports a CLI failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Snapshot Release9 was not found."}' }
                { Get-SalesforceOrgSnapshot -Snapshot Release9 } | Should -Throw -ExpectedMessage '*was not found*'
            }
        }

        It 'exports the new cmdlets' {
            $exports = (Get-Module psfdx-development).ExportedFunctions.Keys
            foreach ($n in 'Enable-SalesforceSourceTracking', 'Disable-SalesforceSourceTracking', 'New-SalesforceOrgShape', 'Get-SalesforceOrgShapes', 'Remove-SalesforceOrgShape', 'New-SalesforceOrgSnapshot', 'Get-SalesforceOrgSnapshot', 'Get-SalesforceOrgSnapshots', 'Remove-SalesforceOrgSnapshot') { $exports | Should -Contain $n }
        }
    }
}

Describe 'psfdx-development Apex and Code Analyzer parity (issue 253)' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            $script:Exit = 0
            $script:Stdout = 'progress text'
            $script:Body = $null
            $script:Seen = $null
            $script:SeenFiles = @()
            # A fake sf that writes the body to every --output-file it is given, like the real CLI does.
            Mock Invoke-Salesforce {
                $script:Seen = @($Arguments)
                for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
                    if ($Arguments[$i] -eq '--output-file' -and $null -ne $script:Body) { [System.IO.File]::WriteAllText($Arguments[$i + 1], $script:Body); $script:SeenFiles += $Arguments[$i + 1] }
                }
                $global:LASTEXITCODE = $script:Exit
                $script:Stdout
            }
        }

        Context 'Get-SalesforceCodeAnalyzerConfiguration' {
            BeforeEach {
                $script:Body = "# CODE ANALYZER CONFIGURATION`nlog_level: 4`nrules:`n  pmd:`n    ApexCRUDViolation:`n      severity: 2`n"
            }
            It 'passes every option and returns the YAML as one string' {
                $ws = Join-Path $TestDrive 'ws'; New-Item -ItemType Directory -Path $ws | Out-Null
                $cfg = Join-Path $TestDrive 'code-analyzer.yml'; Set-Content -LiteralPath $cfg -Value 'log_level: 4'
                $yaml = Get-SalesforceCodeAnalyzerConfiguration -Workspace $ws -Target 'force-app/**/*.cls' -RuleSelector 'Recommended', 'Security' -ConfigurationFile $cfg -IncludeUnmodifiedRules -NoSuppressions
                $a = $script:Seen
                ($a[0..10] -join '|') | Should -Be "code-analyzer|config|--workspace|$ws|--target|force-app/**/*.cls|--rule-selector|Recommended|--rule-selector|Security|--config-file"
                $a[11] | Should -Be $cfg
                $a[12] | Should -Be '--output-file'
                $a[13] | Should -BeLike '*psfdx-code-analyzer-*.yml'
                ($a[14..15] -join '|') | Should -Be '--include-unmodified-rules|--no-suppressions'
                $yaml | Should -BeOfType [string]
                $yaml | Should -BeLike '*log_level: 4*'
            }
            It 'removes its temporary file, and keeps the file the caller asked for' {
                Get-SalesforceCodeAnalyzerConfiguration | Out-Null
                Test-Path -LiteralPath $script:SeenFiles[0] | Should -BeFalse
                $out = Join-Path $TestDrive 'saved.yml'
                $yaml = Get-SalesforceCodeAnalyzerConfiguration -OutputFile $out
                Test-Path -LiteralPath $out | Should -BeTrue
                (Get-Content -LiteralPath $out -Raw) | Should -Be $yaml
            }
            It 'reads a relative -OutputFile from the PowerShell location, not the process folder' {
                Push-Location -LiteralPath $TestDrive
                try {
                    $yaml = Get-SalesforceCodeAnalyzerConfiguration -OutputFile '.\relative.yml'
                    $script:Seen[$script:Seen.IndexOf('--output-file') + 1] | Should -Be (Join-Path $TestDrive 'relative.yml')
                    $yaml | Should -BeLike '*log_level: 4*'
                    Test-Path -LiteralPath (Join-Path $TestDrive 'relative.yml') | Should -BeTrue
                } finally { Pop-Location }
            }
            It 'checks workspace, config file and output folder before running sf' {
                Mock Invoke-Salesforce { throw 'must not run' }
                { Get-SalesforceCodeAnalyzerConfiguration -Workspace (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Get-SalesforceCodeAnalyzerConfiguration -ConfigurationFile (Join-Path $TestDrive 'nope.yml') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Get-SalesforceCodeAnalyzerConfiguration -OutputFile (Join-Path $TestDrive 'nofolder/out.yml') } | Should -Throw -ExpectedMessage '*does not exist*'
            }
            It 'throws PsfdxCodeAnalyzerFailed with the CLI text, and guides when the plugin is missing' {
                $script:Body = $null; $script:Exit = 1; $script:Stdout = 'Config file is invalid.'
                $err = $null
                try { Get-SalesforceCodeAnalyzerConfiguration } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxCodeAnalyzerFailed'
                $err.Exception.Message | Should -BeLike '*Config file is invalid*'
                $script:Exit = 2; $script:Stdout = 'Error: code-analyzer is not a sf command.'
                { Get-SalesforceCodeAnalyzerConfiguration } | Should -Throw -ExpectedMessage '*Install-SalesforcePlugin -Name code-analyzer*'
            }
            It 'treats a successful run that wrote nothing as a failure' {
                $script:Body = $null; $script:Exit = 0
                { Get-SalesforceCodeAnalyzerConfiguration } | Should -Throw
            }
        }

        Context 'Get-SalesforceCodeAnalyzerSyntaxTree' {
            BeforeEach {
                $script:src = Join-Path $TestDrive 'My Class.cls'
                Set-Content -LiteralPath $script:src -Value 'public class A {}'
                $script:Body = '[{"name":"ApexFile","parent":null},{"name":"UserClass","parent":0}]'
            }
            It 'uses json by default and returns one object per node' {
                $nodes = @(Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src)
                $a = $script:Seen
                ($a[0..3] -join '|') | Should -Be "code-analyzer|ast-dump|--file|$($script:src)"
                ($a[4..5] -join '|') | Should -Be '--format|json'
                $a[6] | Should -Be '--output-file'
                $a[7] | Should -BeLike '*psfdx-code-analyzer-*.json'
                $nodes.Count | Should -Be 2
                $nodes[1].name | Should -Be 'UserClass'
            }
            It 'passes the language, and returns an XML document for the xml format' {
                $script:Body = '<ApexFile><UserClass Name="A"/></ApexFile>'
                $doc = Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -Language apex -Format xml
                ($script:Seen[4..7] -join '|') | Should -Be '--language|apex|--format|xml'
                $doc | Should -BeOfType [xml]
                $doc.ApexFile.UserClass.Name | Should -Be 'A'
            }
            It 'returns the text when the file is not valid for its format' {
                $script:Body = 'not json at all'
                (Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src) | Should -Be 'not json at all'
            }
            It 'accepts every documented language and rejects others' {
                foreach ($l in 'apex', 'visualforce', 'html', 'xml', 'javascript') { { Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -Language $l } | Should -Not -Throw }
                { Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -Language python } | Should -Throw
                { Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -Format yaml } | Should -Throw
            }
            It 'checks the file and the output folder, and removes its temporary file' {
                { Get-SalesforceCodeAnalyzerSyntaxTree -File (Join-Path $TestDrive 'missing.cls') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Get-SalesforceCodeAnalyzerSyntaxTree -File $TestDrive } | Should -Throw -ExpectedMessage '*does not exist*'
                { Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -OutputFile (Join-Path $TestDrive 'nofolder/o.json') } | Should -Throw -ExpectedMessage '*does not exist*'
                Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src | Out-Null
                Test-Path -LiteralPath $script:SeenFiles[0] | Should -BeFalse
            }
            It 'keeps the output file the caller asked for' {
                $out = Join-Path $TestDrive 'ast.json'
                Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src -OutputFile $out | Out-Null
                Test-Path -LiteralPath $out | Should -BeTrue
            }
            It 'throws PsfdxCodeAnalyzerFailed when Java is missing' {
                $script:Body = $null; $script:Exit = 1; $script:Stdout = 'Error: spawn java ENOENT'
                $err = $null
                try { Get-SalesforceCodeAnalyzerSyntaxTree -File $script:src } catch { $err = $_ }
                $err.FullyQualifiedErrorId | Should -Be 'PsfdxCodeAnalyzerFailed'
                $err.Exception.Message | Should -BeLike '*spawn java*'
            }
        }

        Context 'Invoke-SalesforceCodeAnalyzer new options' {
            BeforeEach {
                $script:Body = '{"runDir":"/w/","violationCounts":{"total":1,"sev2":1},"violations":[{"rule":"R1","engine":"pmd","severity":2,"primaryLocationIndex":0,"locations":[{"file":"a.cls","startLine":1}],"message":"m","fixes":[{"location":{"file":"a.cls"},"fixedCode":"x"}],"suggestions":[{"message":"try y"}]}]}'
            }
            It 'passes fixes, suggestions, suppressions, org, view and extra output files' {
                $out = Join-Path $TestDrive 'results.csv'
                $r = Invoke-SalesforceCodeAnalyzer -IncludeFixes -IncludeSuggestions -NoSuppressions -TargetOrg dev1 -View table -OutputFile $out, (Join-Path $TestDrive 'r.html')
                $a = $script:Seen
                ($a -join '|') | Should -BeLike "code-analyzer|run|--include-fixes|--include-suggestions|--no-suppressions|--target-org|dev1|--view|table|--output-file|$out|--output-file|$(Join-Path $TestDrive 'r.html')|--output-file|*psfdx-code-analyzer-*.json"
                $r.Violations[0].Fixes[0].fixedCode | Should -Be 'x'
                $r.Violations[0].Suggestions[0].message | Should -Be 'try y'
            }
            It 'leaves the new options out by default, and reports no fixes when the CLI has none' {
                $script:Body = '{"violationCounts":{"total":1},"violations":[{"rule":"R1","severity":3,"locations":[{"file":"a.cls"}],"message":"m"}]}'
                $r = Invoke-SalesforceCodeAnalyzer
                ($script:Seen -join '|') | Should -BeLike 'code-analyzer|run|--output-file|*.json'
                $r.Violations[0].Fixes | Should -BeNullOrEmpty
            }
            It 'checks the output folder and the view before running sf' {
                Mock Invoke-Salesforce { throw 'must not run' }
                { Invoke-SalesforceCodeAnalyzer -OutputFile (Join-Path $TestDrive 'nofolder/o.csv') } | Should -Throw -ExpectedMessage '*does not exist*'
                { Invoke-SalesforceCodeAnalyzer -View grid } | Should -Throw
            }
        }

        Context 'Get-SalesforceCodeAnalyzerRule -View' {
            It 'passes --view' {
                $script:Body = '{"rules":[{"name":"r1","engine":"pmd"}]}'
                Get-SalesforceCodeAnalyzerRule -View detail | Out-Null
                ($script:Seen -join '|') | Should -BeLike 'code-analyzer|rules|--view|detail|--output-file|*.json'
                { Get-SalesforceCodeAnalyzerRule -View grid } | Should -Throw
            }
        }

        Context 'Invoke-SalesforceApex debug options' {
            BeforeEach {
                Mock Invoke-Salesforce { '{"status":0,"result":{"success":true,"compiled":true}}' }
                $script:apexFile = Join-Path $TestDrive 'hello.apex'; Set-Content -LiteralPath $script:apexFile -Value 'System.debug(1);'
            }
            It 'passes -DebugLevel' {
                Invoke-SalesforceApex -ApexFile $script:apexFile -DebugLevel DETAIL -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "apex|run|--file|$($script:apexFile)|--debug-level|DETAIL|--target-org|me|--json" }
            }
            It 'passes each -CategoryLevel as its own flag' {
                Invoke-SalesforceApex -ApexFile $script:apexFile -CategoryLevel ApexCode=FINEST, Database=INFO | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "apex|run|--file|$($script:apexFile)|--category-level|ApexCode=FINEST|--category-level|Database=INFO|--json" }
            }
            It 'refuses both together, and values the CLI does not take' {
                { Invoke-SalesforceApex -ApexFile $script:apexFile -DebugLevel DB -CategoryLevel ApexCode=FINE } | Should -Throw -ExpectedMessage '*not both*'
                { Invoke-SalesforceApex -ApexFile $script:apexFile -DebugLevel LOUD } | Should -Throw
                foreach ($bad in 'ApexCode', 'ApexCode=', '=FINE', "ApexCode=FINE`n", 'A B=FINE') { { Invoke-SalesforceApex -ApexFile $script:apexFile -CategoryLevel $bad } | Should -Throw }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'is unchanged without the new options' {
                Invoke-SalesforceApex -ApexFile $script:apexFile | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "apex|run|--file|$($script:apexFile)|--json" }
            }
        }

        Context 'Test-SalesforceApex -Synchronous and -PollIntervalSeconds' {
            BeforeEach {
                Mock Invoke-Salesforce { '{"status":0,"result":{"summary":{"outcome":"Passed","testRunCoverage":"90%"},"tests":[{"FullName":"A.t","Outcome":"Pass"}]}}' }
            }
            It 'passes --synchronous and --poll-interval' {
                Test-SalesforceApex -ClassName AccountServiceTest -Synchronous -PollIntervalSeconds 5 -TargetOrg me | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--tests|AccountServiceTest|--synchronous|--poll-interval|5|--wait|10|--target-org|me|--result-format|json' }
            }
            It 'leaves them out by default' {
                Test-SalesforceApex -ClassName AccountServiceTest | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|run|test|--tests|AccountServiceTest|--wait|10|--result-format|json' }
            }
            It 'checks that -Synchronous has exactly one class, and the poll interval range' {
                { Test-SalesforceApex -Synchronous } | Should -Throw -ExpectedMessage '*needs -ClassName*'
                { Test-SalesforceApex -ClassName A -TestName t -Synchronous } | Should -Throw -ExpectedMessage '*-TestName*'
                { Test-SalesforceApex -TestsInProject -Synchronous } | Should -Throw -ExpectedMessage '*-TestsInProject*'
                { Test-SalesforceApex -ClassName A -PollIntervalSeconds 0 } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Get-SalesforceApexTestResult -ResultFormat' {
            BeforeEach {
                Mock Select-SalesforceRecords { @([pscustomobject]@{ Status = 'Completed' }) } -ModuleName 'psfdx-development'
            }
            It 'returns the CLI text for junit, tap and human, without --json' {
                Mock Invoke-Salesforce { '<testsuites/>' }
                (Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA -ResultFormat junit -OutputDirectory $TestDrive -TargetOrg me) | Should -Be '<testsuites/>'
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "apex|get|test|--test-run-id|707xx0000000001AAA|--output-dir|$TestDrive|--target-org|me|--result-format|junit" }
                Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA -ResultFormat tap | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|test|--test-run-id|707xx0000000001AAA|--result-format|tap' }
                Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA -ResultFormat human | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|test|--test-run-id|707xx0000000001AAA|--result-format|human' }
            }
            It 'rejects an unknown format' {
                { Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA -ResultFormat xml } | Should -Throw
            }
            It 'for a run that has not finished, returns a warning and no object in a text format, and the status object for json' {
                Mock Select-SalesforceRecords { @([pscustomobject]@{ Status = 'Processing' }, [pscustomobject]@{ Status = 'Completed' }) } -ModuleName 'psfdx-development'
                Mock Invoke-Salesforce { throw 'must not run' }
                foreach ($format in 'junit', 'tap', 'human') {
                    $out = @(Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA -ResultFormat $format -WarningVariable w -WarningAction SilentlyContinue)
                    $out.Count | Should -Be 0
                    ($w -join ' ') | Should -BeLike '*has not finished*1 of 2 tests*'
                }
                $json = Get-SalesforceApexTestResult -TestRunId 707xx0000000001AAA
                $json.Completed | Should -BeFalse
                $json.PendingTests | Should -Be 1
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Get-SalesforceApexCompileStatus' {
            It 'builds the command and returns the classes that do not compile' {
                Mock Invoke-Salesforce { '{"status":0,"result":[{"name":"Broken","type":"ApexClass","problem":"Variable does not exist: x","line":4}]}' }
                $r = @(Get-SalesforceApexCompileStatus -TargetOrg dev1)
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|compile-status|--target-org|dev1|--json' }
                $r.Count | Should -Be 1
                $r[0].name | Should -Be 'Broken'
            }
            It 'uses the default org without -TargetOrg, and returns nothing when everything compiles' {
                Mock Invoke-Salesforce { '{"status":0,"result":[]}' }
                @(Get-SalesforceApexCompileStatus).Count | Should -Be 0
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'apex|get|compile-status|--json' }
            }
            It 'throws the CLI message' {
                Mock Invoke-Salesforce { '{"status":1,"message":"No authorization information found for ghost."}' }
                { Get-SalesforceApexCompileStatus -TargetOrg ghost } | Should -Throw -ExpectedMessage '*No authorization*'
            }
        }

        It 'exports the new cmdlets' {
            $exports = (Get-Module psfdx-development).ExportedFunctions.Keys
            foreach ($n in 'Get-SalesforceCodeAnalyzerConfiguration', 'Get-SalesforceCodeAnalyzerSyntaxTree', 'Get-SalesforceApexCompileStatus') { $exports | Should -Contain $n }
        }
    }
}

Describe 'psfdx-development template generators (issue 254)' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"outputDir":"C:\\p\\out","created":["out/X/X.js"],"rawOutput":"create out/X/X.js"}}' }
            # A folder of its own for each test: $TestDrive is shared by the tests of a block, so files from one must not show up in the next.
            $script:out = Join-Path $TestDrive ('out-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:out -Force | Out-Null
        }

        Context 'each generator builds its command and returns the CLI result' {
            It '<Cmdlet> runs sf <Expected>' -ForEach @(
                @{ Cmdlet = 'New-SalesforceLightningApp'; Splat = @{ Name = 'MyApp'; Template = 'DefaultLightningApp' }; Expected = 'template|generate|lightning|app|--name|MyApp|--template|DefaultLightningApp' }
                @{ Cmdlet = 'New-SalesforceLightningEvent'; Splat = @{ Name = 'MyEvt'; Template = 'DefaultLightningEvt' }; Expected = 'template|generate|lightning|event|--name|MyEvt|--template|DefaultLightningEvt' }
                @{ Cmdlet = 'New-SalesforceLightningInterface'; Splat = @{ Name = 'MyIntf'; Template = 'DefaultLightningIntf' }; Expected = 'template|generate|lightning|interface|--name|MyIntf|--template|DefaultLightningIntf' }
                @{ Cmdlet = 'New-SalesforceLightningTest'; Splat = @{ Name = 'MyTest'; Template = 'DefaultLightningTest' }; Expected = 'template|generate|lightning|test|--name|MyTest|--template|DefaultLightningTest' }
                @{ Cmdlet = 'New-SalesforceLightningComponent'; Splat = @{ Name = 'card'; Type = 'lwc'; Template = 'typescript' }; Expected = 'template|generate|lightning|component|--name|card|--type|lwc|--template|typescript' }
                @{ Cmdlet = 'New-SalesforceVisualforcePage'; Splat = @{ Name = 'MyPage'; Label = 'My Page' }; Expected = 'template|generate|visualforce|page|--name|MyPage|--label|My Page' }
                @{ Cmdlet = 'New-SalesforceVisualforceComponent'; Splat = @{ Name = 'MyComp'; Label = 'My Comp'; Template = 'DefaultVFComponent' }; Expected = 'template|generate|visualforce|component|--name|MyComp|--label|My Comp|--template|DefaultVFComponent' }
                @{ Cmdlet = 'New-SalesforceStaticResource'; Splat = @{ Name = 'Logos'; Type = 'text/plain' }; Expected = 'template|generate|static-resource|--name|Logos|--type|text/plain' }
                @{ Cmdlet = 'New-SalesforceAnalyticsTemplate'; Splat = @{ Name = 'Dash' }; Expected = 'template|generate|analytics|template|--name|Dash' }
                @{ Cmdlet = 'New-SalesforceUiBundle'; Splat = @{ Name = 'Store'; Label = 'My Store'; Template = 'reactbasic' }; Expected = 'template|generate|ui-bundle|--name|Store|--label|My Store|--template|reactbasic' }
            ) {
                $r = & $Cmdlet @Splat -OutputDirectory $script:out
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq ($Expected + "|--output-dir|$($script:out)|--json") }
                $r.created | Should -Contain 'out/X/X.js'
                $r.outputDir | Should -Be 'C:\p\out'
            }
            It '<Cmdlet> needs only the name (and label) and leaves the CLI defaults alone' -ForEach @(
                @{ Cmdlet = 'New-SalesforceLightningApp'; Splat = @{ Name = 'A' }; Expected = 'template|generate|lightning|app|--name|A|--json' }
                @{ Cmdlet = 'New-SalesforceVisualforcePage'; Splat = @{ Name = 'P'; Label = 'L' }; Expected = 'template|generate|visualforce|page|--name|P|--label|L|--json' }
                @{ Cmdlet = 'New-SalesforceStaticResource'; Splat = @{ Name = 'R' }; Expected = 'template|generate|static-resource|--name|R|--json' }
                @{ Cmdlet = 'New-SalesforceLightningComponent'; Splat = @{ Name = 'c' }; Expected = 'template|generate|lightning|component|--name|c|--json' }
            ) {
                & $Cmdlet @Splat | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $Expected }
            }
        }

        Context 'overwrite protection' {
            It 'stops when the target already exists, names it, and does not run sf' {
                New-Item -ItemType Directory -Path (Join-Path $script:out 'card') | Out-Null
                { New-SalesforceLightningComponent -Name card -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*card*Use -Force*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'goes ahead with -Force' {
                New-Item -ItemType Directory -Path (Join-Path $script:out 'card') | Out-Null
                New-SalesforceLightningComponent -Name card -OutputDirectory $script:out -Force | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
            It 'checks the exact files each generator creates' -ForEach @(
                @{ Cmdlet = 'New-SalesforceVisualforcePage'; Splat = @{ Name = 'P'; Label = 'L' }; Existing = 'P.page' }
                @{ Cmdlet = 'New-SalesforceVisualforcePage'; Splat = @{ Name = 'P'; Label = 'L' }; Existing = 'P.page-meta.xml' }
                @{ Cmdlet = 'New-SalesforceVisualforceComponent'; Splat = @{ Name = 'C'; Label = 'L' }; Existing = 'C.component' }
                @{ Cmdlet = 'New-SalesforceStaticResource'; Splat = @{ Name = 'R' }; Existing = 'R.resource-meta.xml' }
                @{ Cmdlet = 'New-SalesforceLightningTest'; Splat = @{ Name = 'T' }; Existing = 'T.resource' }
                @{ Cmdlet = 'New-SalesforceAnalyticsTemplate'; Splat = @{ Name = 'A' }; Existing = 'A' }
                @{ Cmdlet = 'New-SalesforceLightningApp'; Splat = @{ Name = 'A' }; Existing = 'A' }
            ) {
                Set-Content -LiteralPath (Join-Path $script:out $Existing) -Value 'mine'
                { & $Cmdlet @Splat -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'checks the flexipages and uiBundles subfolders the CLI adds' {
                New-Item -ItemType Directory -Path (Join-Path $script:out 'flexipages') | Out-Null
                Set-Content -LiteralPath (Join-Path $script:out 'flexipages/Home.flexipage-meta.xml') -Value 'mine'
                { New-SalesforceFlexiPage -Name Home -Template HomePage -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*'
                New-Item -ItemType Directory -Path (Join-Path $script:out 'uiBundles/Store') -Force | Out-Null
                { New-SalesforceUiBundle -Name Store -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'checks the current folder when no output folder is given' {
                Push-Location -LiteralPath $script:out
                try {
                    New-Item -ItemType Directory -Path 'Here' | Out-Null
                    { New-SalesforceLightningApp -Name Here } | Should -Throw -ExpectedMessage '*already exists*'
                } finally { Pop-Location }
            }
            It 'does not stop for a different name in the same folder' {
                New-Item -ItemType Directory -Path (Join-Path $script:out 'other') | Out-Null
                New-SalesforceLightningApp -Name fresh -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
        }

        Context 'names and values are checked before sf runs' {
            It 'rejects names that are not API names, including a trailing line break' {
                foreach ($cmdlet in 'New-SalesforceLightningApp', 'New-SalesforceLightningComponent', 'New-SalesforceStaticResource', 'New-SalesforceUiBundle') {
                    foreach ($bad in 'my app', 'a;b', '1app', "app`n", '') { { & $cmdlet -Name $bad } | Should -Throw }
                }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'accepts every documented template and rejects others' {
                foreach ($t in 'default', 'analyticsDashboard', 'analyticsDashboardWithStep', 'typescript') { { New-SalesforceLightningComponent -Name n$($t.Length) -Template $t -OutputDirectory $script:out } | Should -Not -Throw }
                { New-SalesforceLightningComponent -Name x -Template fancy } | Should -Throw
                { New-SalesforceLightningComponent -Name x -Type vue } | Should -Throw
                { New-SalesforceUiBundle -Name x -Template svelte } | Should -Throw
            }
            It 'checks the static resource type and requires visualforce labels' {
                foreach ($bad in 'zip', 'application/zip; rm', "text/plain`n", 'a b/c') { { New-SalesforceStaticResource -Name R -Type $bad } | Should -Throw }
                # A missing mandatory parameter would make PowerShell prompt, so check the declaration instead of calling without it.
                foreach ($cmdlet in 'New-SalesforceVisualforcePage', 'New-SalesforceVisualforceComponent') {
                    (Get-Command $cmdlet).Parameters['Label'].Attributes.Where({ $_ -is [System.Management.Automation.ParameterAttribute] })[0].Mandatory | Should -BeTrue
                }
                { New-SalesforceVisualforcePage -Name P -Label '' } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'throws the CLI message, for example for a wrong parent folder' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Lightning bundles must have a parent folder named ''aura''."}' }
                { New-SalesforceLightningApp -Name Nope -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*parent folder named ''aura''*'
            }
        }

        Context 'New-SalesforceUiEmbedding' {
            It 'passes each sandbox permission as its own flag' {
                New-SalesforceUiEmbedding -Name status -Src https://status.example.com -Title 'Status page' -Sandbox allow-scripts, allow-forms -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|ui-embedding|--name|status|--src|https://status.example.com|--title|Status page|--sandbox|allow-scripts|--sandbox|allow-forms|--output-dir|$($script:out)|--json" }
            }
            It 'needs an https URL, a title and a valid sandbox value' {
                foreach ($bad in 'http://status.example.com', 'status.example.com', 'ftp://x', 'javascript:alert(1)') { { New-SalesforceUiEmbedding -Name s -Src $bad -Title T -Sandbox allow-scripts } | Should -Throw -ExpectedMessage '*https*' }
                { New-SalesforceUiEmbedding -Name s -Src https://x.example.com -Title T -Sandbox allow-everything } | Should -Throw
                { New-SalesforceUiEmbedding -Name s -Src https://x.example.com -Title '' -Sandbox allow-scripts } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'New-SalesforceFlexiPage' {
            It 'passes a record page with every option, one flag per field' {
                New-SalesforceFlexiPage -Name Acct -Template RecordPage -SObject Account -Label 'Acct page' -Description 'For accounts' -PrimaryField Name -SecondaryFields Industry, Phone -DetailFields Name, Type -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|flexipage|--name|Acct|--template|RecordPage|--sobject|Account|--label|Acct page|--description|For accounts|--primary-field|Name|--secondary-fields|Industry|--secondary-fields|Phone|--detail-fields|Name|--detail-fields|Type|--output-dir|$($script:out)|--json" }
            }
            It 'needs -SObject for a record page, and keeps record-page options off other pages' {
                { New-SalesforceFlexiPage -Name A -Template RecordPage } | Should -Throw -ExpectedMessage '*needs -SObject*'
                { New-SalesforceFlexiPage -Name A -Template HomePage -PrimaryField Name } | Should -Throw -ExpectedMessage '*only for a RecordPage*'
                { New-SalesforceFlexiPage -Name A -Template AppPage -DetailFields Name } | Should -Throw -ExpectedMessage '*only for a RecordPage*'
                { New-SalesforceFlexiPage -Name A -Template HomePage -OutputDirectory $script:out } | Should -Not -Throw
                { New-SalesforceFlexiPage -Name A -Template Other } | Should -Throw
            }
            It 'allows at most 11 secondary fields' {
                { New-SalesforceFlexiPage -Name B -Template RecordPage -SObject Account -SecondaryFields (1..12 | ForEach-Object { "F$_" }) } | Should -Throw -ExpectedMessage '*at most 11*'
                { New-SalesforceFlexiPage -Name B -Template RecordPage -SObject Account -SecondaryFields (1..11 | ForEach-Object { "F$_" }) -OutputDirectory $script:out } | Should -Not -Throw
            }
        }

        Context 'New-SalesforceLightningOutApp' {
            It 'passes every option' {
                $def = Join-Path $TestDrive 'lo.json'; Set-Content -LiteralPath $def -Value '{}'
                New-SalesforceLightningOutApp -AppName Widget -Components c/cart, c/list -DefinitionFile $def -EcaName WEca -EcaContactEmail a@b.com -EcaCallbackUrl https://x.example.com/cb -HostDomains https://x.example.com, https://y.example.com -Runtime CLWR -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|lightning-out|--app-name|Widget|--components|c/cart|--components|c/list|--definition-file|$def|--eca-name|WEca|--eca-contact-email|a@b.com|--eca-callback-url|https://x.example.com/cb|--host-domains|https://x.example.com|--host-domains|https://y.example.com|--runtime|CLWR|--output-dir|$($script:out)|--json" }
            }
            It 'passes the site and access of a CLWR app' {
                New-SalesforceLightningOutApp -AppName Widget -Runtime CLWR -Site 'My Site' -Access guest -EcaName WEca -EcaContactEmail a@b.com -EcaCallbackUrl https://x.example.com/cb -HostDomains https://x.example.com -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|lightning-out|--app-name|Widget|--eca-name|WEca|--eca-contact-email|a@b.com|--eca-callback-url|https://x.example.com/cb|--host-domains|https://x.example.com|--runtime|CLWR|--site|My Site|--access|guest|--output-dir|$($script:out)|--json" }
            }
            It 'needs no External Client App or host domains for a CLWR app for guests' {
                New-SalesforceLightningOutApp -AppName MyLoApp -Runtime CLWR -Access guest -Site 'My Site' -Components c/myHeader -OutputDirectory $script:out | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|lightning-out|--app-name|MyLoApp|--components|c/myHeader|--runtime|CLWR|--site|My Site|--access|guest|--output-dir|$($script:out)|--json" }
            }
            It 'still needs them for a CLWR app for signed-in users' {
                { New-SalesforceLightningOutApp -AppName A -Runtime CLWR -Access authenticated } | Should -Throw -ExpectedMessage '*-EcaName, -HostDomains, -EcaContactEmail, -EcaCallbackUrl*'
                { New-SalesforceLightningOutApp -AppName A -Runtime CLWR } | Should -Throw -ExpectedMessage '*-EcaName*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'rejects an access value the CLI does not know' {
                { New-SalesforceLightningOutApp -AppName A -Access anonymous } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'names the missing required values before running sf, unless a definition file is given' {
                { New-SalesforceLightningOutApp -AppName A } | Should -Throw -ExpectedMessage '*-EcaName, -Runtime, -HostDomains, -EcaContactEmail, -EcaCallbackUrl*'
                { New-SalesforceLightningOutApp -AppName A -EcaName E -Runtime LWR_CORE } | Should -Throw -ExpectedMessage '*-HostDomains, -EcaContactEmail, -EcaCallbackUrl*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                $def = Join-Path $TestDrive 'lo.json'; Set-Content -LiteralPath $def -Value '{}'
                { New-SalesforceLightningOutApp -DefinitionFile $def -OutputDirectory $script:out } | Should -Not -Throw
            }
            It 'checks the definition file, the callback URL and the runtime' {
                { New-SalesforceLightningOutApp -DefinitionFile (Join-Path $TestDrive 'nope.json') } | Should -Throw -ExpectedMessage '*does not exist*'
                $def = Join-Path $TestDrive 'lo2.json'; Set-Content -LiteralPath $def -Value '{}'
                { New-SalesforceLightningOutApp -DefinitionFile $def -EcaCallbackUrl http://x.example.com/cb } | Should -Throw -ExpectedMessage '*https*'
                { New-SalesforceLightningOutApp -DefinitionFile $def -Runtime OTHER } | Should -Throw
            }
            It 'checks for the app file the CLI writes, whether the name is a parameter or comes from the definition file' {
                $apps = Join-Path $script:out 'lightningOutApps'
                New-Item -ItemType Directory -Path $apps | Out-Null
                Set-Content -LiteralPath (Join-Path $apps 'Widget.lightningOutApp-meta.xml') -Value 'mine'
                $def = Join-Path $TestDrive ('lo-' + [guid]::NewGuid().ToString('N') + '.json')
                Set-Content -LiteralPath $def -Value '{ "appName": "Widget", "runtime": "LWR_CORE" }'
                { New-SalesforceLightningOutApp -AppName Widget -DefinitionFile $def -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*Widget.lightningOutApp-meta.xml*'
                { New-SalesforceLightningOutApp -DefinitionFile $def -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*Widget.lightningOutApp-meta.xml*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                New-SalesforceLightningOutApp -AppName Widget -DefinitionFile $def -OutputDirectory $script:out -Force | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
            }
            It 'also checks the External Client App file, from a parameter or the definition file' {
                $ecas = Join-Path $script:out 'externalClientApps'
                New-Item -ItemType Directory -Path $ecas | Out-Null
                Set-Content -LiteralPath (Join-Path $ecas 'WidgetEca.eca-meta.xml') -Value 'mine'
                $def = Join-Path $TestDrive ('lo-' + [guid]::NewGuid().ToString('N') + '.json')
                Set-Content -LiteralPath $def -Value '{ "appName": "Fresh", "eca": { "name": "WidgetEca" } }'
                { New-SalesforceLightningOutApp -DefinitionFile $def -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*WidgetEca.eca-meta.xml*'
                $def2 = Join-Path $TestDrive ('lo-' + [guid]::NewGuid().ToString('N') + '.json')
                Set-Content -LiteralPath $def2 -Value '{ "appName": "Fresh" }'
                { New-SalesforceLightningOutApp -DefinitionFile $def2 -EcaName WidgetEca -OutputDirectory $script:out } | Should -Throw -ExpectedMessage '*already exists*WidgetEca.eca-meta.xml*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'a definition file it cannot read does not stop generation, and a parameter overrides the file name' {
                $bad = Join-Path $TestDrive ('lo-' + [guid]::NewGuid().ToString('N') + '.json')
                Set-Content -LiteralPath $bad -Value 'not json'
                { New-SalesforceLightningOutApp -DefinitionFile $bad -OutputDirectory $script:out } | Should -Not -Throw
                $apps = Join-Path $script:out 'lightningOutApps'
                New-Item -ItemType Directory -Path $apps | Out-Null
                Set-Content -LiteralPath (Join-Path $apps 'FromFile.lightningOutApp-meta.xml') -Value 'mine'
                $def = Join-Path $TestDrive ('lo-' + [guid]::NewGuid().ToString('N') + '.json')
                Set-Content -LiteralPath $def -Value '{ "appName": "FromFile" }'
                { New-SalesforceLightningOutApp -AppName Other -DefinitionFile $def -OutputDirectory $script:out } | Should -Not -Throw
            }
        }

        Context 'New-SalesforceExperienceSite (preview)' {
            It 'passes every option, including the org' {
                New-SalesforceExperienceSite -Name 'Partner Portal' -TemplateName 'Build Your Own (LWR)' -AdminEmail a@b.com -UrlPathPrefix partners -OutputDirectory $script:out -TargetOrg dev1 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "template|generate|digital-experience|site|--name|Partner Portal|--template-name|Build Your Own (LWR)|--admin-email|a@b.com|--url-path-prefix|partners|--output-dir|$($script:out)|--target-org|dev1|--json" }
            }
            It 'checks the template and the URL prefix' {
                { New-SalesforceExperienceSite -Name S -TemplateName 'Other' } | Should -Throw
                foreach ($bad in 'my-site', 'a b', "site`n", 'a/b') { { New-SalesforceExperienceSite -Name S -TemplateName 'Build Your Own (LWR)' -UrlPathPrefix $bad } | Should -Throw }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'partially wrapped generators' {
            It 'New-SalesforceApexTrigger passes -Template' {
                New-SalesforceApexTrigger -Name AccTrigger -SObject Account -Template ApexTrigger | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|apex|trigger|--name|AccTrigger|--event|before insert|--sobject|Account|--template|ApexTrigger' }
            }
            It 'New-SalesforceApexClass reaches every template' {
                foreach ($t in 'DefaultApexClass', 'ApexUnitTest', 'InboundEmailService', 'ApexException', 'BasicUnitTest', 'Batchable', 'Queueable') {
                    { New-SalesforceApexClass -Name C -Template $t } | Should -Not -Throw
                }
                { New-SalesforceApexClass -Name C -Template Other } | Should -Throw
            }
            It 'New-SalesforceProject passes -LwcLanguage and every template' {
                New-SalesforceProject -Name p -LwcLanguage typescript | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'template|generate|project|--name|p|--lwc-language|typescript|--template|standard|--json' }
                foreach ($t in 'standard', 'empty', 'analytics', 'reactinternalapp', 'reactexternalapp', 'angularinternalapp', 'angularexternalapp', 'vueinternalapp', 'vueexternalapp', 'agent') { { New-SalesforceProject -Name p -Template $t } | Should -Not -Throw }
                { New-SalesforceProject -Name p -LwcLanguage python } | Should -Throw
            }
        }

        Context 'Start-SalesforceLwcDevServer new options' {
            BeforeEach {
                Mock Test-SalesforceLightningDevPluginInstalled { $true }
                Mock Invoke-Salesforce { }
            }
            It 'passes -DeviceId for an app, and desktop as a device type' {
                Start-SalesforceLwcDevServer -Mode App -Name Sales -DeviceType ios -DeviceId 8A1B -TargetOrg dev1
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|app|--name|Sales|--device-type|ios|--device-id|8A1B|--target-org|dev1' }
                Start-SalesforceLwcDevServer -Mode App -DeviceType desktop
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|app|--device-type|desktop' }
            }
            It 'passes -ClientSelect for a component' {
                Start-SalesforceLwcDevServer -Mode Component -ClientSelect -TargetOrg dev1
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'lightning|dev|component|--client-select|--target-org|dev1' }
            }
            It 'keeps each option to the mode it belongs to' {
                { Start-SalesforceLwcDevServer -Mode Component -DeviceId 8A1B } | Should -Throw -ExpectedMessage '*only supported with -Mode App*'
                { Start-SalesforceLwcDevServer -Mode App -ClientSelect } | Should -Throw -ExpectedMessage '*only supported with -Mode Component*'
                { Start-SalesforceLwcDevServer -Mode App -DeviceType desktop -DeviceId 8A1B } | Should -Throw -ExpectedMessage '*mobile device*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        It 'exports the new generators and keeps the guard private' {
            $exports = (Get-Module psfdx-development).ExportedFunctions.Keys
            foreach ($n in 'New-SalesforceLightningApp', 'New-SalesforceLightningComponent', 'New-SalesforceLightningEvent', 'New-SalesforceLightningInterface', 'New-SalesforceLightningTest', 'New-SalesforceLightningOutApp', 'New-SalesforceFlexiPage', 'New-SalesforceVisualforceComponent', 'New-SalesforceVisualforcePage', 'New-SalesforceStaticResource', 'New-SalesforceAnalyticsTemplate', 'New-SalesforceUiBundle', 'New-SalesforceUiEmbedding', 'New-SalesforceExperienceSite') { $exports | Should -Contain $n }
            $exports | Should -Not -Contain 'Assert-SalesforceGeneratedPathFree'
        }
    }
}

Describe 'psfdx-development UI bundle dev server (issue 257)' {
    InModuleScope 'psfdx-development' {
        BeforeEach {
            Mock Invoke-Salesforce { '' }
        }
        It 'starts the dev server with only what it is given' {
            Start-SalesforceUiBundleDevServer | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'ui-bundle|dev' }
        }
        It 'passes the name, url, port, open and org' {
            Start-SalesforceUiBundleDevServer -Name 'my app' -Url https://localhost:5173 -Port 4000 -Open -TargetOrg me | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'ui-bundle|dev|--name|my app|--url|https://localhost:5173|--port|4000|--open|--target-org|me' }
        }
        It 'checks the url and the port before it runs anything' {
            { Start-SalesforceUiBundleDevServer -Url 'localhost:5173' } | Should -Throw -ExpectedMessage '*absolute http:// or https:// URL*'
            { Start-SalesforceUiBundleDevServer -Url 'ftp://localhost' } | Should -Throw -ExpectedMessage '*absolute http:// or https:// URL*'
            { Start-SalesforceUiBundleDevServer -Port 0 } | Should -Throw
            { Start-SalesforceUiBundleDevServer -Port 70000 } | Should -Throw
            { Start-SalesforceUiBundleDevServer -Name '' } | Should -Throw
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
        It 'is exported' {
            (Get-Module psfdx-development).ExportedFunctions.Keys | Should -Contain 'Start-SalesforceUiBundleDevServer'
        }
    }
}
