<#
Pester unit tests for psfdx-metadata module

Run with:

pwsh -NoLogo -NoProfile -Command "Invoke-Pester -Path . -CI"
#>

# Ensure clean slate and load module locally
Get-Module -Name 'psfdx-metadata' -All | ForEach-Object {
    try { Remove-Module -ModuleInfo $_ -Force -ErrorAction Stop } catch { }
}

$moduleManifest = Join-Path -Path $PSScriptRoot -ChildPath 'psfdx-metadata.psd1'
Import-Module $moduleManifest -Force | Out-Null

Describe 'Retrieve-SalesforceComponent' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            # -Type is validated against the org's metadata types; fall back to the built-in list instead
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
        }
        It 'retrieves a metadata type' {
            Retrieve-SalesforceComponent -Type 'ApexClass' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|ApexClass|--json' }
        }
        It 'retrieves a named component with target org' {
            Retrieve-SalesforceComponent -Type 'ApexClass' -Name 'MyClass' -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|ApexClass:MyClass|--target-org|me|--json' }
        }
        It 'appends child name to named component' {
            Retrieve-SalesforceComponent -Type 'CustomField' -Name 'Account' -ChildName 'MyField__c' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|CustomField:Account.MyField__c|--json' }
        }
        It 'throws when ChildName is used without Name' {
            { Retrieve-SalesforceComponent -Type 'CustomField' -ChildName 'MyField__c' } | Should -Throw -ExpectedMessage 'Specify -Name when using -ChildName.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|retrieve|start*' }
        }
        It 'adds wait and ignore conflicts flags' {
            Retrieve-SalesforceComponent -Type 'ApexClass' -Wait 5 -IgnoreConflicts | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|ApexClass|--wait|5|--ignore-conflicts|--json' }
        }
        It 'throws when output directory does not exist' {
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            { Retrieve-SalesforceComponent -Type 'ApexClass' -OutputDirectory $missing } | Should -Throw -ExpectedMessage "Output directory '$missing' does not exist."
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|retrieve|start*' }
        }
        It 'passes an output directory with spaces as one argument' {
            $dir = New-Item -Path (Join-Path $TestDrive 'out dir with spaces') -ItemType Directory
            Retrieve-SalesforceComponent -Type 'ApexClass' -OutputDirectory $dir.FullName | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { $Arguments.Count -eq 8 -and $Arguments[6] -eq $dir.FullName }
        }
        It 'passes the output directory when the path exists' {
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Retrieve-SalesforceComponent -Type 'ApexClass' -OutputDirectory $existing.FullName | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|retrieve|start|--metadata|ApexClass|--output-dir|$($existing.FullName)|--json" }
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }

        It 'returns the CLI result as an object with the retrieved files' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[{"fullName":"AccountService","type":"ApexClass","state":"Changed","filePath":"force-app/main/default/classes/AccountService.cls"}],"messages":[]}}' }
            $result = Retrieve-SalesforceComponent -Type 'ApexClass' -Name 'AccountService'
            $result.success | Should -BeTrue
            $result.status | Should -Be 'Succeeded'
            @($result.files).Count | Should -Be 1
            $result.files[0].fullName | Should -Be 'AccountService'
            $result.files[0].state | Should -Be 'Changed'
            $result.files[0].filePath | Should -Be 'force-app/main/default/classes/AccountService.cls'
        }

        It 'throws the CLI message when the retrieve fails' {
            Mock Invoke-Salesforce { '{"status":1,"name":"RetrieveFailed","message":"Entity of type ApexClass named Missing cannot be found"}' }
            { Retrieve-SalesforceComponent -Type 'ApexClass' -Name 'Missing' } | Should -Throw -ExpectedMessage '*cannot be found*'
        }
    }
}

Describe 'Retrieve-SalesforceComponent needs a Salesforce DX project' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Invoke-Salesforce { '{"status":0,"result":{"success":true,"files":[]}}' }
        }

        It 'throws an actionable message without calling sf when there is no sfdx-project.json here or above' {
            $outside = New-Item -Path (Join-Path $TestDrive 'not-a-project') -ItemType Directory -Force
            Push-Location -LiteralPath $outside.FullName
            try {
                if (Find-SalesforceProjectFile) { Set-ItResult -Skipped -Because 'the test drive sits inside a Salesforce DX project' ; return }
                { Retrieve-SalesforceComponent -Type 'ApexClass' -Name 'A' } | Should -Throw -ExpectedMessage '*must run inside a Salesforce DX project*New-SalesforceProject*Retrieve-SalesforceMetadata*'
                Assert-MockCalled Invoke-Salesforce -Times 0
            } finally { Pop-Location }
        }

        It 'finds sfdx-project.json in a parent folder and runs the retrieve' {
            $project = New-Item -Path (Join-Path $TestDrive 'project') -ItemType Directory -Force
            Set-Content -LiteralPath (Join-Path $project.FullName 'sfdx-project.json') -Value '{"packageDirectories":[{"path":"force-app","default":true}]}'
            $nested = New-Item -Path (Join-Path $project.FullName (Join-Path 'force-app' 'main')) -ItemType Directory -Force
            Push-Location -LiteralPath $nested.FullName
            try {
                Find-SalesforceProjectFile | Should -Be (Join-Path $project.FullName 'sfdx-project.json')
                Retrieve-SalesforceComponent -Type 'ApexClass' -Name 'A' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|ApexClass:A|--json' }
            } finally { Pop-Location }
        }
    }
}

Describe 'Retrieve-SalesforceField and Retrieve-SalesforceValidationRule' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            # -Type is validated against the org's metadata types; fall back to the built-in list instead
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
        }
        It 'retrieves a custom field as CustomField:Object.Field' {
            Retrieve-SalesforceField -ObjectName 'Account' -FieldName 'MyField__c' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|CustomField:Account.MyField__c|--json' }
        }
        It 'retrieves a validation rule as ValidationRule:Object.Rule' {
            Retrieve-SalesforceValidationRule -ObjectName 'Account' -RuleName 'MyRule' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|ValidationRule:Account.MyRule|--json' }
        }
    }
}

Describe 'Retrieve-SalesforceMetadata' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce {}
        }
        It 'throws when manifest file does not exist' {
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ("$([guid]::NewGuid()).xml")
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                { Retrieve-SalesforceMetadata -Manifest $missing -OutputDirectory $existing.FullName } | Should -Throw -ExpectedMessage "Manifest file '$missing' does not exist."
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }
        It 'throws when output directory does not exist' {
            $manifest = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ("$([guid]::NewGuid()).xml")) -ItemType File
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            try {
                { Retrieve-SalesforceMetadata -Manifest $manifest.FullName -OutputDirectory $missing } | Should -Throw -ExpectedMessage "Output directory '$missing' does not exist."
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            finally {
                Remove-Item -LiteralPath $manifest.FullName -Force
            }
        }
        It 'builds retrieve command with quoted manifest and output directory' {
            $manifest = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ("$([guid]::NewGuid()).xml")) -ItemType File
            $outputDir = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Retrieve-SalesforceMetadata -Manifest $manifest.FullName -OutputDirectory $outputDir.FullName -Unzip -TargetOrg 'me' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|retrieve|start|--manifest|$($manifest.FullName)|--target-metadata-dir|$($outputDir.FullName)|--unzip|--target-org|me" }
            }
            finally {
                Remove-Item -LiteralPath $manifest.FullName -Force
                Remove-Item -LiteralPath $outputDir.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Retrieve-SalesforcePackage' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce {}
        }
        It 'throws when output directory does not exist' {
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            { Retrieve-SalesforcePackage -Name 'MyPkg' -OutputDirectory $missing } | Should -Throw -ExpectedMessage "Output directory '$missing' does not exist."
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
        It 'builds retrieve command with quoted package name and output directory' {
            $outputDir = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Retrieve-SalesforcePackage -Name 'MyPkg' -OutputDirectory $outputDir.FullName -TargetOrg 'me' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|retrieve|start|--package-name|MyPkg|--output-dir|$($outputDir.FullName)|--target-org|me" }
            }
            finally {
                Remove-Item -LiteralPath $outputDir.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Retrieve-SalesforceOrg' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce {}
        }
        It 'creates a manifest then retrieves using it' {
            Retrieve-SalesforceOrg -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|generate|manifest|--from-org|me|--name=allMetadata|--output-dir|.' }
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--target-org|me|--manifest|allMetadata.xml' }
        }
        It 'includes unlocked packages when requested' {
            Retrieve-SalesforceOrg -IncludePackages | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|generate|manifest|--name=allMetadata|--output-dir|.|--include-packages=unlocked' }
        }
    }
}

Describe 'Deploy-SalesforceComponent' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            # -Type is validated against the org's metadata types; fall back to the built-in list instead
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Invoke-Salesforce { '{"status":0,"result":{}}' }
        }
        It 'throws when neither Type nor SourceDirectory is provided' {
            { Deploy-SalesforceComponent } | Should -Throw -ExpectedMessage 'Specify -Type or -SourceDirectory when deploying metadata.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|deploy|start*' }
        }
        It 'throws when Name is provided without Type' {
            # The Type/SourceDirectory guard runs first, so that is the message thrown when only -Name is given
            { Deploy-SalesforceComponent -Name 'MyClass' } | Should -Throw -ExpectedMessage 'Specify -Type or -SourceDirectory when deploying metadata.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|deploy|start*' }
        }
        It 'throws when both ConciseResults and DetailedResults are provided' {
            { Deploy-SalesforceComponent -Type 'ApexClass' -ConciseResults -DetailedResults } | Should -Throw -ExpectedMessage 'Specify only one of -ConciseResults or -DetailedResults.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|deploy|start*' }
        }
        It 'deploys named component with target org, default test level and json' {
            Deploy-SalesforceComponent -Type 'ApexClass' -Name 'MyClass' -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|start|--metadata|ApexClass:MyClass|--target-org|me|--test-level|NoTestRun|--json' }
        }
        It 'adds dry run before json' {
            Deploy-SalesforceComponent -Type 'ApexClass' -DryRun | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|start|--metadata|ApexClass|--test-level|NoTestRun|--dry-run|--json' }
        }
        It 'throws when source path does not exist' {
            $missing = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
            { Deploy-SalesforceComponent -SourceDirectory $missing } | Should -Throw -ExpectedMessage "Source path '$missing' does not exist."
            Assert-MockCalled Invoke-Salesforce -Times 0 -ParameterFilter { ($Arguments -join '|') -like 'project|deploy|start*' }
        }
        It 'deploys from a quoted source directory' {
            $existing = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())) -ItemType Directory
            try {
                Deploy-SalesforceComponent -SourceDirectory $existing.FullName | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|start|--source-dir|$($existing.FullName)|--test-level|NoTestRun|--json" }
            }
            finally {
                Remove-Item -LiteralPath $existing.FullName -Force -Recurse
            }
        }
    }
}

Describe 'Deploy-SalesforceMetadata' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{}}' }
        }
        It 'throws when no input option is provided' {
            { Deploy-SalesforceMetadata } | Should -Throw -ExpectedMessage 'Specify exactly one of -Manifest, -InputDirectory, or -ManifestPackage.'
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
        It 'throws when more than one input option is provided' {
            $manifest = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ("$([guid]::NewGuid()).xml")) -ItemType File
            try {
                { Deploy-SalesforceMetadata -Manifest $manifest.FullName -ManifestPackage } | Should -Throw -ExpectedMessage 'Specify exactly one of -Manifest, -InputDirectory, or -ManifestPackage.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            finally {
                Remove-Item -LiteralPath $manifest.FullName -Force
            }
        }
        It 'deploys using a quoted manifest' {
            $manifest = New-Item -Path (Join-Path ([System.IO.Path]::GetTempPath()) ("$([guid]::NewGuid()).xml")) -ItemType File
            try {
                Deploy-SalesforceMetadata -Manifest $manifest.FullName -TargetOrg 'me' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|start|--manifest|$($manifest.FullName)|--target-org|me|--json" }
            }
            finally {
                Remove-Item -LiteralPath $manifest.FullName -Force
            }
        }
        It 'deploys a single package artifact' {
            Deploy-SalesforceMetadata -ManifestPackage | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|start|--single-package|--json' }
        }
    }
}

Describe 'Deploy lifecycle cmdlets' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"id":"0Af000000000001AAA","status":"Succeeded"}}' }
        }

        Context 'Test-SalesforceDeploy' {
            It 'validates a source directory with local tests by default' {
                $dir = New-Item -Path (Join-Path $TestDrive 'force-app') -ItemType Directory
                $result = Test-SalesforceDeploy -SourceDirectory $dir.FullName -TargetOrg 'prod' -Wait 30
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--source-dir|$($dir.FullName)|--target-org|prod|--wait|30|--test-level|RunLocalTests|--json" }
                @($result)[0].id | Should -Be '0Af000000000001AAA'
            }
            It 'validates a manifest with specific tests, async and concise' {
                $manifest = New-Item -Path (Join-Path $TestDrive 'package.xml') -ItemType File
                Test-SalesforceDeploy -Manifest $manifest.FullName -TestLevel SpecificTests -Tests 'MyTest' -IgnoreWarnings -Async -ConciseResults | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -like "project|deploy|validate|--manifest|$($manifest.FullName)|--ignore-warnings|--async|--test-level|RunSpecifiedTests*--concise|--json" }
            }
            It 'validates a metadata directory as a single package with detailed results' {
                $dir = New-Item -Path (Join-Path $TestDrive 'mdapi') -ItemType Directory
                Test-SalesforceDeploy -InputDirectory $dir.FullName -ManifestPackage -DetailedResults | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--metadata-dir|$($dir.FullName)|--single-package|--test-level|RunLocalTests|--verbose|--json" }
            }
            It 'validates a Metadata API ZIP whose path contains spaces as one --metadata-dir value' {
                $folder = New-Item -Path (Join-Path $TestDrive 'my folder') -ItemType Directory
                $zip = New-Item -Path (Join-Path $folder.FullName 'mdapi package.zip') -ItemType File
                Test-SalesforceDeploy -InputDirectory $zip.FullName -TargetOrg 'my-org' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--metadata-dir|$($zip.FullName)|--target-org|my-org|--test-level|RunLocalTests|--json" }
            }
            It 'validates a Metadata API ZIP as a single package' {
                $zip = New-Item -Path (Join-Path $TestDrive 'single.ZIP') -ItemType File
                Test-SalesforceDeploy -InputDirectory $zip.FullName -ManifestPackage | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--metadata-dir|$($zip.FullName)|--single-package|--test-level|RunLocalTests|--json" }
            }
            It 'throws for a missing or unsupported -InputDirectory path' {
                $txt = New-Item -Path (Join-Path $TestDrive 'mdapi.txt') -ItemType File
                { Test-SalesforceDeploy -InputDirectory (Join-Path $TestDrive 'missing.zip') } | Should -Throw -ExpectedMessage "Input path '*missing.zip' does not exist."
                { Test-SalesforceDeploy -InputDirectory $txt.FullName } | Should -Throw -ExpectedMessage "Input path '*mdapi.txt' must be a directory or a .zip file."
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'rejects -InputDirectory combined with another source option' {
                $zip = New-Item -Path (Join-Path $TestDrive 'excl.zip') -ItemType File
                $dir = New-Item -Path (Join-Path $TestDrive 'excl-src') -ItemType Directory
                { Test-SalesforceDeploy -InputDirectory $zip.FullName -SourceDirectory $dir.FullName } | Should -Throw -ExpectedMessage 'Specify exactly one of -Manifest, -SourceDirectory, -InputDirectory, or -Metadata.'
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName -ManifestPackage } | Should -Throw -ExpectedMessage '-ManifestPackage can only be used with -InputDirectory.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'rejects NoTests during parameter validation' {
                $dir = New-Item -Path (Join-Path $TestDrive 'notests') -ItemType Directory
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel NoTests } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'maps each supported test level to a CLI value' {
                $dir = New-Item -Path (Join-Path $TestDrive 'levels') -ItemType Directory
                Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel TestsInOrgAndPackages | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--source-dir|$($dir.FullName)|--test-level|RunAllTestsInOrg|--json" }
                Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel TestsInOrg | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--source-dir|$($dir.FullName)|--test-level|RunLocalTests|--json" }
                Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel SpecificTests -Tests 'MyTest' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--source-dir|$($dir.FullName)|--test-level|RunSpecifiedTests|--tests|MyTest|--json" }
                Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel RelevantTests | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "project|deploy|validate|--source-dir|$($dir.FullName)|--test-level|RunRelevantTests|--json" }
            }
            It 'requires test names for SpecificTests' {
                $dir = New-Item -Path (Join-Path $TestDrive 'specific') -ItemType Directory
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName -TestLevel SpecificTests } | Should -Throw -ExpectedMessage 'Provide one or more -Tests when using -TestLevel SpecificTests.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws unless exactly one source option is given' {
                { Test-SalesforceDeploy } | Should -Throw -ExpectedMessage 'Specify exactly one of -Manifest, -SourceDirectory, -InputDirectory, or -Metadata.'
                { Test-SalesforceDeploy -Manifest 'a.xml' -SourceDirectory 'b' } | Should -Throw -ExpectedMessage 'Specify exactly one of -Manifest, -SourceDirectory, -InputDirectory, or -Metadata.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws for conflicting or missing options' {
                $dir = New-Item -Path (Join-Path $TestDrive 'src') -ItemType Directory
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName -Wait 5 -Async } | Should -Throw -ExpectedMessage 'Specify only one of -Wait or -Async.'
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName -ConciseResults -DetailedResults } | Should -Throw -ExpectedMessage 'Specify only one of -ConciseResults or -DetailedResults.'
                { Test-SalesforceDeploy -SourceDirectory (Join-Path $TestDrive 'missing') } | Should -Throw -ExpectedMessage "Source path '*missing' does not exist."
                { Test-SalesforceDeploy -Manifest (Join-Path $TestDrive 'missing.xml') } | Should -Throw -ExpectedMessage "Manifest file '*missing.xml' does not exist."
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws when the CLI reports failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Deploy failed"}' }
                $dir = New-Item -Path (Join-Path $TestDrive 'failsrc') -ItemType Directory
                { Test-SalesforceDeploy -SourceDirectory $dir.FullName } | Should -Throw
            }
        }

        Context 'Start-SalesforceQuickDeploy' {
            It 'quick deploys by job id' {
                Start-SalesforceQuickDeploy -JobId '0Af000000000001AAA' -TargetOrg 'prod' -Wait 10 -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|quick|--job-id|0Af000000000001AAA|--target-org|prod|--wait|10|--json' }
            }
            It 'quick deploys the most recent validation asynchronously with concise output' {
                Start-SalesforceQuickDeploy -UseMostRecent -Async -ConciseResults -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|quick|--use-most-recent|--async|--concise|--json' }
            }
            It 'supports detailed results' {
                Start-SalesforceQuickDeploy -JobId '0Af000000000001' -DetailedResults -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|quick|--job-id|0Af000000000001|--verbose|--json' }
            }
            It 'does not deploy with -WhatIf' {
                Start-SalesforceQuickDeploy -JobId '0Af000000000001AAA' -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws without a valid job id' {
                { Start-SalesforceQuickDeploy -Confirm:$false } | Should -Throw -ExpectedMessage 'Specify -JobId or -UseMostRecent.'
                { Start-SalesforceQuickDeploy -JobId 'abc' -Confirm:$false } | Should -Throw -ExpectedMessage "Job ID 'abc' is not a valid deploy job ID*"
                { Start-SalesforceQuickDeploy -JobId '0Af000000000001AAA' -UseMostRecent -Confirm:$false } | Should -Throw -ExpectedMessage 'Specify only one of -JobId or -UseMostRecent.'
                { Start-SalesforceQuickDeploy -UseMostRecent -Wait 5 -Async -Confirm:$false } | Should -Throw -ExpectedMessage 'Specify only one of -Wait or -Async.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws when the CLI reports failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Quick deploy failed"}' }
                { Start-SalesforceQuickDeploy -UseMostRecent -Confirm:$false } | Should -Throw
            }
        }

        Context 'Get-SalesforceDeployStatus' {
            It 'reports by job id' {
                $result = Get-SalesforceDeployStatus -JobId '0Af000000000001AAA' -TargetOrg 'me' -Wait 5
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--job-id|0Af000000000001AAA|--target-org|me|--wait|5|--json' }
                @($result)[0].status | Should -Be 'Succeeded'
            }
            It 'reports the most recent deployment' {
                Get-SalesforceDeployStatus -UseMostRecent | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--use-most-recent|--json' }
            }
            It 'throws without a valid job id or with a negative wait' {
                { Get-SalesforceDeployStatus } | Should -Throw -ExpectedMessage 'Specify -JobId or -UseMostRecent.'
                { Get-SalesforceDeployStatus -JobId 'bad id' } | Should -Throw -ExpectedMessage "Job ID 'bad id' is not a valid deploy job ID*"
                { Get-SalesforceDeployStatus -UseMostRecent -Wait -1 } | Should -Throw -ExpectedMessage '-Wait must be zero or greater (minutes).'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws when the CLI reports failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"No deploy found"}' }
                { Get-SalesforceDeployStatus -UseMostRecent } | Should -Throw
            }
        }

        Context 'Resume-SalesforceDeploy' {
            It 'resumes by job id' {
                Resume-SalesforceDeploy -JobId '0Af000000000001AAA' -Wait 20 -ConciseResults | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|resume|--job-id|0Af000000000001AAA|--wait|20|--concise|--json' }
            }
            It 'has no TargetOrg parameter and never emits --target-org' {
                (Get-Command Resume-SalesforceDeploy).Parameters.ContainsKey('TargetOrg') | Should -BeFalse
                { Resume-SalesforceDeploy -UseMostRecent -TargetOrg 'me' } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0
                Resume-SalesforceDeploy -UseMostRecent | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|resume|--use-most-recent|--json' }
            }
            It 'resumes the most recent deployment with detailed results' {
                Resume-SalesforceDeploy -UseMostRecent -DetailedResults | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|resume|--use-most-recent|--verbose|--json' }
            }
            It 'throws for missing job id or conflicting result options' {
                { Resume-SalesforceDeploy } | Should -Throw -ExpectedMessage 'Specify -JobId or -UseMostRecent.'
                { Resume-SalesforceDeploy -UseMostRecent -ConciseResults -DetailedResults } | Should -Throw -ExpectedMessage 'Specify only one of -ConciseResults or -DetailedResults.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws when the deployment failed' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Deploy failed"}' }
                { Resume-SalesforceDeploy -UseMostRecent } | Should -Throw
            }
        }

        Context 'Stop-SalesforceDeploy' {
            It 'cancels by job id' {
                Stop-SalesforceDeploy -JobId '0Af000000000001AAA' -TargetOrg 'me' -Wait 5 -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|cancel|--job-id|0Af000000000001AAA|--target-org|me|--wait|5|--json' }
            }
            It 'cancels the most recent deployment asynchronously' {
                Stop-SalesforceDeploy -UseMostRecent -Async -Confirm:$false | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|cancel|--use-most-recent|--async|--json' }
            }
            It 'does not cancel with -WhatIf' {
                Stop-SalesforceDeploy -JobId '0Af000000000001AAA' -WhatIf | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws without a valid job id' {
                { Stop-SalesforceDeploy -Confirm:$false } | Should -Throw -ExpectedMessage 'Specify -JobId or -UseMostRecent.'
                { Stop-SalesforceDeploy -JobId '123' -Confirm:$false } | Should -Throw -ExpectedMessage "Job ID '123' is not a valid deploy job ID*"
                { Stop-SalesforceDeploy -UseMostRecent -Wait 5 -Async -Confirm:$false } | Should -Throw -ExpectedMessage 'Specify only one of -Wait or -Async.'
                Assert-MockCalled Invoke-Salesforce -Times 0
            }
            It 'throws when the CLI reports failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Cannot cancel"}' }
                { Stop-SalesforceDeploy -UseMostRecent -Confirm:$false } | Should -Throw
            }
        }

        Context 'Manifest exports' {
            It 'exports the lifecycle cmdlets' {
                $exported = (Get-Module 'psfdx-metadata').ExportedFunctions.Keys
                foreach ($name in 'Test-SalesforceDeploy','Start-SalesforceQuickDeploy','Get-SalesforceDeployStatus','Resume-SalesforceDeploy','Stop-SalesforceDeploy') {
                    $exported | Should -Contain $name
                }
            }
        }
    }
}

Describe 'Describe-SalesforceObjects' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":["Account","Contact"]}' }
        }
        It 'lists objects with target org and json' {
            $out = Describe-SalesforceObjects -TargetOrg 'me'
            $out.Count | Should -Be 2
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'sobject|list|--target-org|me|--json' }
        }
        It 'keeps the org as the first positional parameter, so existing calls still work' {
            Describe-SalesforceObjects 'dev1' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'sobject|list|--target-org|dev1|--json' }
        }
        It 'lists only one category, in the lower case the CLI expects' {
            foreach ($c in 'all', 'standard', 'custom') {
                Describe-SalesforceObjects -Category $c.ToUpperInvariant() -TargetOrg 'me' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq "sobject|list|--sobject|$c|--target-org|me|--json" }
            }
            { Describe-SalesforceObjects -Category tooling } | Should -Throw
        }
    }
}

Describe 'Describe-SalesforceObject' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"name":"Account"}}' }
        }
        It 'describes an object with tooling api' {
            $out = Describe-SalesforceObject -Name 'Account' -TargetOrg 'me' -UseToolingApi
            $out.name | Should -Be 'Account'
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'sobject|describe|--target-org|me|--sobject|Account|--use-tooling-api|--json' }
        }
    }
}

Describe 'Describe-SalesforceFields' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Describe-SalesforceObject {
                [pscustomobject]@{
                    fields = @(
                        [pscustomobject]@{ name = 'Name'; label = 'Account Name'; type = 'string'; byteLength = 255 },
                        [pscustomobject]@{ name = 'Id'; label = 'Account ID'; type = 'id'; byteLength = 18 }
                    )
                }
            }
        }
        It 'returns fields sorted by name' {
            $out = Describe-SalesforceFields -ObjectName 'Account' -TargetOrg 'me'
            $out.Count | Should -Be 2
            $out[0].name | Should -Be 'Id'
            $out[1].name | Should -Be 'Name'
            Assert-MockCalled Describe-SalesforceObject -Times 1 -ParameterFilter { $Name -eq 'Account' -and $TargetOrg -eq 'me' }
        }

        It 'keeps every property of the field describe, including false, null, nested and namespaced values' {
            Mock Invoke-Salesforce {
                '{"status":0,"result":{"name":"Account","fields":[' +
                '{"name":"acme__Score__c","label":"Score","type":"double","byteLength":0,"custom":true,"nillable":true,"calculated":true,"calculatedFormula":"1+1","referenceTo":[],"precision":18,"scale":2,"defaultValue":null,"picklistValues":[]},' +
                '{"name":"ParentId","label":"Parent","type":"reference","byteLength":18,"custom":false,"nillable":true,"calculated":false,"referenceTo":["Account"],"relationshipName":"Parent","picklistValues":[]},' +
                '{"name":"Rating","label":"Rating","type":"picklist","byteLength":120,"custom":false,"nillable":true,"calculated":false,"referenceTo":[],"picklistValues":[{"value":"Hot","active":true,"defaultValue":false}]}' +
                ']}}'
            }
            Mock Describe-SalesforceObject { Show-SalesforceResult -Result (Invoke-Salesforce -FilePath 'sf' -Arguments @('sobject', 'describe')) }
            $out = @(Describe-SalesforceFields -ObjectName 'Account')
            ($out.name -join ',') | Should -Be 'acme__Score__c,ParentId,Rating'
            $score = $out[0]
            $score.custom | Should -BeTrue
            $score.calculated | Should -BeTrue
            $score.calculatedFormula | Should -Be '1+1'
            $score.scale | Should -Be 2
            $score.PSObject.Properties.Match('defaultValue').Count | Should -Be 1 -Because 'null values are kept'
            $parent = $out[1]
            $parent.custom | Should -BeFalse
            $parent.calculated | Should -BeFalse
            @($parent.referenceTo) | Should -Be @('Account')
            $parent.relationshipName | Should -Be 'Parent'
            $out[2].picklistValues[0].value | Should -Be 'Hot'
            $out[2].picklistValues[0].defaultValue | Should -BeFalse
        }

        It 'shows name, label, type and byteLength in the default table view' {
            $out = @(Describe-SalesforceFields -ObjectName 'Account')
            $out[0].PSStandardMembers.DefaultDisplayPropertySet.ReferencedPropertyNames | Should -Be @('name', 'label', 'type', 'byteLength')
        }
    }
}

Describe 'Describe-SalesforceMetadataTypes' {
    InModuleScope 'psfdx-metadata' {
        It 'returns xml names from metadata objects' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"},{"xmlName":"CustomObject"}]}}' }
            $out = Describe-SalesforceMetadataTypes -TargetOrg 'me'
            $out | Should -Be @('ApexClass', 'CustomObject')
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata-types|--target-org|me|--json' }
        }
        It 'returns empty array when no metadata objects' {
            Mock Invoke-Salesforce { '{"status":0,"result":{}}' }
            $out = Describe-SalesforceMetadataTypes
            @($out).Count | Should -Be 0
        }

        It 'returns the complete type objects with -Detailed' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"Report","directoryName":"reports","suffix":"report","inFolder":true,"metaFile":false,"childXmlNames":[]},{"xmlName":"CustomObject","directoryName":"objects","suffix":"object","inFolder":false,"metaFile":false,"childXmlNames":["CustomField","ValidationRule"]}]}}' }
            $out = @(Describe-SalesforceMetadataTypes -Detailed)
            $out.Count | Should -Be 2
            $out[0].inFolder | Should -BeTrue
            $out[0].directoryName | Should -Be 'reports'
            $out[1].inFolder | Should -BeFalse
            @($out[1].childXmlNames) | Should -Be @('CustomField', 'ValidationRule')
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata-types|--json' }
        }

        It 'throws a CLI failure instead of returning an empty list' {
            Mock Invoke-Salesforce { '{"status":1,"name":"NoOrgFound","message":"No authorization information found for nobody."}' }
            { Describe-SalesforceMetadataTypes -TargetOrg nobody } | Should -Throw -ExpectedMessage '*No authorization information found*'
        }

        It 'still lets -Type validation fall back to the built-in list when the org cannot be listed' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":1,"message":"No authorization information found."}' }
            $types = @(Get-SalesforceMetadataTypeValidValues)
            $types | Should -Contain 'ApexClass'
            Clear-SalesforceMetadataTypeCache
        }
    }
}

Describe 'Build-SalesforceQuery' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Describe-SalesforceFields {
                @(
                    [pscustomobject]@{ name = 'Id' },
                    [pscustomobject]@{ name = 'Name' },
                    [pscustomobject]@{ name = 'CreatedDate' },
                    [pscustomobject]@{ name = 'OwnerId' }
                )
            }
        }
        It 'refuses an object name that is not an API name' {
            { Build-SalesforceQuery -ObjectName 'Account WHERE 1=1' } | Should -Throw -ExpectedMessage '*not a valid Salesforce object or field API name*'
        }
        It 'builds a SELECT for all fields' {
            $query = Build-SalesforceQuery -ObjectName 'Account'
            $query | Should -Be 'SELECT Id,Name,CreatedDate,OwnerId FROM Account'
        }
        It 'excludes audit fields when requested' {
            $query = Build-SalesforceQuery -ObjectName 'Account' -ExcludeAuditFields
            $query | Should -Be 'SELECT Id,Name,OwnerId FROM Account'
        }
        It 'excludes name and context fields when requested' {
            $query = Build-SalesforceQuery -ObjectName 'Account' -ExcludeNameFields -ExcludeContextFields
            $query | Should -Be 'SELECT Id,CreatedDate FROM Account'
        }
        It 'returns empty string when no fields are found' {
            Mock Describe-SalesforceFields { $null }
            Build-SalesforceQuery -ObjectName 'Account' | Should -Be ''
        }
        It 'returns empty string rather than invalid SOQL when every field is excluded' {
            Mock Describe-SalesforceFields { @([pscustomobject]@{ name = 'Name' }) }
            Build-SalesforceQuery -ObjectName 'Account' -ExcludeNameFields | Should -Be ''
        }
    }
}

Describe 'Retrieve-SalesforceComponent without -Type' {
    InModuleScope 'psfdx-metadata' {
        It 'throws instead of emitting a dangling --metadata flag' {
            Mock Invoke-Salesforce {}
            { Retrieve-SalesforceComponent -Name 'MyClass' } |
                Should -Throw -ExpectedMessage 'Specify -Type or -SourceDirectory when retrieving a component.'
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
    }
}

Describe 'Metadata type valid-set caching' {
    InModuleScope 'psfdx-metadata' {
        AfterEach { Clear-SalesforceMetadataTypeCache }
        It 'queries the org once and serves later binds from cache' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"}]}}' }

            $first  = Get-SalesforceMetadataTypeValidValues
            $second = Get-SalesforceMetadataTypeValidValues

            $first | Should -Contain 'ApexClass'
            $second | Should -Contain 'ApexClass'
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly
        }
        It 're-queries after the cache is cleared' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"}]}}' }

            Get-SalesforceMetadataTypeValidValues | Out-Null
            Clear-SalesforceMetadataTypeCache
            Get-SalesforceMetadataTypeValidValues | Out-Null

            Assert-MockCalled Invoke-Salesforce -Times 2 -Exactly
        }
        It 'always offers CustomField and ValidationRule' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[]}}' }
            $values = Get-SalesforceMetadataTypeValidValues
            $values | Should -Contain 'CustomField'
            $values | Should -Contain 'ValidationRule'
            $values | Should -Contain 'ApexClass'
        }
        It 'adds the built-in types to the org''s types, because the org never lists child types' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"OrgOnlyType__x"}]}}' }
            $values = Get-SalesforceMetadataTypeValidValues
            $values | Should -Contain 'OrgOnlyType__x'
            $values | Should -Contain 'RecordType'
            $values | Should -Contain 'Bot'
        }
        It 'asks -TargetOrg for its types, not the default org' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"}]}}' }
            Get-SalesforceMetadataTypeValidValues -TargetOrg dev1 | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata-types|--target-org|dev1|--json' }
        }
        It 'caches each org separately' {
            Clear-SalesforceMetadataTypeCache
            Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"}]}}' }
            Get-SalesforceMetadataTypeValidValues -TargetOrg dev1 | Out-Null
            Get-SalesforceMetadataTypeValidValues -TargetOrg DEV1 | Out-Null
            Get-SalesforceMetadataTypeValidValues -TargetOrg dev2 | Out-Null
            Get-SalesforceMetadataTypeValidValues | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 3 -Exactly
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata-types|--json' }
        }
    }
}

Describe 'Built-in metadata type list' {
    InModuleScope 'psfdx-metadata' {
        BeforeAll { $script:builtIn = @(Get-SalesforceMetadataTypesDefault) }
        It 'lists the CLI registry''s top-level types, such as <_>' -ForEach 'ApexClass', 'Bot', 'GenAiPlanner', 'AiAgentDefinition', 'ExperienceBundle', 'Territory2', 'Translations', 'ReportFolder' {
            $script:builtIn | Should -Contain $_
        }
        It 'lists the CLI registry''s child types, such as <_>' -ForEach 'CustomField', 'ValidationRule', 'RecordType', 'ListView', 'WebLink', 'CompactLayout', 'FieldSet', 'CustomLabel', 'WorkflowRule', 'SharingCriteriaRule' {
            $script:builtIn | Should -Contain $_
        }
        It 'leaves out ExperienceContainer, which the CLI registry does not have' {
            $script:builtIn | Should -Not -Contain 'ExperienceContainer'
        }
        It 'has no duplicates or blanks' {
            @($script:builtIn | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count | Should -Be 0
            @($script:builtIn | Sort-Object -Unique).Count | Should -Be $script:builtIn.Count
        }
    }
}

Describe 'Metadata -Type validation and completion' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce {}
            Mock Get-SalesforceMetadataTypeValidValues { @('ApexClass', 'ApexTrigger', 'CustomField') }
        }
        It 'declares -Type without a class-based ValidateSet, so the module loads on Windows PowerShell 5.1' {
            foreach ($name in 'Retrieve-SalesforceComponent', 'Deploy-SalesforceComponent') {
                $attributes = (Get-Command $name).Parameters['Type'].Attributes
                @($attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }).Count | Should -Be 0
                @($attributes | Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }).Count | Should -Be 1
            }
        }
        It 'Retrieve-SalesforceComponent warns about an unknown type and still runs sf with it' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
            Retrieve-SalesforceComponent -Type 'NotAType' -TargetOrg dev1 -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
            "$warned" | Should -BeLike "*Metadata type 'NotAType' is not one of*"
            Assert-MockCalled Get-SalesforceMetadataTypeValidValues -ParameterFilter { $TargetOrg -eq 'dev1' }
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|NotAType|--target-org|dev1|--json' }
        }
        It 'Deploy-SalesforceComponent warns about an unknown type and still runs sf with it' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
            Deploy-SalesforceComponent -Type 'NotAType' -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
            "$warned" | Should -BeLike "*Metadata type 'NotAType' is not one of*"
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -like 'project|deploy|start|--metadata|NotAType|*' }
        }
        It 'does not warn about a known type' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
            Retrieve-SalesforceComponent -Type 'ApexClass' -WarningVariable warned | Out-Null
            @($warned).Count | Should -Be 0
        }
        It 'accepts a known type case-insensitively, as ValidateSet did' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
            Retrieve-SalesforceComponent -Type 'apexclass' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|start|--metadata|apexclass|--json' }
        }
        It 'completes -Type from the valid values' {
            $completions = @(Complete-SalesforceMetadataType 'Retrieve-SalesforceComponent' 'Type' 'Apex' $null @{})
            $completions.CompletionText | Should -Be @('ApexClass', 'ApexTrigger')
        }
    }
}

Describe 'Metadata -Type argument completer' {
    # Runs outside InModuleScope on purpose: PowerShell invokes the completer from the caller's
    # scope, so it must reach the module's private helpers without help from the test.
    BeforeAll {
        Mock Describe-SalesforceMetadataTypes { @() } -ModuleName 'psfdx-metadata'
        & (Get-Module psfdx-metadata) { Clear-SalesforceMetadataTypeCache }
    }
    It 'completes -Type on <_>' -ForEach 'Retrieve-SalesforceComponent', 'Deploy-SalesforceComponent' {
        $completer = (Get-Command $_).Parameters['Type'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }
        $completions = @(& $completer.ScriptBlock $_ 'Type' 'ApexTr' $null @{})
        $completions.CompletionText | Should -Be @('ApexTrigger')
    }
    It 'completes child types such as RecordType' {
        $completer = (Get-Command Retrieve-SalesforceComponent).Parameters['Type'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }
        $completions = @(& $completer.ScriptBlock 'Retrieve-SalesforceComponent' 'Type' 'RecordTy' $null @{})
        $completions.CompletionText | Should -Be @('RecordType')
    }
    It 'completes from the org given by -TargetOrg' {
        & (Get-Module psfdx-metadata) { Clear-SalesforceMetadataTypeCache }
        $completer = (Get-Command Retrieve-SalesforceComponent).Parameters['Type'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }
        & $completer.ScriptBlock 'Retrieve-SalesforceComponent' 'Type' 'Apex' $null @{ TargetOrg = 'dev1' } | Out-Null
        Assert-MockCalled Describe-SalesforceMetadataTypes -ModuleName 'psfdx-metadata' -ParameterFilter { $TargetOrg -eq 'dev1' }
    }
}

# SOQL builder regression coverage (#172): identifiers cannot be quoted, so anything that is not an API name must be refused.
Describe 'Build-SalesforceQuery identifier regression' {
    InModuleScope 'psfdx-metadata' {
        It 'refuses object name <Name> and returns no query' -ForEach @(
            @{ Name = 'injection';  Value = 'Account WHERE 1=1' }
            @{ Name = 'semicolon';  Value = 'Account;DELETE' }
            @{ Name = 'comma';      Value = 'Account,Contact' }
            @{ Name = 'quote';      Value = "Account'" }
            @{ Name = 'backslash';  Value = 'Account\' }
            @{ Name = 'percent';    Value = 'Acc%' }
            @{ Name = 'space';      Value = 'My Object__c' }
            @{ Name = 'unicode';    Value = 'Konto日本' }
            @{ Name = 'dot only';   Value = '.' }
        ) {
            Mock Describe-SalesforceFields { @([pscustomobject]@{ name = 'Id' }) }
            { Build-SalesforceQuery -ObjectName $Value } | Should -Throw -ExpectedMessage '*not a valid Salesforce object or field API name*'
        }

        It 'refuses a field name that is not an API name' {
            Mock Describe-SalesforceFields { @([pscustomobject]@{ name = 'Id' }, [pscustomobject]@{ name = 'Name FROM Secret' }) }
            { Build-SalesforceQuery -ObjectName 'Account' } | Should -Throw -ExpectedMessage '*not a valid Salesforce object or field API name*'
        }

        It 'accepts custom, namespaced and relationship-style API names' {
            Mock Describe-SalesforceFields { @([pscustomobject]@{ name = 'Id' }, [pscustomobject]@{ name = 'My_Field__c' }, [pscustomobject]@{ name = 'ns__Thing__c' }) }
            Build-SalesforceQuery -ObjectName 'ns__Obj__c' | Should -Be 'SELECT Id,My_Field__c,ns__Thing__c FROM ns__Obj__c'
        }

        It 'returns an empty string when the object has no fields' {
            Mock Describe-SalesforceFields { $null }
            Build-SalesforceQuery -ObjectName 'Account' | Should -Be ''
        }
    }
}

Describe 'Deploy and retrieve preview' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            $script:Reply = '{"status":0,"result":{"toDeploy":[{"type":"ApexClass","fullName":"Foo","projectRelativePath":"force-app/Foo.cls"}],"toRetrieve":[],"toDelete":[{"type":"ApexClass","fullName":"Old"}],"conflicts":[{"type":"ApexClass","fullName":"Bar","conflict":true}],"ignored":[{"fullName":"x.txt"}]}}'
            Mock Invoke-Salesforce { $script:Reply }
        }
        It 'builds the exact deploy preview command and returns the lists' {
            $dir = Join-Path $TestDrive 'my classes'; New-Item -ItemType Directory -Path $dir | Out-Null
            $p = Get-SalesforceDeployPreview -SourceDirectory $dir -Metadata 'ApexClass:Foo' -IgnoreConflicts -TargetOrg me
            $expected = "project|deploy|preview|--source-dir|$dir|--metadata|ApexClass:Foo|--ignore-conflicts|--target-org|me|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
            $p.Operation | Should -Be 'Deploy'
            $p.ToDeploy.Count | Should -Be 1
            $p.ToDelete.Count | Should -Be 1
            $p.Conflicts[0].fullName | Should -Be 'Bar'
            $p.Ignored.Count | Should -Be 1
            $p.HasChanges | Should -BeTrue
            $p.HasConflicts | Should -BeTrue
            $p.Summary | Should -Be '1 to deploy, 0 to retrieve, 1 to delete, 1 conflict(s)'
        }
        It 'accepts a manifest and builds the plain command with no options' {
            $m = Join-Path $TestDrive 'package.xml'; Set-Content -Path $m -Value '<Package/>'
            Get-SalesforceDeployPreview -Manifest $m | Out-Null
            $expected = "project|deploy|preview|--manifest|$m|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
            Get-SalesforceDeployPreview | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|preview|--json' }
        }
        It 'rejects missing paths without calling the CLI' {
            { Get-SalesforceDeployPreview -Manifest (Join-Path $TestDrive 'nope.xml') } | Should -Throw -ExpectedMessage '*does not exist*'
            { Get-SalesforceDeployPreview -SourceDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'builds the exact retrieve preview command' {
            $script:Reply = '{"status":0,"result":{"toRetrieve":[{"type":"CustomObject","fullName":"Acme__c"}],"toDeploy":[],"toDelete":[],"conflicts":[],"ignored":[]}}'
            $p = Get-SalesforceRetrievePreview -IgnoreConflicts -TargetOrg me
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|preview|--ignore-conflicts|--target-org|me|--json' }
            $p.Operation | Should -Be 'Retrieve'
            $p.ToRetrieve.Count | Should -Be 1
            $p.HasConflicts | Should -BeFalse
        }
        It 'returns empty lists and a clear summary when there are no changes, including a missing property' {
            $script:Reply = '{"status":0,"result":{"toDeploy":[],"toRetrieve":[],"toDelete":[],"conflicts":[],"ignored":[]}}'
            $p = Get-SalesforceDeployPreview
            $p.HasChanges | Should -BeFalse
            $p.Summary | Should -Be 'No changes'
            @($p.ToDeploy).Count | Should -Be 0
            $script:Reply = '{"status":0,"result":{}}'
            (Get-SalesforceRetrievePreview).Summary | Should -Be 'No changes'
        }
        It 'surfaces CLI errors, adding guidance for orgs without source tracking' {
            $script:Reply = '{"status":1,"name":"NoSourceTracking","message":"This org does not have source tracking enabled."}'
            { Get-SalesforceDeployPreview } | Should -Throw -ExpectedMessage '*source tracking*Deploy-SalesforceMetadata*'
            $script:Reply = '{"status":1,"name":"Other","message":"Something else failed."}'
            { Get-SalesforceRetrievePreview } | Should -Throw -ExpectedMessage 'Something else failed.'
        }
        It 'is exported, has examples, and keeps helpers private' {
            $exports = (Import-PowerShellDataFile -Path (Join-Path (Get-Module -Name psfdx-metadata).ModuleBase 'psfdx-metadata.psd1')).FunctionsToExport
            $exports | Should -Contain 'Get-SalesforceDeployPreview'
            $exports | Should -Contain 'Get-SalesforceRetrievePreview'
            $exports | Should -Not -Contain 'ConvertTo-SalesforcePreviewObject'
            foreach ($n in 'Get-SalesforceDeployPreview', 'Get-SalesforceRetrievePreview') { @((Get-Help $n -Examples).examples.example).Count | Should -BeGreaterThan 0 }
        }
    }
}

Describe 'Security regressions: deployments can be previewed (issue 112)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"ok":true}}' }
            $script:manifest = Join-Path $TestDrive 'package.xml'
            Set-Content -Path $script:manifest -Value '<Package/>'
        }
        It 'deploys nothing under -WhatIf from a manifest, a directory or a component' {
            Deploy-SalesforceMetadata -Manifest $script:manifest -WhatIf | Out-Null
            Deploy-SalesforceComponent -SourceDirectory $TestDrive -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'still deploys when not previewing, without a prompt' {
            Deploy-SalesforceMetadata -Manifest $script:manifest | Out-Null
            Deploy-SalesforceComponent -SourceDirectory $TestDrive | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 2 -Exactly
        }
        It 'runs a validation-only deployment (-DryRun) even under -WhatIf, because it changes nothing' {
            Deploy-SalesforceComponent -SourceDirectory $TestDrive -DryRun -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Arguments -contains '--dry-run' }
        }
    }
}

Describe 'sf project parity: new flags on existing cmdlets (issue 244)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Invoke-Salesforce { '{"status":0,"result":{"ok":true}}' }
            $script:manifest = Join-Path $TestDrive 'package.xml'
            Set-Content -Path $script:manifest -Value '<Package/>'
            $script:pre = Join-Path $TestDrive 'destructiveChangesPre.xml'
            Set-Content -Path $script:pre -Value '<Package/>'
        }
        It 'Deploy-SalesforceMetadata passes destructive changes, async and result flags' {
            Deploy-SalesforceMetadata -Manifest $script:manifest -PreDestructiveChanges $script:pre -PurgeOnDelete -Async -CoverageFormatters json, lcovonly -Junit -ResultsDirectory 'out dir' | Out-Null
            $expected = "project|deploy|start|--manifest|$($script:manifest)|--pre-destructive-changes|$($script:pre)|--purge-on-delete|--async|--coverage-formatters|json|--coverage-formatters|lcovonly|--junit|--results-dir|out dir|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
        It 'Deploy-SalesforceMetadata refuses -PurgeOnDelete without a destructive changes file, and a missing file' {
            { Deploy-SalesforceMetadata -Manifest $script:manifest -PurgeOnDelete } | Should -Throw -ExpectedMessage '-PurgeOnDelete needs*'
            { Deploy-SalesforceMetadata -Manifest $script:manifest -PostDestructiveChanges (Join-Path $TestDrive 'nope.xml') } | Should -Throw -ExpectedMessage '*does not exist.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'Deploy-SalesforceMetadata rejects an unknown coverage formatter' {
            { Deploy-SalesforceMetadata -Manifest $script:manifest -CoverageFormatters bogus } | Should -Throw
        }
        It 'Deploy-SalesforceComponent passes RunRelevantTests, async and result flags' {
            Deploy-SalesforceComponent -Type ApexClass -Name Foo -TestLevel RelevantTests -Async -Junit -ResultsDirectory res | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|start|--metadata|ApexClass:Foo|--test-level|RunRelevantTests|--async|--junit|--results-dir|res|--json' }
        }
        It 'Deploy-SalesforceComponent refuses -Async with -Wait' {
            { Deploy-SalesforceComponent -Type ApexClass -Name Foo -Async -Wait 5 } | Should -Throw -ExpectedMessage 'Specify only one of -Wait or -Async.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'Test-SalesforceDeploy accepts -Metadata with destructive changes and result flags' {
            Test-SalesforceDeploy -Metadata ApexClass:A, ApexClass:B -PostDestructiveChanges $script:pre -CoverageFormatters clover -Junit -ResultsDirectory r | Out-Null
            $expected = "project|deploy|validate|--metadata|ApexClass:A|--metadata|ApexClass:B|--post-destructive-changes|$($script:pre)|--coverage-formatters|clover|--junit|--results-dir|r|--test-level|RunLocalTests|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
        It 'Get-SalesforceDeployStatus and Resume-SalesforceDeploy pass the result flags' {
            Get-SalesforceDeployStatus -UseMostRecent -CoverageFormatters text -Junit -ResultsDirectory r | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--use-most-recent|--coverage-formatters|text|--junit|--results-dir|r|--json' }
            Resume-SalesforceDeploy -JobId 0Af000000000001AAA -CoverageFormatters none -ResultsDirectory r | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|resume|--job-id|0Af000000000001AAA|--coverage-formatters|none|--results-dir|r|--json' }
        }
        It 'the previews pass --concise' {
            Mock Get-SalesforcePreviewResult { 'ok' }
            Get-SalesforceDeployPreview -ConciseResults -TargetOrg me | Out-Null
            Get-SalesforceRetrievePreview -ConciseResults | Out-Null
            Assert-MockCalled Get-SalesforcePreviewResult -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|preview|--concise|--target-org|me|--json' }
            Assert-MockCalled Get-SalesforcePreviewResult -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|retrieve|preview|--concise|--json' }
        }
        It 'Retrieve-SalesforceComponent retrieves from -SourceDirectory with root types, without -Type' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"done":true,"status":"Succeeded","success":true,"files":[]}}' }
            Mock Find-SalesforceProjectFile { 'C:/project/sfdx-project.json' }
            Retrieve-SalesforceComponent -SourceDirectory $TestDrive -RootTypeWithDependencies Bot, AiAgentDefinitionVersion | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "project|retrieve|start|--source-dir|$TestDrive|--root-type-with-dependencies|Bot|--root-type-with-dependencies|AiAgentDefinitionVersion|--json" }
            { Retrieve-SalesforceComponent } | Should -Throw -ExpectedMessage 'Specify -Type or -SourceDirectory when retrieving a component.'
            { Retrieve-SalesforceComponent -SourceDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist.'
        }
        It 'Retrieve-SalesforceMetadata passes --single-package and --zip-file-name' {
            Retrieve-SalesforceMetadata -Manifest $script:manifest -OutputDirectory $TestDrive -SinglePackage -ZipFileName pkg.zip | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "project|retrieve|start|--manifest|$($script:manifest)|--target-metadata-dir|$TestDrive|--single-package|--zip-file-name|pkg.zip" }
        }
    }
}

Describe 'sf project parity: manifest, conversion and ignored files (issue 244)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":["a.cls","b.cls"]}' }
            $script:src = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'src dir') -Force
            $script:manifest = Join-Path $TestDrive 'package.xml'
            Set-Content -Path $script:manifest -Value '<Package/>'
        }
        It 'New-SalesforceManifest passes every flag' {
            New-SalesforceManifest -Metadata ApexClass:A -ExcludedMetadata Report -SourceDirectory $script:src.FullName -FromOrg dev -IncludePackages managed, unlocked -Name pkg -OutputDirectory $TestDrive -Type destroy | Out-Null
            $expected = "project|generate|manifest|--metadata|ApexClass:A|--excluded-metadata|Report|--source-dir|$($script:src.FullName)|--from-org|dev|--include-packages|managed|--include-packages|unlocked|--name|pkg|--output-dir|$TestDrive|--type|destroy|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
        It 'New-SalesforceManifest rejects a bad type and a missing folder' {
            { New-SalesforceManifest -Type bogus } | Should -Throw
            { New-SalesforceManifest -OutputDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'ConvertTo-SalesforceSourceFormat runs sf project convert mdapi' {
            ConvertTo-SalesforceSourceFormat -RootDirectory $script:src.FullName -OutputDirectory out -Manifest $script:manifest -Metadata ApexClass:A -MetadataDirectory d1, d2 | Out-Null
            $expected = "project|convert|mdapi|--root-dir|$($script:src.FullName)|--output-dir|out|--manifest|$($script:manifest)|--metadata|ApexClass:A|--metadata-dir|d1|--metadata-dir|d2|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
            { ConvertTo-SalesforceSourceFormat -RootDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist.'
        }
        It 'ConvertTo-SalesforceMetadataApiFormat runs sf project convert source' {
            ConvertTo-SalesforceMetadataApiFormat -RootDirectory $script:src.FullName -SourceDirectory $script:src.FullName -OutputDirectory out -Manifest $script:manifest -Metadata ApexClass:A -PackageName pkg | Out-Null
            $expected = "project|convert|source|--root-dir|$($script:src.FullName)|--source-dir|$($script:src.FullName)|--output-dir|out|--manifest|$($script:manifest)|--metadata|ApexClass:A|--package-name|pkg|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
        It 'Enable-SalesforceSourceBehavior previews with -WhatIf but still runs -DryRun' {
            Enable-SalesforceSourceBehavior -Behavior decomposeWorkflowBeta -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            Enable-SalesforceSourceBehavior -Behavior decomposeWorkflowBeta -DryRun -PreserveTempDirectory -TargetOrg me -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|convert|source-behavior|--behavior|decomposeWorkflowBeta|--dry-run|--preserve-temp-dir|--target-org|me|--json' }
            Enable-SalesforceSourceBehavior -Behavior decomposePermissionSetBeta2 -Confirm:$false | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|convert|source-behavior|--behavior|decomposePermissionSetBeta2|--json' }
            { Enable-SalesforceSourceBehavior -Behavior nope } | Should -Throw
        }
        It 'Get-SalesforceIgnoredFiles returns the ignored paths' {
            $files = @(Get-SalesforceIgnoredFiles -SourceDirectory $script:src.FullName)
            $files.Count | Should -Be 2
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "project|list|ignored|--source-dir|$($script:src.FullName)|--json" }
            Get-SalesforceIgnoredFiles | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|list|ignored|--json' }
        }
    }
}

Describe 'sf project parity: delete source and source tracking (issue 244)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"ok":true}}' }
            $script:cls = Join-Path $TestDrive 'Old Helper.cls'
            Set-Content -Path $script:cls -Value 'public class OldHelper {}'
        }
        It 'Remove-SalesforceSource deletes nothing under -WhatIf' {
            Remove-SalesforceSource -Metadata ApexClass:Old -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'Remove-SalesforceSource passes every flag and never lets the CLI prompt' {
            Remove-SalesforceSource -SourceDirectory $script:cls -Metadata ApexClass:Old -ForceOverwrite -TrackSource -TestLevel SpecificTests -Tests T1, T2 -Wait 5 -DetailedResults -NoPrompt -TargetOrg me | Out-Null
            $expected = "project|delete|source|--source-dir|$($script:cls)|--metadata|ApexClass:Old|--force-overwrite|--track-source|--test-level|RunSpecifiedTests|--tests|T1|--tests|T2|--wait|5|--verbose|--no-prompt|--target-org|me|--json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq $expected }
        }
        It 'Remove-SalesforceSource -CheckOnly runs without confirmation even under -WhatIf' {
            Remove-SalesforceSource -Metadata ApexClass:Old -CheckOnly -TestLevel RelevantTests -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|delete|source|--metadata|ApexClass:Old|--check-only|--test-level|RunRelevantTests|--no-prompt|--json' }
        }
        It 'Remove-SalesforceSource validates its input' {
            { Remove-SalesforceSource } | Should -Throw -ExpectedMessage 'Specify -SourceDirectory or -Metadata.'
            { Remove-SalesforceSource -SourceDirectory (Join-Path $TestDrive 'nope') -Confirm:$false } | Should -Throw -ExpectedMessage '*does not exist.'
            { Remove-SalesforceSource -Metadata ApexClass:Old -Tests T1 -Confirm:$false } | Should -Throw -ExpectedMessage '-Tests needs -TestLevel SpecificTests.'
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
        }
        It 'Remove-SalesforceSourceTracking and Reset-SalesforceSourceTracking preview with -WhatIf and run with --no-prompt' {
            Remove-SalesforceSourceTracking -TargetOrg me -WhatIf | Out-Null
            Reset-SalesforceSourceTracking -Revision 0 -TargetOrg me -WhatIf | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            Remove-SalesforceSourceTracking -TargetOrg me -NoPrompt | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|delete|tracking|--no-prompt|--target-org|me|--json' }
            Reset-SalesforceSourceTracking -Revision 12 -TargetOrg me -NoPrompt | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|reset|tracking|--revision|12|--no-prompt|--target-org|me|--json' }
            Reset-SalesforceSourceTracking -NoPrompt | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'project|reset|tracking|--no-prompt|--json' }
        }
        It 'Reset-SalesforceSourceTracking rejects a negative revision' {
            { Reset-SalesforceSourceTracking -Revision -1 -NoPrompt } | Should -Throw
        }
        It 'surfaces a CLI error as an exception' {
            Mock Invoke-Salesforce { '{"status":1,"name":"NoSourceTracking","message":"This org does not use source tracking."}' }
            { Remove-SalesforceSourceTracking -NoPrompt } | Should -Throw -ExpectedMessage '*source tracking*'
        }
    }
}

Describe 'psfdx-metadata exports the sf project parity cmdlets (issue 244)' {
    It 'exports the new cmdlets and keeps the helpers private' {
        $exports = (Get-Module psfdx-metadata).ExportedFunctions.Keys
        foreach ($n in 'New-SalesforceManifest', 'ConvertTo-SalesforceSourceFormat', 'ConvertTo-SalesforceMetadataApiFormat', 'Enable-SalesforceSourceBehavior', 'Get-SalesforceIgnoredFiles', 'Remove-SalesforceSource', 'Remove-SalesforceSourceTracking', 'Reset-SalesforceSourceTracking') {
            $exports | Should -Contain $n
        }
        foreach ($n in 'Get-SalesforceDeployReportArguments', 'Get-SalesforceDestructiveChangeArguments') {
            $exports | Should -Not -Contain $n
        }
    }
}

Describe 'psfdx-metadata sf org parity (issue 248)' {
    InModuleScope 'psfdx-metadata' {
        Context 'Describe-SalesforceMetadataTypes -OutputFile' {
            It 'passes --output-file and still returns the type names' {
                Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[{"xmlName":"ApexClass"},{"xmlName":"CustomObject"}]}}' }
                $file = Join-Path $TestDrive 'types.json'
                $types = @(Describe-SalesforceMetadataTypes -OutputFile $file -TargetOrg dev1)
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "org|list|metadata-types|--target-org|dev1|--output-file|$file|--json" }
                $types | Should -Be @('ApexClass', 'CustomObject')
            }
            It 'stops before running sf when the output folder does not exist' {
                Mock Invoke-Salesforce { '{"status":0,"result":{"metadataObjects":[]}}' }
                { Describe-SalesforceMetadataTypes -OutputFile (Join-Path $TestDrive 'nope/types.json') } | Should -Throw -ExpectedMessage '*does not exist*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'Get-SalesforceMetadataComponents' {
            BeforeEach {
                Clear-SalesforceMetadataTypeCache
                Mock Describe-SalesforceMetadataTypes { @() }
                Mock Invoke-Salesforce { '{"status":0,"result":[{"fullName":"AccountService","type":"ApexClass","fileName":"classes/AccountService.cls","lastModifiedDate":"2026-11-01T10:00:00.000Z"},{"fullName":"OrderService","type":"ApexClass","fileName":"classes/OrderService.cls","lastModifiedDate":"2026-11-02T10:00:00.000Z"}]}' }
            }
            It 'builds the command and returns one object per component' {
                $components = @(Get-SalesforceMetadataComponents -MetadataType ApexClass -TargetOrg dev1)
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata|--metadata-type|ApexClass|--target-org|dev1|--json' }
                $components.Count | Should -Be 2
                $components[1].fullName | Should -Be 'OrderService'
            }
            It 'passes -Folder and -OutputFile' {
                $file = Join-Path $TestDrive 'components.json'
                Get-SalesforceMetadataComponents -MetadataType Report -Folder 'Sales Reports' -OutputFile $file | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "org|list|metadata|--metadata-type|Report|--folder|Sales Reports|--output-file|$file|--json" }
            }
            It 'lists a child type such as RecordType without a warning' {
                Get-SalesforceMetadataComponents -MetadataType RecordType -TargetOrg dev1 -WarningVariable warned | Out-Null
                @($warned).Count | Should -Be 0
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata|--metadata-type|RecordType|--target-org|dev1|--json' }
            }
            It 'warns about an unknown metadata type but still runs sf' {
                Get-SalesforceMetadataComponents -MetadataType NotAType -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
                "$warned" | Should -BeLike "*Metadata type 'NotAType' is not one of*"
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'org|list|metadata|--metadata-type|NotAType|--json' }
            }
            It 'rejects a missing output folder before running sf' {
                { Get-SalesforceMetadataComponents -MetadataType ApexClass -OutputFile (Join-Path $TestDrive 'nope/out.json') } | Should -Throw -ExpectedMessage '*does not exist*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'returns nothing when the org has no components of the type' {
                Mock Invoke-Salesforce { '{"status":0,"result":[]}' }
                @(Get-SalesforceMetadataComponents -MetadataType ApexClass).Count | Should -Be 0
            }
            It 'reports a CLI failure' {
                Mock Invoke-Salesforce { '{"status":1,"message":"Folder is required for Report."}' }
                { Get-SalesforceMetadataComponents -MetadataType Report } | Should -Throw -ExpectedMessage '*Folder is required*'
            }
            It 'is exported' {
                (Get-Module psfdx-metadata).ExportedFunctions.Keys | Should -Contain 'Get-SalesforceMetadataComponents'
            }
        }
    }
}

Describe 'psfdx-metadata custom metadata type generators (issue 251)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"typename":"Cfg","label":"Cfg"},"warnings":[]}' }
        }

        Context 'New-SalesforceCustomMetadataType' {
            It 'passes every option and returns the result object' {
                $t = New-SalesforceCustomMetadataType -TypeName Feature_Flag -Label 'Feature Flag' -PluralLabel 'Feature Flags' -Visibility Protected -OutputDirectory 'force-app/main/default/objects'
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|object|--type-name|Feature_Flag|--label|Feature Flag|--plural-label|Feature Flags|--visibility|Protected|--output-directory|force-app/main/default/objects|--json' }
                $t.typename | Should -Be 'Cfg'
            }
            It 'needs only the type name' {
                New-SalesforceCustomMetadataType -TypeName Cfg | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|object|--type-name|Cfg|--json' }
            }
            It 'rejects a name that is not an API name, a bad visibility, and a trailing line break' {
                foreach ($bad in 'My Type', 'Type;calc', '1Type', "Type`n", '') { { New-SalesforceCustomMetadataType -TypeName $bad } | Should -Throw }
                { New-SalesforceCustomMetadataType -TypeName Cfg -Visibility Hidden } | Should -Throw
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'throws the CLI message, for example outside a project' {
                Mock Invoke-Salesforce { '{"status":1,"name":"RequiresProjectError","message":"This command is required to run from within a Salesforce project directory."}' }
                { New-SalesforceCustomMetadataType -TypeName Cfg } | Should -Throw -ExpectedMessage '*Salesforce project directory*'
            }
        }

        Context 'New-SalesforceCustomMetadataField' {
            It 'passes each picklist value as its own flag' {
                New-SalesforceCustomMetadataField -Name Mode -Type Picklist -PicklistValues 'On', 'Off', 'Auto mode' -Label 'Mode' -OutputDirectory 'objects/Cfg__mdt' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|field|--name|Mode|--type|Picklist|--label|Mode|--picklist-values|On|--picklist-values|Off|--picklist-values|Auto mode|--output-directory|objects/Cfg__mdt|--json' }
            }
            It 'passes decimal places for a number field, including zero' {
                New-SalesforceCustomMetadataField -Name Threshold -Type Number -DecimalPlaces 0 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|field|--name|Threshold|--type|Number|--decimal-places|0|--json' }
            }
            It 'accepts every documented field type and rejects others' {
                foreach ($type in 'Checkbox', 'Date', 'DateTime', 'Email', 'Number', 'Percent', 'Phone', 'Text', 'TextArea', 'LongTextArea', 'Url') {
                    { New-SalesforceCustomMetadataField -Name F -Type $type } | Should -Not -Throw
                }
                { New-SalesforceCustomMetadataField -Name F -Type Currency } | Should -Throw
            }
            It 'sends the type and visibility spelled as the CLI lists them, whatever case was typed' {
                New-SalesforceCustomMetadataField -Name Mode -Type picklist -PicklistValues A | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|field|--name|Mode|--type|Picklist|--picklist-values|A|--json' }
                New-SalesforceCustomMetadataField -Name Body -Type longtextarea | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|field|--name|Body|--type|LongTextArea|--json' }
                New-SalesforceCustomMetadataType -TypeName Cfg -Visibility packageprotected | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|object|--type-name|Cfg|--visibility|PackageProtected|--json' }
                New-SalesforceCustomMetadataTypeFromOrg -DevName X -SObject Y__c -Visibility PROTECTED | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|fromorg|--dev-name|X|--sobject|Y__c|--visibility|Protected|--json' }
            }
            It 'checks the combinations before running sf' {
                Mock Invoke-Salesforce { throw 'must not run' }
                { New-SalesforceCustomMetadataField -Name F -Type Picklist } | Should -Throw -ExpectedMessage '*needs -PicklistValues*'
                { New-SalesforceCustomMetadataField -Name F -Type Text -PicklistValues A } | Should -Throw -ExpectedMessage '*only for a Picklist*'
                { New-SalesforceCustomMetadataField -Name F -Type Text -DecimalPlaces 2 } | Should -Throw -ExpectedMessage '*Number or Percent*'
                { New-SalesforceCustomMetadataField -Name 'bad name' -Type Text } | Should -Throw
            }
        }

        Context 'New-SalesforceCustomMetadataRecord' {
            It 'passes the field values as Field=Value after the flags, with the invariant culture' {
                $old = [System.Threading.Thread]::CurrentThread.CurrentCulture
                try {
                    [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
                    New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName Checkout -Label 'Check out' -Protected -Values ([ordered]@{ Mode__c = 'On mode'; Threshold__c = 2.5 }) | Out-Null
                } finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $old }
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|record|--type-name|Cfg__mdt|--record-name|Checkout|--label|Check out|--protected|true|Mode__c=On mode|Threshold__c=2.5|--json' }
            }
            It 'leaves --protected out by default and works without values' {
                New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R1 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|record|--type-name|Cfg__mdt|--record-name|R1|--json' }
            }
            It 'passes the input and output folders, and checks the input folder exists' {
                $in = Join-Path $TestDrive 'objects'; New-Item -ItemType Directory -Path $in | Out-Null
                New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R1 -InputDirectory $in -OutputDirectory 'out dir' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "cmdt|generate|record|--type-name|Cfg__mdt|--record-name|R1|--input-directory|$in|--output-directory|out dir|--json" }
                { New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R1 -InputDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
            }
            It 'refuses an unsafe field name or value before running sf' {
                Mock Invoke-Salesforce { throw 'must not run' }
                { New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values @{ 'Bad Field' = 'x' } } | Should -Throw -ExpectedMessage '*not a valid field name*'
                { New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values @{ '--json' = 'x' } } | Should -Throw -ExpectedMessage '*not a valid field name*'
                { New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values @{ A__c = 'say "hi"' } } | Should -Throw -ExpectedMessage '*double quote*'
                { New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values @{ A__c = "a`nb" } } | Should -Throw -ExpectedMessage '*line break*'
            }
            It 'writes a boolean value as true or false, which is what a Checkbox field needs' {
                New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values ([ordered]@{ On__c = $true; Off__c = $false }) | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|record|--type-name|Cfg__mdt|--record-name|R|On__c=true|Off__c=false|--json' }
            }
            It 'does not treat a value that looks like a flag as one' {
                New-SalesforceCustomMetadataRecord -TypeName Cfg__mdt -RecordName R -Values @{ A__c = '--json' } | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|record|--type-name|Cfg__mdt|--record-name|R|A__c=--json|--json' }
            }
        }

        Context 'New-SalesforceCustomMetadataRecordsFromCsv' {
            BeforeEach {
                $script:csv = Join-Path $TestDrive 'my flags.csv'
                Set-Content -LiteralPath $script:csv -Value "Name,Mode__c`nA,On`nB,Off"
                Mock Invoke-Salesforce { '{"status":0,"result":[{"typename":"Cfg","recordname":"A","label":"A"},{"typename":"Cfg","recordname":"B","label":"B"}]}' }
            }
            It 'returns one object per record' {
                $records = @(New-SalesforceCustomMetadataRecordsFromCsv -Csv $script:csv -TypeName Cfg -NameColumn Key -OutputDirectory 'out')
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq "cmdt|generate|records|--csv|$($script:csv)|--type-name|Cfg|--name-column|Key|--output-directory|out|--json" }
                $records.Count | Should -Be 2
                $records[1].recordname | Should -Be 'B'
            }
            It 'checks the CSV and the input folder before running sf' {
                { New-SalesforceCustomMetadataRecordsFromCsv -Csv (Join-Path $TestDrive 'missing.csv') -TypeName Cfg } | Should -Throw -ExpectedMessage '*does not exist*'
                { New-SalesforceCustomMetadataRecordsFromCsv -Csv $script:csv -TypeName Cfg -InputDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
        }

        Context 'New-SalesforceCustomMetadataTypeFromOrg' {
            It 'passes every option and reads the org' {
                New-SalesforceCustomMetadataTypeFromOrg -DevName App_Config -SObject App_Config__c -Label 'App Config' -PluralLabel 'App Configs' -Visibility PackageProtected -IgnoreUnsupported -TypeOutputDirectory 'types' -RecordsOutputDirectory 'records' -TargetOrg dev1 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|fromorg|--dev-name|App_Config|--sobject|App_Config__c|--label|App Config|--plural-label|App Configs|--visibility|PackageProtected|--ignore-unsupported|--type-output-directory|types|--records-output-dir|records|--target-org|dev1|--json' }
            }
            It 'needs only the names, and rejects a bad object name' {
                New-SalesforceCustomMetadataTypeFromOrg -DevName X -SObject Y__c | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -eq 'cmdt|generate|fromorg|--dev-name|X|--sobject|Y__c|--json' }
                { New-SalesforceCustomMetadataTypeFromOrg -DevName X -SObject 'Y; drop' } | Should -Throw
            }
            It 'throws the CLI message when the object does not exist' {
                Mock Invoke-Salesforce { '{"status":1,"message":"sObject type ''Nope__c'' is not supported."}' }
                { New-SalesforceCustomMetadataTypeFromOrg -DevName X -SObject Nope__c } | Should -Throw -ExpectedMessage '*not supported*'
            }
        }

        It 'exports the five generators' {
            $exports = (Get-Module psfdx-metadata).ExportedFunctions.Keys
            foreach ($n in 'New-SalesforceCustomMetadataType', 'New-SalesforceCustomMetadataField', 'New-SalesforceCustomMetadataRecord', 'New-SalesforceCustomMetadataRecordsFromCsv', 'New-SalesforceCustomMetadataTypeFromOrg') { $exports | Should -Contain $n }
        }
    }
}

Describe 'psfdx-metadata schema generators (issue 252)' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce { '{"status":0,"result":{"tab":{"customObject":true,"motif":"Custom1: Heart"},"path":"force-app/main/default/tabs/Invoice__c.tab-meta.xml"}}' }
            Mock Assert-SalesforceInteractiveSession { }
        }

        Context 'the interactive generators' {
            It 'New-SalesforceCustomObject runs interactively, without --json, and passes the switch' {
                New-SalesforceCustomObject -Label 'My Object' -UseDefaultFeatures | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Interactive -and (($Arguments -join '|') -eq 'schema|generate|sobject|--label|My Object|--use-default-features') }
            }
            It 'New-SalesforceCustomObject needs only the label' {
                New-SalesforceCustomObject -Label 'Invoice' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Interactive -and (($Arguments -join '|') -eq 'schema|generate|sobject|--label|Invoice') }
            }
            It 'New-SalesforceCustomField passes an object folder that exists' {
                $dir = Join-Path $TestDrive 'objects/Invoice__c'; New-Item -ItemType Directory -Path $dir -Force | Out-Null
                New-SalesforceCustomField -Label 'Invoice Total' -ObjectDirectory $dir | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Interactive -and (($Arguments -join '|') -eq "schema|generate|field|--label|Invoice Total|--object|$dir") }
            }
            It 'New-SalesforceCustomField leaves --object out so the command asks for the object' {
                New-SalesforceCustomField -Label 'Total' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Interactive -and (($Arguments -join '|') -eq 'schema|generate|field|--label|Total') }
            }
            It 'New-SalesforceCustomField checks the object folder before asking anything' {
                { New-SalesforceCustomField -Label 'Total' -ObjectDirectory (Join-Path $TestDrive 'nope') } | Should -Throw -ExpectedMessage '*does not exist*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
                Assert-MockCalled Assert-SalesforceInteractiveSession -Times 0 -Exactly
            }
            It 'New-SalesforcePlatformEvent runs interactively' {
                New-SalesforcePlatformEvent -Label 'Order Shipped' | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { $Interactive -and (($Arguments -join '|') -eq 'schema|generate|platformevent|--label|Order Shipped') }
            }
            It 'they return nothing, so the files are the result' {
                Mock Invoke-Salesforce { }
                @(New-SalesforceCustomObject -Label 'X').Count | Should -Be 0
                @(New-SalesforcePlatformEvent -Label 'X').Count | Should -Be 0
            }
            It 'they refuse an empty label before running sf' {
                foreach ($bad in '', $null) {
                    { New-SalesforceCustomObject -Label $bad } | Should -Throw
                    { New-SalesforceCustomField -Label $bad } | Should -Throw
                    { New-SalesforcePlatformEvent -Label $bad } | Should -Throw
                }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'they check that a terminal is available first' {
                New-SalesforceCustomObject -Label 'X' | Out-Null
                New-SalesforceCustomField -Label 'X' | Out-Null
                New-SalesforcePlatformEvent -Label 'X' | Out-Null
                Assert-MockCalled Assert-SalesforceInteractiveSession -Times 1 -Exactly -ParameterFilter { $Command -eq 'sf schema generate sobject' }
                Assert-MockCalled Assert-SalesforceInteractiveSession -Times 1 -Exactly -ParameterFilter { $Command -eq 'sf schema generate field' }
                Assert-MockCalled Assert-SalesforceInteractiveSession -Times 1 -Exactly -ParameterFilter { $Command -eq 'sf schema generate platformevent' }
            }
            It 'a failing CLI makes the cmdlet throw' {
                Mock Invoke-Salesforce { throw 'Salesforce CLI exited with code 1.' }
                { New-SalesforcePlatformEvent -Label 'X' } | Should -Throw -ExpectedMessage '*exited with code 1*'
            }
        }

        Context 'New-SalesforceCustomTab' {
            BeforeEach {
                $script:tabs = Join-Path $TestDrive 'force-app/main/default/tabs'
                New-Item -ItemType Directory -Path $script:tabs -Force | Out-Null
            }
            It 'builds the command, uses icon 1 by default and returns the result' {
                $r = New-SalesforceCustomTab -ObjectName Invoice__c -Directory $script:tabs
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { -not $Interactive -and (($Arguments -join '|') -eq "schema|generate|tab|--object|Invoice__c|--directory|$($script:tabs)|--icon|1|--json") }
                $r.path | Should -BeLike '*Invoice__c.tab-meta.xml'
            }
            It 'passes the icon, including the limits 1 and 100' {
                New-SalesforceCustomTab -ObjectName Order__c -Directory $script:tabs -Icon 54 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 1 -Exactly -ParameterFilter { ($Arguments -join '|') -like '*|--icon|54|--json' }
                New-SalesforceCustomTab -ObjectName Order__c -Directory $script:tabs -Icon 1 | Out-Null
                New-SalesforceCustomTab -ObjectName Order__c -Directory $script:tabs -Icon 100 | Out-Null
                Assert-MockCalled Invoke-Salesforce -Times 2 -Exactly -ParameterFilter { ($Arguments -join '|') -like '*|--icon|1|--json' -or ($Arguments -join '|') -like '*|--icon|100|--json' }
            }
            It 'rejects an icon outside 1 to 100 and a bad object name' {
                foreach ($icon in 0, 101, -5) { { New-SalesforceCustomTab -ObjectName Order__c -Directory $script:tabs -Icon $icon } | Should -Throw }
                foreach ($name in 'bad name', 'Order__c;calc', "Order__c`n", '1Order') { { New-SalesforceCustomTab -ObjectName $name -Directory $script:tabs } | Should -Throw }
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'says so clearly when the tabs folder does not exist, instead of the CLI''s ENOENT' {
                { New-SalesforceCustomTab -ObjectName Order__c -Directory (Join-Path $TestDrive 'no tabs here') } | Should -Throw -ExpectedMessage '*does not exist. Create it first*'
                Assert-MockCalled Invoke-Salesforce -Times 0 -Exactly
            }
            It 'throws the CLI message' {
                Mock Invoke-Salesforce { '{"status":1,"message":"RequiresProjectError: run it from a project."}' }
                { New-SalesforceCustomTab -ObjectName Order__c -Directory $script:tabs } | Should -Throw -ExpectedMessage '*RequiresProjectError*'
            }
        }

        It 'exports the four generators and keeps the helper private' {
            $exports = (Get-Module psfdx-metadata).ExportedFunctions.Keys
            foreach ($n in 'New-SalesforceCustomObject', 'New-SalesforceCustomField', 'New-SalesforcePlatformEvent', 'New-SalesforceCustomTab') { $exports | Should -Contain $n }
            $exports | Should -Not -Contain 'Assert-SalesforceInteractiveSession'
        }
    }
}

Describe 'Assert-SalesforceInteractiveSession (issue 252)' {
    InModuleScope 'psfdx-metadata' {
        It 'refuses to run where input or output is redirected, as in CI and in scripts' -Skip:(-not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected)) {
            { Assert-SalesforceInteractiveSession -Command 'sf schema generate sobject' } | Should -Throw -ExpectedMessage '*needs a terminal*'
        }
        It 'names the command it was asked about' -Skip:(-not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected)) {
            { Assert-SalesforceInteractiveSession -Command 'sf schema generate field' } | Should -Throw -ExpectedMessage 'sf schema generate field asks questions*'
        }
    }
}

Describe 'Get-SalesforceFieldInventory' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Describe-SalesforceObject {
                if ($Name -eq 'Account') {
                    [pscustomobject]@{ fields = @(
                        [pscustomobject]@{ name = 'Name'; label = 'Account Name'; type = 'string'; length = 255; custom = $false; nillable = $false; referenceTo = @(); calculated = $false; unique = $false; externalId = $false; createable = $true; updateable = $true; defaultedOnCreate = $false },
                        [pscustomobject]@{ name = 'acme__Score__c'; label = 'Score'; type = 'double'; precision = 18; scale = 2; custom = $true; nillable = $true; referenceTo = @(); calculated = $true; calculatedFormula = 'Amount__c * 2' },
                        [pscustomobject]@{ name = 'Partner__c'; label = 'Partner'; type = 'reference'; custom = $true; nillable = $true; referenceTo = @('Account', 'Contact'); relationshipName = 'Partner__r'; calculated = $false }
                    ) }
                } else {
                    [pscustomobject]@{ fields = @([pscustomobject]@{ name = 'LastName'; type = 'string'; custom = $false; nillable = $false }) }
                }
            }
        }

        It 'returns flat rows with the describe values, sorted by object and field' {
            $rows = @(Get-SalesforceFieldInventory -ObjectName 'Contact', 'Account' -TargetOrg 'me')
            (($rows | ForEach-Object { $_.ObjectName + '.' + $_.Name }) -join ',') | Should -Be 'Account.acme__Score__c,Account.Name,Account.Partner__c,Contact.LastName'
            $score = $rows[0]
            $score.Custom | Should -BeTrue
            $score.Calculated | Should -BeTrue
            $score.Formula | Should -Be 'Amount__c * 2'
            $score.NamespacePrefix | Should -Be 'acme'
            $score.Precision | Should -Be 18
            $partner = $rows | Where-Object Name -eq 'Partner__c'
            $partner.ReferenceTo | Should -Be @('Account', 'Contact')
            $partner.RelationshipName | Should -Be 'Partner__r'
            $partner.NamespacePrefix | Should -BeNullOrEmpty -Because 'a local custom field has no namespace'
            ($rows | Where-Object Name -eq 'Name').Nillable | Should -BeFalse
            Assert-MockCalled Describe-SalesforceObject -Times 1 -ParameterFilter { $Name -eq 'Account' -and $TargetOrg -eq 'me' }
        }

        It 'leaves values the describe does not include empty instead of guessing, and ReferenceTo is always an array' {
            $last = Get-SalesforceFieldInventory -ObjectName 'Contact'
            $last.Length | Should -BeNullOrEmpty
            $last.Calculated | Should -BeNullOrEmpty
            $last.Createable | Should -BeNullOrEmpty
            ($last.ReferenceTo -is [array]) | Should -BeTrue
            @($last.ReferenceTo).Count | Should -Be 0
        }

        It 'keeps only custom fields with -CustomOnly' {
            (@(Get-SalesforceFieldInventory -ObjectName 'Account' -CustomOnly).Name -join ',') | Should -Be 'acme__Score__c,Partner__c'
        }

        It 'reads the namespace only from prefix__name__suffix API names' {
            Get-SalesforceNamespacePrefix -ApiName 'acme__Score__c' | Should -Be 'acme'
            Get-SalesforceNamespacePrefix -ApiName 'My_Field__c' | Should -BeNullOrEmpty
            Get-SalesforceNamespacePrefix -ApiName 'Name' | Should -BeNullOrEmpty
            Get-SalesforceNamespacePrefix -ApiName 'ns__Thing__pc' | Should -Be 'ns'
        }
    }
}

Describe 'Get-SalesforceFlows' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            $script:FlowDefinitions = '{"status":0,"result":{"records":[' +
                '{"attributes":{"type":"FlowDefinition"},"Id":"300000000000001AAA","DeveloperName":"Lead_Router","MasterLabel":"Lead Router","NamespacePrefix":null,"ActiveVersionId":"301000000000011AAA","LatestVersionId":"301000000000012AAA"},' +
                '{"attributes":{"type":"FlowDefinition"},"Id":"300000000000002AAA","DeveloperName":"Old_Process","MasterLabel":"Old Process","NamespacePrefix":null,"ActiveVersionId":null,"LatestVersionId":"301000000000021AAA"},' +
                '{"attributes":{"type":"FlowDefinition"},"Id":"300000000000003AAA","DeveloperName":"Pkg_Flow","MasterLabel":"Pkg Flow","NamespacePrefix":"acme","ActiveVersionId":"301000000000031AAA","LatestVersionId":"301000000000031AAA"},' +
                '{"attributes":{"type":"FlowDefinition"},"Id":"300000000000004AAA","DeveloperName":"Ghost","MasterLabel":"Ghost","NamespacePrefix":null,"ActiveVersionId":"301000000000041AAA","LatestVersionId":"301000000000041AAA"}' +
                '],"totalSize":4,"done":true}}'
            $script:FlowVersions = '{"status":0,"result":{"records":[' +
                '{"attributes":{"type":"Flow"},"Id":"301000000000011AAA","DefinitionId":"300000000000001AAA","VersionNumber":3,"Status":"Active","ApiVersion":62.0,"ProcessType":"AutoLaunchedFlow"},' +
                '{"attributes":{"type":"Flow"},"Id":"301000000000012AAA","DefinitionId":"300000000000001AAA","VersionNumber":4,"Status":"Draft","ApiVersion":64.0,"ProcessType":"AutoLaunchedFlow"},' +
                '{"attributes":{"type":"Flow"},"Id":"301000000000021AAA","DefinitionId":"300000000000002AAA","VersionNumber":2,"Status":"Obsolete","ApiVersion":49.0,"ProcessType":"Workflow"},' +
                '{"attributes":{"type":"Flow"},"Id":"301000000000031AAA","DefinitionId":"300000000000003AAA","VersionNumber":1,"Status":"Active","ApiVersion":60.0,"ProcessType":"Flow"}' +
                '],"totalSize":4,"done":true}}'
            Mock Invoke-Salesforce {
                if ($Arguments[3] -like '*FROM FlowDefinition') { return $script:FlowDefinitions }
                if ($Arguments[3] -like '*FROM Flow') { return $script:FlowVersions }
                throw ('unexpected query ' + $Arguments[3])
            }
        }

        It 'runs one Tooling API query on FlowDefinition and one on Flow' {
            Get-SalesforceFlows -TargetOrg 'me' | Out-Null
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'data|query|--query|SELECT Id, DeveloperName, MasterLabel, NamespacePrefix, ActiveVersionId, LatestVersionId FROM FlowDefinition|--use-tooling-api|--target-org|me|--result-format|json' }
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'data|query|--query|SELECT Id, DefinitionId, VersionNumber, Status, ApiVersion, ProcessType FROM Flow|--use-tooling-api|--target-org|me|--result-format|json' }
        }

        It 'reports the active version, its API version and a newer draft' {
            $router = Get-SalesforceFlows -Name 'lead_router'
            $router.IsActive | Should -BeTrue
            $router.ActiveVersionNumber | Should -Be 3
            $router.ActiveVersionApiVersion | Should -Be 62
            $router.LatestVersionNumber | Should -Be 4
            $router.LatestVersionStatus | Should -Be 'Draft'
            $router.HasNewerDraft | Should -BeTrue
            $router.ProcessType | Should -Be 'AutoLaunchedFlow'
            $router.VersionDataComplete | Should -BeTrue
        }

        It 'gives an inactive flow no active version numbers rather than zero, and keeps the namespace' {
            $rows = @(Get-SalesforceFlows)
            $old = $rows | Where-Object Name -eq 'Old_Process'
            $old.IsActive | Should -BeFalse
            $old.ActiveVersionNumber | Should -BeNullOrEmpty
            $old.ActiveVersionApiVersion | Should -BeNullOrEmpty
            $old.LatestVersionStatus | Should -Be 'Obsolete'
            $old.HasNewerDraft | Should -BeFalse
            $old.ProcessType | Should -Be 'Workflow'
            ($rows | Where-Object Name -eq 'Pkg_Flow').NamespacePrefix | Should -Be 'acme'
            ($rows | Where-Object Name -eq 'Pkg_Flow').HasNewerDraft | Should -BeFalse
        }

        It 'marks a flow whose version was not returned as incomplete instead of inventing values' {
            $ghost = Get-SalesforceFlows -Name 'Ghost'
            $ghost.IsActive | Should -BeTrue
            $ghost.VersionDataComplete | Should -BeFalse
            $ghost.ActiveVersionNumber | Should -BeNullOrEmpty
            $ghost.ProcessType | Should -BeNullOrEmpty
        }

        It 'keeps only active flows with -ActiveOnly' {
            ((@(Get-SalesforceFlows -ActiveOnly).Name | Sort-Object) -join ',') | Should -Be 'Ghost,Lead_Router,Pkg_Flow'
        }

        It 'throws the CLI message when a query fails' {
            Mock Invoke-Salesforce { '{"status":1,"message":"No authorization information found for nobody."}' }
            { Get-SalesforceFlows -TargetOrg nobody } | Should -Throw -ExpectedMessage '*No authorization information found*'
        }
    }
}

Describe 'Get-SalesforceDeploySummary' {
    InModuleScope 'psfdx-metadata' {
        BeforeAll {
            $script:FailedDeploy = '{"status":1,"name":"FailedDeployError","message":"Deploy failed.","result":{"id":"0Af000000000001AAA","status":"Failed","success":false,"done":true,"checkOnly":true,"runTestsEnabled":true,"startDate":"2026-11-28T10:00:00.000Z","completedDate":"2026-11-28T10:05:00.000Z","numberComponentsDeployed":4,"numberComponentErrors":1,"numberComponentsTotal":5,"numberTestsCompleted":9,"numberTestErrors":1,"numberTestsTotal":10,' +
                '"details":{"componentFailures":{"componentType":"ApexClass","fullName":"Broken","fileName":"classes/Broken.cls","lineNumber":12,"columnNumber":5,"problemType":"Error","problem":"Variable does not exist: x"},' +
                '"runTestResult":{"numFailures":1,"failures":[{"name":"AccountTest","methodName":"testSave","message":"System.AssertException","stackTrace":"Class.AccountTest.testSave: line 9"}],' +
                '"codeCoverage":[{"name":"AccountService","type":"Class","numLocations":20,"numLocationsNotCovered":10},{"name":"Good","type":"Class","numLocations":10,"numLocationsNotCovered":1},{"name":"Empty","type":"Class","numLocations":0,"numLocationsNotCovered":0}],' +
                '"codeCoverageWarnings":[{"name":"AccountService","message":"Test coverage of selected Apex Class is 50%, at least 75% test coverage is required"}]}}}}'
        }

        It 'summarises a failed validation instead of throwing' {
            Mock Invoke-Salesforce { $script:FailedDeploy }
            $summary = Get-SalesforceDeploySummary -JobId '0Af000000000001AAA' -TargetOrg 'prod'
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--job-id|0Af000000000001AAA|--target-org|prod|--json' }
            $summary.JobId | Should -Be '0Af000000000001AAA'
            $summary.Status | Should -Be 'Failed'
            $summary.Success | Should -BeFalse
            $summary.IsComplete | Should -BeTrue
            $summary.CheckOnly | Should -BeTrue
            $summary.RunTestsEnabled | Should -BeTrue
            $summary.ComponentErrors | Should -Be 1
            $summary.TestsCompleted | Should -Be 9
            @($summary.ComponentFailures).Count | Should -Be 1 -Because 'a single failure object is normalised into a list'
            $summary.ComponentFailures[0].FullName | Should -Be 'Broken'
            $summary.ComponentFailures[0].LineNumber | Should -Be 12
            $summary.ComponentFailures[0].Problem | Should -Be 'Variable does not exist: x'
            $summary.TestFailures[0].ClassName | Should -Be 'AccountTest'
            $summary.TestFailures[0].MethodName | Should -Be 'testSave'
            $summary.CoverageWarnings[0].Name | Should -Be 'AccountService'
            @($summary.LowCoverage).Count | Should -Be 1
            $summary.LowCoverage[0].Name | Should -Be 'AccountService'
            $summary.LowCoverage[0].CoveragePercent | Should -Be 50
            $summary.Details.details.runTestResult.numFailures | Should -Be 1 -Because 'the complete result is kept'
        }

        It 'does not invent a test level the report does not include' {
            Mock Invoke-Salesforce { $script:FailedDeploy }
            (Get-SalesforceDeploySummary -UseMostRecent).TestLevel | Should -BeNullOrEmpty
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--use-most-recent|--json' }
        }

        It 'reports a running job as incomplete with the counts so far' {
            Mock Invoke-Salesforce { '{"status":0,"result":{"id":"0Af000000000002AAA","status":"InProgress","success":false,"done":false,"numberComponentsDeployed":2,"numberComponentsTotal":10,"details":{}}}' }
            $summary = Get-SalesforceDeploySummary -JobId '0Af000000000002AAA' -Wait 1
            $summary.IsComplete | Should -BeFalse
            $summary.Status | Should -Be 'InProgress'
            $summary.ComponentsDeployed | Should -Be 2
            @($summary.ComponentFailures).Count | Should -Be 0
            @($summary.TestFailures).Count | Should -Be 0
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq 'project|deploy|report|--job-id|0Af000000000002AAA|--wait|1|--json' }
        }

        It 'throws when the report has no deployment result, such as an unknown job' {
            Mock Invoke-Salesforce { '{"status":1,"name":"InvalidJobId","message":"No job found for ID 0Af000000000009AAA."}' }
            { Get-SalesforceDeploySummary -JobId '0Af000000000009AAA' } | Should -Throw -ExpectedMessage '*No job found*'
        }

        It 'summarises a result from the pipeline without running a command' {
            Mock Invoke-Salesforce { throw 'should not run' }
            $result = ($script:FailedDeploy | ConvertFrom-Json).result
            $summary = $result | Get-SalesforceDeploySummary
            $summary.JobId | Should -Be '0Af000000000001AAA'
            Assert-MockCalled Invoke-Salesforce -Times 0
        }
    }
}

Describe 'Compare-SalesforceFields' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Get-SalesforceFieldInventory {
                $base = @{ Precision = $null; Scale = $null; Custom = $true; ReferenceTo = @(); RelationshipName = $null; Calculated = $false; Formula = $null; Unique = $false; ExternalId = $false; NamespacePrefix = $null; PicklistValues = @() }
                $make = { param($values) $row = @{} + $base; foreach ($k in $values.Keys) { $row[$k] = $values[$k] }; [pscustomobject]$row }
                if ($ObjectName -eq 'Gone__c' -and $TargetOrg -eq 'prod') { throw "sObject type 'Gone__c' is not supported. (INVALID_TYPE)" }
                if ($ObjectName -eq 'Locked__c' -and $TargetOrg -eq 'prod') { throw 'No authorization information found for prod.' }
                if ($TargetOrg -eq 'uat') {
                    @(
                        (& $make @{ Name = 'Status__c'; Type = 'picklist'; Length = 255; Nillable = $true; PicklistValues = @('New', 'Open', 'Closed') }),
                        (& $make @{ Name = 'Notes__c'; Type = 'textarea'; Length = 32768; Nillable = $true }),
                        (& $make @{ Name = 'OnlyInUat__c'; Type = 'text'; Length = 80; Nillable = $true })
                    )
                } else {
                    @(
                        (& $make @{ Name = 'status__C'; Type = 'picklist'; Length = 255; Nillable = $true; PicklistValues = @('Closed', 'New', 'Open') }),
                        (& $make @{ Name = 'Notes__c'; Type = 'textarea'; Length = 255; Nillable = $false }),
                        (& $make @{ Name = 'OnlyInProd__c'; Type = 'number'; Length = 0; Nillable = $true })
                    )
                }
            }
        }

        It 'reports missing and changed fields as sorted structured rows' {
            $rows = @(Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Invoice__c)
            (($rows | ForEach-Object { $_.FieldName + ':' + $_.Difference + ':' + $_.Property }) -join ',') | Should -Be 'Notes__c:Changed:Length,Notes__c:Changed:Nillable,OnlyInProd__c:MissingInSource:Type,OnlyInUat__c:MissingInTarget:Type'
            $length = $rows | Where-Object Property -eq 'Length'
            $length.SourceValue | Should -Be '32768'
            $length.TargetValue | Should -Be '255'
            ($rows | Where-Object Property -eq 'Nillable').SourceValue | Should -Be 'true'
            ($rows | Where-Object FieldName -eq 'OnlyInUat__c').SourceValue | Should -Be 'text'
            $rows[0].SourceOrg | Should -Be 'uat'
            $rows[0].TargetOrg | Should -Be 'prod'
            Assert-MockCalled Get-SalesforceFieldInventory -Times 1 -ParameterFilter { $ObjectName -eq 'Invoice__c' -and $TargetOrg -eq 'uat' }
            Assert-MockCalled Get-SalesforceFieldInventory -Times 1 -ParameterFilter { $ObjectName -eq 'Invoice__c' -and $TargetOrg -eq 'prod' }
        }

        It 'does not confuse one picklist value containing a comma with two values' {
            ConvertTo-SalesforceComparableValue -Value @('A, B') | Should -Not -Be (ConvertTo-SalesforceComparableValue -Value @('A', 'B'))
            ConvertTo-SalesforceComparableValue -Value @('B', 'A') | Should -Be (ConvertTo-SalesforceComparableValue -Value @('A', 'B'))
        }

        It 'matches field names ignoring case and picklist values as a set' {
            @(Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Invoice__c | Where-Object { $_.FieldName -like 'status*' }).Count | Should -Be 0
        }

        It 'reports an object that does not exist in one org as a difference' {
            $row = Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Gone__c
            $row.Difference | Should -Be 'ObjectMissingInTarget'
            $row.FieldName | Should -BeNullOrEmpty
        }

        It 'throws an access failure with the org name instead of reporting a missing object' {
            { Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Locked__c } | Should -Throw -ExpectedMessage '*target org prod*No authorization information*'
        }

        It 'returns nothing for identical orgs' {
            @(Compare-SalesforceFields -SourceOrg prod -TargetOrg prod -ObjectName Invoice__c).Count | Should -Be 0
        }
    }
}

Describe 'Compare-SalesforcePermissions' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Mock Invoke-Salesforce {
                $query = $Arguments[3]
                $org = $Arguments[5]
                $records = '[]'
                if ($query -like '*FROM PermissionSet WHERE*') {
                    if ($org -eq 'uat') { $records = '[{"Id":"0PS000000000001AAA","Name":"Sales_Ops","IsOwnedByProfile":false,"Profile":null},{"Id":"0PS000000000002AAA","Name":"X00e1","IsOwnedByProfile":true,"Profile":{"Name":"Standard User"}},{"Id":"0PS000000000003AAA","Name":"Only_Uat","IsOwnedByProfile":false,"Profile":null}]' }
                    else { $records = '[{"Id":"0PS000000000009AAA","Name":"Sales_Ops","IsOwnedByProfile":false,"Profile":null},{"Id":"0PS000000000008AAA","Name":"X00e2","IsOwnedByProfile":true,"Profile":{"Name":"standard user"}}]' }
                } elseif ($query -like '*FROM ObjectPermissions*') {
                    if ($org -eq 'uat') { $records = '[{"ParentId":"0PS000000000001AAA","SobjectType":"Opportunity","PermissionsRead":true,"PermissionsCreate":true,"PermissionsEdit":true,"PermissionsDelete":false,"PermissionsViewAllRecords":false,"PermissionsModifyAllRecords":false}]' }
                    else { $records = '[{"ParentId":"0PS000000000009AAA","SobjectType":"Opportunity","PermissionsRead":true,"PermissionsCreate":false,"PermissionsEdit":true,"PermissionsDelete":false,"PermissionsViewAllRecords":false,"PermissionsModifyAllRecords":false}]' }
                } elseif ($query -like '*FROM FieldPermissions*') {
                    if ($org -eq 'uat') { $records = '[{"ParentId":"0PS000000000002AAA","SobjectType":"Opportunity","Field":"Opportunity.Amount","PermissionsRead":true,"PermissionsEdit":true}]' }
                }
                '{"status":0,"result":{"records":' + $records + ',"totalSize":0,"done":true}}'
            }
        }

        It 'reports changed object and field permissions and a permission set missing from one org' {
            $rows = @(Compare-SalesforcePermissions -SourceOrg uat -TargetOrg prod -PermissionSet Sales_Ops, Only_Uat -Profile 'Standard User')
            (($rows | ForEach-Object { $_.Scope + '/' + $_.Name + '/' + $_.Kind + '/' + $_.FieldName + '/' + $_.Permission + '/' + $_.Difference }) -join ',') |
                Should -Be 'PermissionSet/Only_Uat/Container///MissingInTarget,PermissionSet/Sales_Ops/Object//Create/Changed,Profile/Standard User/Field/Opportunity.Amount/Edit/Changed,Profile/Standard User/Field/Opportunity.Amount/Read/Changed'
            $create = $rows | Where-Object Permission -eq 'Create'
            $create.ObjectName | Should -Be 'Opportunity'
            $create.SourceValue | Should -BeTrue
            $create.TargetValue | Should -BeFalse -Because 'prod grants no Create'
            ($rows | Where-Object { $_.Kind -eq 'Field' -and $_.Permission -eq 'Read' }).TargetValue | Should -BeFalse -Because 'no FieldPermissions record means no access'
        }

        It 'queries only the named permission sets and profiles, with SOQL literals and the object filter' {
            Compare-SalesforcePermissions -SourceOrg uat -TargetOrg prod -PermissionSet "O'Brien_Set" -Profile 'Standard User' -ObjectName Opportunity | Out-Null
            $expected = "data|query|--query|SELECT Id, Name, IsOwnedByProfile, Profile.Name FROM PermissionSet WHERE (IsOwnedByProfile = false AND Name IN ('O\'Brien_Set')) OR (IsOwnedByProfile = true AND Profile.Name IN ('Standard User'))|--target-org|uat|--result-format|json"
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -eq $expected }
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments -join '|') -like "data|query|--query|SELECT ParentId, SobjectType, PermissionsRead*FROM ObjectPermissions WHERE ParentId IN (*'0PS000000000002AAA'*) AND SobjectType IN ('Opportunity')|--target-org|uat|*" }
        }

        It 'needs at least one permission set or profile' {
            { Compare-SalesforcePermissions -SourceOrg uat -TargetOrg prod } | Should -Throw -ExpectedMessage '*-PermissionSet, -Profile or both*'
            Assert-MockCalled Invoke-Salesforce -Times 0
        }

        It 'throws a query failure with the org name' {
            Mock Invoke-Salesforce { '{"status":1,"message":"No authorization information found for prod."}' }
            { Compare-SalesforcePermissions -SourceOrg uat -TargetOrg prod -PermissionSet Sales_Ops } | Should -Throw -ExpectedMessage '*source org uat*No authorization information*'
        }
    }
}

Describe 'Compare-SalesforceMetadata' {
    InModuleScope 'psfdx-metadata' {
        BeforeEach {
            Clear-SalesforceMetadataTypeCache
            Mock Describe-SalesforceMetadataTypes { @() }
            Mock Get-SalesforceMetadataComponents {
                if ($MetadataType -eq 'Report') { throw 'INVALID_TYPE: Report requires a folder (not supported without --folder)' }
                if ($TargetOrg -eq 'locked') { throw 'No authorization information found for locked.' }
                if ($TargetOrg -eq 'uat') { @([pscustomobject]@{ fullName = 'AccountService'; namespacePrefix = $null }, [pscustomobject]@{ fullName = 'NewService'; namespacePrefix = $null }) }
                else { @([pscustomobject]@{ fullName = 'accountservice'; namespacePrefix = $null }, [pscustomobject]@{ fullName = 'OldService'; namespacePrefix = 'acme' }) }
            }
        }

        It 'reports components missing from either org, matching names ignoring case' {
            $rows = @(Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType ApexClass)
            (($rows | ForEach-Object { $_.FullName + ':' + $_.Difference }) -join ',') | Should -Be 'NewService:MissingInTarget,OldService:MissingInSource'
            ($rows | Where-Object FullName -eq 'OldService').NamespacePrefix | Should -Be 'acme'
        }

        It 'flags a type an org cannot list instead of skipping it' {
            $rows = @(Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType Report)
            $rows.Count | Should -Be 2 -Because 'each org that cannot list the type gets a row'
            $row = $rows[0]
            $rows[1].TargetValue | Should -Be 'prod'
            $row.Difference | Should -Be 'Unsupported'
            $row.Detail | Should -BeLike '*requires a folder*'
            $row.SourceValue | Should -Be 'uat'
        }

        It 'throws an access failure instead of reporting missing components' {
            { Compare-SalesforceMetadata -SourceOrg uat -TargetOrg locked -MetadataType ApexClass } | Should -Throw -ExpectedMessage '*target org locked*'
        }

        It 'compares normalised content with -IncludeContent and removes its temporary folders' {
            $script:folders = New-Object System.Collections.Generic.List[string]
            Mock Invoke-Salesforce {
                $folder = $Arguments[6]
                $script:folders.Add($folder)
                $classes = Join-Path (Join-Path $folder 'unpackaged') 'classes'
                New-Item -ItemType Directory -Path $classes -Force | Out-Null
                Set-Content -LiteralPath (Join-Path (Join-Path $folder 'unpackaged') 'package.xml') -Value '<Package/>'
                if ($Arguments[9] -eq 'uat') {
                    [System.IO.File]::WriteAllText((Join-Path $classes 'AccountService.cls'), "public class AccountService {`r`n    void a() {}   `r`n}`r`n")
                    [System.IO.File]::WriteAllText((Join-Path $classes 'AccountService.cls-meta.xml'), "<ApexClass><apiVersion>62.0</apiVersion></ApexClass>")
                } else {
                    [System.IO.File]::WriteAllText((Join-Path $classes 'AccountService.cls'), "public class AccountService {`n    void a() {}`n`n}`n")
                    [System.IO.File]::WriteAllText((Join-Path $classes 'AccountService.cls-meta.xml'), "<ApexClass><apiVersion>64.0</apiVersion></ApexClass>")
                }
                '{"status":0,"result":{"success":true}}'
            }
            $rows = @(Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType ApexClass -IncludeContent | Where-Object Difference -eq 'ContentChanged')
            $rows.Count | Should -Be 1 -Because 'line endings, trailing spaces and blank lines are normalised, the API version is not'
            $rows[0].FullName | Should -Be 'AccountService'
            $rows[0].Detail | Should -Be 'classes/AccountService.cls-meta.xml'
            $rows[0].SourceValue | Should -BeLike 'sha256:*'
            $rows[0].SourceValue | Should -Not -Be $rows[0].TargetValue
            Assert-MockCalled Invoke-Salesforce -Times 1 -ParameterFilter { ($Arguments[0..5] -join '|') -eq 'project|retrieve|start|--metadata|ApexClass|--target-metadata-dir' -and ($Arguments[7..10] -join '|') -eq '--unzip|--target-org|uat|--json' }
            foreach ($folder in $script:folders) { Test-Path -LiteralPath $folder | Should -BeFalse -Because 'temporary folders are deleted' }
        }

        It 'reports a file added to a shared bundle, attributes bundle files to the bundle, and hashes binary files exactly' {
            Mock Get-SalesforceMetadataComponents { @([pscustomobject]@{ fullName = 'Card' }, [pscustomobject]@{ fullName = 'Logo' }) }
            Mock Invoke-Salesforce {
                $folder = $Arguments[6]
                $root = Join-Path $folder 'unpackaged'
                $card = Join-Path (Join-Path $root 'aura') 'Card'
                $resources = Join-Path $root 'staticresources'
                New-Item -ItemType Directory -Path $card, $resources -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $root 'package.xml') -Value '<Package/>'
                [System.IO.File]::WriteAllText((Join-Path $card 'Card.cmp'), '<aura:component/>')
                if ($Arguments[9] -eq 'uat') {
                    [System.IO.File]::WriteAllText((Join-Path $card 'CardController.js'), '({ a: function() {} })')
                    [System.IO.File]::WriteAllText((Join-Path $card 'Card.css'), '.THIS { color: red; }')
                    [System.IO.File]::WriteAllBytes((Join-Path $resources 'Logo.resource'), [byte[]](0x89, 0x50, 0xC3, 0x28, 0x00, 0x01))
                } else {
                    [System.IO.File]::WriteAllText((Join-Path $card 'CardController.js'), '({ b: function() {} })')
                    [System.IO.File]::WriteAllBytes((Join-Path $resources 'Logo.resource'), [byte[]](0x89, 0x50, 0xC3, 0x29, 0x00, 0x01))
                }
                '{"status":0,"result":{"success":true}}'
            }
            $rows = @(Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType AuraDefinitionBundle -IncludeContent | Where-Object Difference -eq 'ContentChanged')
            (($rows | ForEach-Object { [string]$_.FullName + ':' + $_.Detail }) -join ',') | Should -Be 'Card:aura/Card/Card.css,Card:aura/Card/CardController.js,Logo:staticresources/Logo.resource'
            ($rows | Where-Object Detail -eq 'aura/Card/Card.css').TargetValue | Should -BeNullOrEmpty -Because 'the file exists only in the source org'
        }

        It 'resolves the owner of files in folders and bundles from the listed names' {
            $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($n in 'Sales/Pipeline', 'Card', 'AccountService') { [void]$names.Add($n) }
            (Resolve-SalesforceComponentOwner -Path 'reports/Sales/Pipeline.report' -Names $names).FullName | Should -Be 'Sales/Pipeline'
            (Resolve-SalesforceComponentOwner -Path 'aura/Card/CardHelper.js' -Names $names).FullName | Should -Be 'Card'
            (Resolve-SalesforceComponentOwner -Path 'classes/AccountService.cls-meta.xml' -Names $names).FullName | Should -Be 'AccountService'
            $unknown = Resolve-SalesforceComponentOwner -Path 'classes/Other.cls' -Names $names
            $unknown.Resolved | Should -BeFalse
            $unknown.FullName | Should -BeNullOrEmpty
        }

        It 'reports a type that cannot be retrieved for content as RetrieveFailed' {
            Mock Invoke-Salesforce { '{"status":1,"message":"Entity type ApexClass is not available for retrieve."}' }
            $row = @(Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType ApexClass -IncludeContent | Where-Object Difference -eq 'RetrieveFailed')[0]
            $row.Detail | Should -BeLike '*not available for retrieve*'
            $row.SourceValue | Should -Be 'uat'
        }
    }
}
