@{
    RootModule            = 'psfdx-packages.psm1'
    ModuleVersion         = '0.8.76'
    CompatiblePSEditions  = @('Desktop','Core')
    GUID                  = '0d7f0c6c-8f1b-4eb6-9f6a-55f7a7c3f2b1'
    Author                = 'Tony Ward'
    CompanyName           = 'psfdx'
    Copyright            = 'Copyright (c) psfdx contributors.'
    Description           = 'Salesforce packages for the Salesforce CLI: create, version, promote, install and track first- and second-generation packages.'
    PowerShellVersion     = '5.1'
    RequiredModules       = @()
    RequiredAssemblies    = @()
    ScriptsToProcess      = @()
    TypesToProcess        = @()
    FormatsToProcess      = @()
    FunctionsToExport     = @(
        'Get-SalesforcePackages',
        'Get-SalesforcePackage',
        'New-SalesforcePackage',
        'Remove-SalesforcePackage',
        'Get-SalesforcePackagesInstalled',
        'Get-SalesforcePackageVersions',
        'New-SalesforcePackageVersion',
        'Promote-SalesforcePackageVersion',
        'Remove-SalesforcePackageVersion',
        'Install-SalesforcePackageVersion',
        'Get-SalesforcePackageVersionCreateStatus',
        'Get-SalesforcePackageInstallStatus',
        'Convert-SalesforcePackage',
        'Update-SalesforcePackage',
        'Uninstall-SalesforcePackage',
        'Get-SalesforcePackageVersion',
        'Update-SalesforcePackageVersion',
        'Retrieve-SalesforcePackageVersion',
        'Get-SalesforcePackageVersionAncestry',
        'Get-SalesforcePackageVersionDependencies',
        'Get-SalesforcePackageVersionCreateRequests',
        'Get-SalesforcePackageUninstallStatus',
        'New-SalesforcePushUpgrade',
        'Get-SalesforcePushUpgrades',
        'Get-SalesforcePushUpgrade',
        'Stop-SalesforcePushUpgrade',
        'New-SalesforceFirstGenPackageVersion',
        'Get-SalesforceFirstGenPackageVersionCreateStatus',
        'Get-SalesforceFirstGenPackageVersion',
        'Get-SalesforceFirstGenPackageVersions'
    )
    CmdletsToExport       = @()
    VariablesToExport     = @()
    AliasesToExport       = @()
    PrivateData           = @{
        PSData = @{
            Tags        = @('Salesforce','SFDX','Packages')
            ProjectUri  = 'https://github.com/tonygward/psfdx'
            ReleaseNotes = 'Initial manifest for psfdx-packages.'
        }
    }
}
