function Import-PsfdxSharedModule {
    # Loads psfdx-shared for the module this copy sits in. Keep every copy identical.
    #
    # Contract: the modules release in lockstep, so psfdx-shared must have the same Major.Minor as the importing module and
    # a version no lower than it. A newer patch is fine; an older one, or a different minor, is not.
    #
    # Resolution is deterministic. Versions are compared as [version], never as text.
    #   1. A loaded copy that is compatible (the highest one) is used as it is.
    #   2. Otherwise the first tier that has a compatible copy wins, and the highest version within the tier:
    #      the sibling folder (source checkout, zip install, flat install, Gallery bundle), then sibling version
    #      folders (<Modules>/psfdx-shared/<version>), then PSModulePath.
    #   Whichever copy is chosen, its helpers are then bound as private functions of the importing module (see $bindHelpers below).
    #   3. A loaded copy that is not compatible is removed and replaced. If nothing compatible exists the
    #      function throws and says what it found; it never carries on with the wrong version.
    [CmdletBinding()]
    param(
        [string] $ModuleName = 'psfdx-shared',
        [string] $ModuleRoot = $PSScriptRoot,
        [version] $OwnVersion
    )

    $readVersion = {
        param([string] $Manifest)
        try { return [version](Import-PowerShellDataFile -LiteralPath $Manifest).ModuleVersion } catch { return $null }
    }

    # The module's own version comes from its manifest next to this file: the module's version is not set yet while its .psm1 loads.
    if ((-not $PSBoundParameters.ContainsKey('OwnVersion')) -and $PSCommandPath) {
        $ownManifest = [System.IO.Path]::ChangeExtension($PSCommandPath, '.psd1')
        if (Test-Path -LiteralPath $ownManifest) { $OwnVersion = & $readVersion $ownManifest }
    }
    $versionKnown = ($null -ne $OwnVersion) -and ($OwnVersion -gt [version]'0.0')
    $isCompatible = {
        param([version] $Version)
        if (-not $versionKnown) { return $true }
        return (($Version.Major -eq $OwnVersion.Major) -and ($Version.Minor -eq $OwnVersion.Minor) -and ($Version -ge $OwnVersion))
    }

    # psfdx-shared exports nothing, so none of its helpers is a public command (Get-Command -Module psfdx* never lists them).
    # Each module binds the helpers it needs as private functions of its own: a function keeps running in psfdx-shared's own scope,
    # so the helpers still reach each other, and the importing module's manifest decides which of them it exports (the public ones
    # that belong to the core module). Nothing is copied, so a fix in psfdx-shared reaches every module.
    $bindHelpers = {
        param([System.Management.Automation.PSModuleInfo] $Shared)
        $helpers = & $Shared { param($Name) Get-ChildItem -Path function: | Where-Object { $_.ModuleName -eq $Name } } $Shared.Name
        foreach ($helper in $helpers) { Set-Item -Path ('function:script:' + $helper.Name) -Value $helper.ScriptBlock }
    }

    $loaded = @(Get-Module -Name $ModuleName -ErrorAction SilentlyContinue | Sort-Object -Property Version -Descending)
    $loadedCompatible = @($loaded | Where-Object { & $isCompatible $_.Version }) | Select-Object -First 1
    if ($loadedCompatible) {
        Import-Module -ModuleInfo $loadedCompatible -ErrorAction Stop
        & $bindHelpers $loadedCompatible
        return
    }

    $found = @()

    # Tier 1: the sibling folder.
    $tier = @()
    $parent = Split-Path -Path $ModuleRoot -Parent
    if ($parent) {
        $manifest = Join-Path -Path $parent -ChildPath (Join-Path $ModuleName "$ModuleName.psd1")
        if (Test-Path -LiteralPath $manifest) {
            $version = & $readVersion $manifest
            if ($version) { $tier += [pscustomobject]@{ Path = $manifest; Version = $version } }
        }
    }
    $found += , $tier

    # Tier 2: sibling version folders. Only when this module itself sits in a version folder (<Modules>/<name>/<version>).
    $tier = @()
    $ownLeaf = [version] '0.0'
    if ($parent -and [version]::TryParse((Split-Path -Path $ModuleRoot -Leaf), [ref] $ownLeaf)) {
        $modulesRoot = Split-Path -Path $parent -Parent
        if ($modulesRoot) {
            $sharedBase = Join-Path -Path $modulesRoot -ChildPath $ModuleName
            if (Test-Path -LiteralPath $sharedBase) {
                foreach ($dir in @(Get-ChildItem -LiteralPath $sharedBase -Directory -ErrorAction SilentlyContinue)) {
                    $dirVersion = [version] '0.0'
                    if (-not [version]::TryParse($dir.Name, [ref] $dirVersion)) { continue }
                    $manifest = Join-Path -Path $dir.FullName -ChildPath "$ModuleName.psd1"
                    if (Test-Path -LiteralPath $manifest) {
                        $version = & $readVersion $manifest
                        if ($version) { $tier += [pscustomobject]@{ Path = $manifest; Version = $version } }
                    }
                }
            }
        }
    }
    $found += , $tier

    # Tier 3: PSModulePath.
    $tier = @()
    foreach ($item in @(Get-Module -ListAvailable -Name $ModuleName -ErrorAction SilentlyContinue)) {
        if ($item.Path) { $tier += [pscustomobject]@{ Path = $item.Path; Version = $item.Version } }
    }
    $found += , $tier

    foreach ($tier in $found) {
        $match = @($tier | Where-Object { & $isCompatible $_.Version } | Sort-Object -Property Version -Descending) | Select-Object -First 1
        if ($match) {
            # Remove the stale copies first: -Force alone would leave two modules of the same name loaded.
            foreach ($stale in $loaded) { Remove-Module -ModuleInfo $stale -Force -ErrorAction SilentlyContinue }
            $imported = Import-Module -Name $match.Path -ErrorAction Stop -PassThru
            & $bindHelpers $imported
            return
        }
    }

    $needs = "$ModuleName $($OwnVersion.Major).$($OwnVersion.Minor).x, version $OwnVersion or newer"
    $message = "Cannot load $ModuleName for module version ${OwnVersion}: it needs $needs."
    $seen = @($loaded | ForEach-Object { "$($_.Version) (loaded)" }) + @($found | ForEach-Object { $_ } | ForEach-Object { "$($_.Version) ($($_.Path))" })
    if ($seen.Count -gt 0) {
        $message += " Found only: $($seen -join '; ')."
    } else {
        $message += " It was not found."
    }
    $message += " Install matching versions of every psfdx module (Install-Module psfdx, or reinstall from the same release)"
    if ($loaded.Count -gt 0) { $message += ", then start a new session or run Remove-Module $ModuleName -Force" }
    throw ($message + '.')
}

Import-PsfdxSharedModule

# The known -Type values feed tab-completion and Write-SalesforceMetadataTypeWarning. They are the
# org's types plus every type in the Salesforce CLI's metadata registry (Get-SalesforceMetadataTypesDefault),
# because the org's list never includes child types such as RecordType or ListView. The org round-trip
# costs seconds, so the list is cached per target org (the key '' is the default org) for the session.
# Call Clear-SalesforceMetadataTypeCache (or re-import the module) to pick up types added since.
# A type that is not known only warns: sf is the judge of what it accepts, and a list psfdx keeps can lag behind it.
# -Type uses an ArgumentCompleter rather than [ValidateSet([Generator])] because
# IValidateSetValuesGenerator needs PowerShell 6+ and this module supports 5.1. The completer
# scriptblock runs in the caller's scope, so it calls back into the module to reach the private helper.
$script:SalesforceMetadataTypeCache = @{}

function Complete-SalesforceMetadataType {
    Param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    $targetOrg = $null
    if ($fakeBoundParameters -and $fakeBoundParameters.ContainsKey('TargetOrg')) { $targetOrg = [string]$fakeBoundParameters['TargetOrg'] }
    Get-SalesforceMetadataTypeValidValues -TargetOrg $targetOrg |
        Where-Object { $_ -like "$wordToComplete*" } |
        ForEach-Object { [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_) }
}

function Write-SalesforceMetadataTypeWarning {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Type,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    $knownTypes = Get-SalesforceMetadataTypeValidValues -TargetOrg $TargetOrg
    if ($knownTypes -notcontains $Type) {
        Write-Warning "Metadata type '$Type' is not one of the org's types or the types the Salesforce CLI lists; passing it to sf anyway. Run Describe-SalesforceMetadataTypes to list the org's types."
    }
}

function Get-SalesforceMetadataTypeValidValues {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $key = ''
    if (-not [string]::IsNullOrWhiteSpace($TargetOrg)) { $key = $TargetOrg.Trim().ToLowerInvariant() }
    if ($script:SalesforceMetadataTypeCache.ContainsKey($key)) {
        return $script:SalesforceMetadataTypeCache[$key]
    }

    $orgTypes = @()
    try {
        if ($key) {
            $orgTypes = @(Describe-SalesforceMetadataTypes -TargetOrg $TargetOrg)
        } else {
            $orgTypes = @(Describe-SalesforceMetadataTypes)
        }
    } catch {
        Write-Verbose ("Could not list metadata types from the org: " + $_.Exception.Message)
    }
    if ($orgTypes.Count -eq 0) { Write-Verbose "Using the built-in metadata type list only" }

    $script:SalesforceMetadataTypeCache[$key] = @(@($orgTypes) + @(Get-SalesforceMetadataTypesDefault)) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Sort-Object -Unique

    return $script:SalesforceMetadataTypeCache[$key]
}

function Clear-SalesforceMetadataTypeCache {
    <#
    .SYNOPSIS
    Forgets the metadata types psfdx cached for -Type completion.

    .DESCRIPTION
    Does not use the Salesforce CLI. psfdx caches each org's list of metadata types for the session so -Type can be completed and checked (an unknown type gives a warning); this removes the cache for every org so the next use asks the org again.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It works locally in PowerShell and .NET.

    .EXAMPLE
    Clear-SalesforceMetadataTypeCache
    Force a fresh list of metadata types.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param()
    $script:SalesforceMetadataTypeCache = @{}
}

function Get-SalesforceMetadataTypesDefault {
    # Every metadata type the Salesforce CLI knows, top-level and child types (RecordType, ListView, CustomLabel...),
    # from the metadata registry of @salesforce/source-deploy-retrieve 13.11.0, the version Salesforce CLI 2.159.7 bundles
    # (lib/src/registry/metadataRegistry.json: each types.*.name and types.*.children.types.*.name). Refresh it when the CLI adds types.
    [CmdletBinding()]
    Param()

    return @(
        'AccessControlPolicy'
        'AccountForecastSettings'
        'AccountingFieldMapping'
        'AccountingModelConfig'
        'AccountPlanObjMeasCalcDef'
        'AccountRelationshipShareRule'
        'AcctMgrTargetSettings'
        'ActionableEventOrchDef'
        'ActionableEventTypeDef'
        'ActionableListDefinition'
        'ActionLauncherItemDef'
        'ActionLinkGroupTemplate'
        'ActionPlanTemplate'
        'ActivationPlatform'
        'ActnblListKeyPrfmIndDef'
        'AdvAccountForecastSet'
        'AdvAcctForecastDimSource'
        'AdvAcctForecastPeriodGroup'
        'AffinityScoreDefinition'
        'AiAgentDefinition'
        'AiAgentDefinitionVersion'
        'AiAgentScorerDefinition'
        'AIApplication'
        'AIApplicationConfig'
        'AIAssistantTemplate'
        'AiAuthoringBundle'
        'AiEvaluationDefinition'
        'AiResponseFormat'
        'AIScoringModelDefinition'
        'AIScoringModelDefVersion'
        'AiSurface'
        'AiTestingDefinition'
        'AIUsecaseDefinition'
        'AnalyticsDashboard'
        'AnalyticSnapshot'
        'AnalyticsVisualization'
        'AnalyticsWorkspace'
        'AnimationRule'
        'ApexClass'
        'ApexComponent'
        'ApexEmailNotifications'
        'ApexPage'
        'ApexTestSuite'
        'ApexTrigger'
        'ApiNamedQuery'
        'AppFrameworkTemplateBundle'
        'ApplicationRecordTypeConfig'
        'ApplicationSubtypeDefinition'
        'AppMenu'
        'AppointmentAssignmentPolicy'
        'AppointmentSchedulingPolicy'
        'ApprovalProcess'
        'AssessmentConfiguration'
        'AssessmentQuestion'
        'AssessmentQuestionSet'
        'AssignmentRule'
        'AssignmentRules'
        'AssistantContextItem'
        'AssistantDefinition'
        'AssistantRecommendationType'
        'AssistantSkillQuickAction'
        'AssistantSkillSobjectAction'
        'AssistantVersion'
        'Audience'
        'AuraDefinitionBundle'
        'AuthProvider'
        'AutoResponseRule'
        'AutoResponseRules'
        'BatchCalcJobDefinition'
        'BatchProcessJobDefinition'
        'BenefitAction'
        'BlacklistedConsumer'
        'BldgEnrgyIntensityCnfg'
        'Bot'
        'BotBlock'
        'BotTemplate'
        'BotVersion'
        'BrandingSet'
        'BriefcaseDefinition'
        'BusinessProcess'
        'BusinessProcessFeedbackConfiguration'
        'BusinessProcessGroup'
        'BusinessProcessTypeDefinition'
        'CallCenter'
        'CallCenterRoutingMap'
        'CallCoachingMediaProvider'
        'CallCtrAgentFavTrfrDest'
        'CampaignInfluenceModel'
        'CanvasMetadata'
        'CareBenefitVerifySettings'
        'CareLimitType'
        'CareProviderAfflRoleConfig'
        'CareProviderSearchConfig'
        'CareRequestConfiguration'
        'CareSystemFieldMapping'
        'CaseSubjectParticle'
        'CatalogedApi'
        'CatalogedApiArtifactVersionInfo'
        'CatalogedApiVersion'
        'Certificate'
        'ChannelLayout'
        'ChannelObjectLinkingRule'
        'ChatterExtension'
        'ChoiceList'
        'ClauseCatgConfiguration'
        'CleanDataService'
        'CMSConnectSource'
        'CnfgItemAttrDef'
        'CnfgItemAttrPcklstValDef'
        'CnfgItemAttrPicklistDef'
        'CnfgItemAttrSetAttr'
        'CnfgItemAttrSetDef'
        'CnfgItemSourceDefinition'
        'CnfgItemTypeAttrRelDef'
        'CnfgItemTypeDef'
        'CnfgItemTypeIdentFieldMap'
        'CnfgItemTypeIdentRule'
        'CnfgItemTypeRelationDef'
        'CnfgMgmtRelationTypeDef'
        'CommandAction'
        'Community'
        'CommunityTemplateDefinition'
        'CommunityThemeDefinition'
        'CompactLayout'
        'ComputeExtension'
        'ConnectedApp'
        'ContentAsset'
        'ContentTypeBundle'
        'ContextDefinition'
        'ContextUseCaseMapping'
        'ContractType'
        'ConversationChannelDefinition'
        'ConversationMessageDefinition'
        'ConversationVendorFieldDef'
        'ConversationVendorInfo'
        'ConvIntelligenceSignalRule'
        'CorsWhitelistOrigin'
        'CspTrustedSite'
        'CustomApplication'
        'CustomApplicationComponent'
        'CustomDataType'
        'CustomExperience'
        'CustomFeedFilter'
        'CustomField'
        'CustomFieldTranslation'
        'CustomHelpMenuSection'
        'CustomIndex'
        'CustomLabel'
        'CustomLabels'
        'CustomMetadata'
        'CustomNotificationType'
        'CustomObject'
        'CustomObjectTranslation'
        'CustomPageWebLink'
        'CustomPermission'
        'CustomSite'
        'CustomTab'
        'Dashboard'
        'DashboardFolder'
        'DataCalcInsightTemplate'
        'DataCategoryGroup'
        'DataConnector'
        'DataConnectorIngestApi'
        'DataConnectorS3'
        'DataKitObjectDependency'
        'DataKitObjectTemplate'
        'DataMapperDefinition'
        'DataObjectBuildOrgTemplate'
        'DataObjectSearchIndexConf'
        'DataPackageKitDefinition'
        'DataPackageKitObject'
        'DataPipeline'
        'DataSource'
        'DataSourceBundleDefinition'
        'DataSourceObject'
        'DataSourceTenant'
        'DataSrcDataModelFieldMap'
        'DataStreamDefinition'
        'DataStreamTemplate'
        'DataWeaveResource'
        'DebugLevel'
        'DecisionMatrixDefinition'
        'DecisionMatrixDefinitionVersion'
        'DecisionTable'
        'DecisionTableDatasetLink'
        'DelegateGroup'
        'DgtAssetMgmtProvider'
        'DgtAssetMgmtPrvdLghtCpnt'
        'DigitalExperience'
        'DigitalExperienceBundle'
        'DigitalExperienceConfig'
        'DisclosureDefinition'
        'DisclosureDefinitionVersion'
        'DisclosureType'
        'DiscoveryAIModel'
        'DiscoveryGoal'
        'DiscoveryStory'
        'Document'
        'DocumentCategory'
        'DocumentCategoryDocumentType'
        'DocumentFolder'
        'DocumentGenerationSetting'
        'DocumentTemplate'
        'DocumentType'
        'DuplicateRule'
        'DynamicTrigger'
        'DynamicUiCardDefinition'
        'EclairGeoData'
        'EmailFolder'
        'EmailServicesFunction'
        'EmailTemplate'
        'EmailTemplateFolder'
        'EmbeddedServiceBranding'
        'EmbeddedServiceConfig'
        'EmbeddedServiceFieldService'
        'EmbeddedServiceFlowConfig'
        'EmbeddedServiceLiveAgent'
        'EmbeddedServiceMenuSettings'
        'EmployeeDataSyncProfile'
        'EnablementMeasureDefinition'
        'EnablementProgramDefinition'
        'EnblProgramTaskSubCategory'
        'EntitlementProcess'
        'EntitlementTemplate'
        'EntityImplements'
        'EscalationRule'
        'EscalationRules'
        'ESignatureConfig'
        'ESignatureEnvelopeConfig'
        'EventDelivery'
        'EventRelayConfig'
        'EventSubscription'
        'EventType'
        'ExperienceBundle'
        'ExperiencePropertyTypeBundle'
        'ExplainabilityActionDefinition'
        'ExplainabilityActionVersion'
        'ExplainabilityMsgTemplate'
        'ExpressionSetDefinition'
        'ExpressionSetDefinitionVersion'
        'ExpressionSetMessageToken'
        'ExpressionSetObjectAlias'
        'extDataTranFieldTemplate'
        'ExtDataTranObjectTemplate'
        'ExternalAIModel'
        'ExternalAuthIdentityProvider'
        'ExternalClientApplication'
        'ExternalCredential'
        'ExternalDataConnector'
        'ExternalDataSource'
        'ExternalDataTranObject'
        'ExternalDocStorageConfig'
        'ExternalServiceRegistration'
        'ExternalStoragePrvdConfig'
        'ExtlClntAppAttestConfigurablePolicies'
        'ExtlClntAppAttestSettings'
        'ExtlClntAppCanvasSettings'
        'ExtlClntAppConfigurablePolicies'
        'ExtlClntAppGlobalOauthSettings'
        'ExtlClntAppMobileConfigurablePolicies'
        'ExtlClntAppMobileSettings'
        'ExtlClntAppNotificationSettings'
        'ExtlClntAppOauthConfigurablePolicies'
        'ExtlClntAppOauthSecuritySettings'
        'ExtlClntAppOauthSettings'
        'ExtlClntAppPushConfigurablePolicies'
        'ExtlClntAppPushSettings'
        'ExtlClntAppSamlConfigurablePolicies'
        'ExtlClntAppSampleConfigurablePolicies'
        'ExtlClntAppSampleSettings'
        'FeatureParameterBoolean'
        'FeatureParameterDate'
        'FeatureParameterInteger'
        'FieldMappingConfig'
        'FieldRestrictionRule'
        'FieldServiceMobileConfig'
        'FieldServiceMobileExtension'
        'FieldSet'
        'FieldSrcTrgtRelationship'
        'FlexcardDefinition'
        'FlexiPage'
        'Flow'
        'FlowCategory'
        'FlowDefinition'
        'FlowTest'
        'FlowValueMap'
        'ForecastingFilter'
        'ForecastingFilterCondition'
        'ForecastingGroup'
        'ForecastingSourceDefinition'
        'ForecastingType'
        'ForecastingTypeSource'
        'Form'
        'FormSection'
        'FuelType'
        'FuelTypeSustnUom'
        'FunctionReference'
        'FundraisingConfig'
        'GatewayProviderPaymentMethodType'
        'GenAiFunction'
        'GenAiPlanner'
        'GenAiPlannerBundle'
        'GenAiPlugin'
        'GenAiPromptTemplate'
        'GenAiPromptTemplateActv'
        'GenOpPlanEligibilityConfig'
        'GiftEntryGridTemplate'
        'GlobalPicklist'
        'GlobalValueSet'
        'GlobalValueSetTranslation'
        'Group'
        'HomePageComponent'
        'HomePageLayout'
        'HouseholdNamingConfig'
        'Icon'
        'IdentityVerificationProcDef'
        'IdpConfiguration'
        'IframeWhiteListUrlSettings'
        'InboundCertificate'
        'InboundNetworkConnection'
        'Index'
        'IndustriesManufacturingSettings'
        'InsightType'
        'InstalledPackage'
        'IntegArtifactDef'
        'IntegrationHubSettings'
        'IntegrationHubSettingsType'
        'IntegrationProcdDefinition'
        'IntegrationProviderDef'
        'InternalDataConnector'
        'InternalOrganization'
        'InvocableActionExtension'
        'IPAddressRange'
        'KeywordList'
        'Layout'
        'LeadConvertSettings'
        'LearningAchievementConfig'
        'LearningItemType'
        'Letterhead'
        'LicenseDefinition'
        'LifeSciConfigCategory'
        'LifeSciConfigRecord'
        'LightningBolt'
        'LightningComponentBundle'
        'LightningExperienceTheme'
        'LightningMessageChannel'
        'LightningOnboardingConfig'
        'LightningOutApp'
        'LightningTypeBundle'
        'ListView'
        'LiveChatAgentConfig'
        'LiveChatButton'
        'LiveChatDeployment'
        'LiveChatSensitiveDataRule'
        'LocationUse'
        'LoyaltyProgramSetup'
        'ManagedContentType'
        'ManagedEventSubscription'
        'ManagedTopic'
        'ManagedTopics'
        'MarketingAppExtension'
        'MarketingResourceType'
        'MarketSegmentDefinition'
        'MatchingRule'
        'MatchingRules'
        'McpServerDefinition'
        'MeetingPlaybookDefinition'
        'MessagingChannel'
        'MfgProgramTemplate'
        'MilestoneType'
        'MktCalcInsightObjectDef'
        'MktDataConnection'
        'MktDataConnectionSrcParam'
        'MktDatalakeSrcKeyQualifier'
        'MktDataTranField'
        'MktDataTranObject'
        'MLDataDefinition'
        'MlDomain'
        'MLPredictionDefinition'
        'MLRecommendationDefinition'
        'MobileApplicationDetail'
        'MobileSecurityAssignment'
        'MobileSecurityPolicy'
        'MobileSecurityPolicySet'
        'MobSecurityCertPinConfig'
        'ModerationRule'
        'MutingPermissionSet'
        'MyDomainDiscoverableLogin'
        'NamedCredential'
        'NavigationMenu'
        'Network'
        'NetworkBranding'
        'NotificationTypeConfig'
        'NtfcnDefinition'
        'OauthCustomScope'
        'OauthTokenExchangeHandler'
        'ObjectHierarchyRelationship'
        'ObjectSourceTargetMap'
        'ObjIntegProviderDefMapping'
        'OcrSampleDocument'
        'OcrTemplate'
        'OmniDataTransform'
        'OmniExtTrackingDef'
        'OmniIntegrationProcedure'
        'OmniInteractionAccessConfig'
        'OmniInteractionConfig'
        'OmniScript'
        'OmniscriptDefinition'
        'OmniSupervisorConfig'
        'OmniTrackingGroup'
        'OmniUiCard'
        'OnboardingDataObjectGroup'
        'Orchestration'
        'OrchestrationContext'
        'OutboundNetworkConnection'
        'ParticipantRole'
        'PartyProfileDataObjectValidityDefinition'
        'PathAssistant'
        'PaymentGatewayProvider'
        'PermissionSet'
        'PermissionSetGroup'
        'PermissionSetLicenseDefinition'
        'PersonAccountOwnerPowerUser'
        'PipelineInspMetricConfig'
        'PlatformCachePartition'
        'PlatformEventChannel'
        'PlatformEventChannelMember'
        'PlatformEventSubscriberConfig'
        'PolicyRuleDefinition'
        'PolicyRuleDefinitionSet'
        'Portal'
        'PortalDelegablePermissionSet'
        'PostTemplate'
        'PresenceDeclineReason'
        'PresenceUserConfig'
        'PricingActionParameters'
        'PricingRecipe'
        'ProcedurePlanDefinition'
        'ProcessFlowMigration'
        'ProductAttrDisplayConfig'
        'ProductAttributeSet'
        'ProductSpecificationRecType'
        'ProductSpecificationType'
        'ProductSpecificationTypeDefinition'
        'Profile'
        'ProfilePasswordPolicy'
        'ProfileSessionSetting'
        'Prompt'
        'PublicKeyCertificate'
        'PublicKeyCertificateSet'
        'Queue'
        'QueueRoutingConfig'
        'QuickAction'
        'RecAlrtDataSrcExpSetDef'
        'RecommendationStrategy'
        'RecordActionDeployment'
        'RecordAggregationDefinition'
        'RecordAlertCategory'
        'RecordAlertDataSource'
        'RecordAlertTemplate'
        'RecordType'
        'RedirectWhitelistUrl'
        'ReferencedDashboard'
        'ReferralIntakeConfiguration'
        'RegisteredExternalService'
        'RelatedRecordAssocCriteria'
        'RelationshipGraphDefinition'
        'RemoteSiteSetting'
        'Report'
        'ReportFolder'
        'ReportType'
        'RestrictionRule'
        'RetrievalSummaryDefinition'
        'Role'
        'RuleLibraryDefinition'
        'SalesAgreementSettings'
        'SamlSsoConfig'
        'SchedulingObjective'
        'SchedulingRule'
        'Scontrol'
        'ScoreCategory'
        'SearchableObjDataSyncInfo'
        'SearchCriteriaConfiguration'
        'SearchCustomization'
        'SearchOrgWideObjectConfig'
        'ServiceAISetupDefinition'
        'ServiceAISetupField'
        'ServiceChannel'
        'ServicePresenceStatus'
        'ServiceProcess'
        'Settings'
        'SharingCriteriaRule'
        'SharingGuestRule'
        'SharingOwnerRule'
        'SharingReason'
        'SharingRules'
        'SharingSet'
        'SharingTerritoryRule'
        'SiteDotCom'
        'Skill'
        'SkillType'
        'SlackApp'
        'StageAssignment'
        'StageDefinition'
        'StandardValueSet'
        'StandardValueSetTranslation'
        'StaticResource'
        'StnryAssetEnvSrcCnfg'
        'StreamingAppDataConnector'
        'SustainabilityUom'
        'SustnUomConversion'
        'SvcCatalogCategory'
        'SvcCatalogFilterCondition'
        'SvcCatalogFilterCriteria'
        'SvcCatalogFulfillmentFlow'
        'SvcCatalogItemDef'
        'SvcCatalogItemDefFiltrCrit'
        'SynonymDictionary'
        'TelemetryActionDefinition'
        'TelemetryActionDefStep'
        'TelemetryActnDefStepAttr'
        'TelemetryDefinition'
        'TelemetryDefinitionVersion'
        'Territory'
        'Territory2'
        'Territory2Model'
        'Territory2Rule'
        'Territory2Type'
        'TimelineObjectDefinition'
        'TimeSheetTemplate'
        'TopicsForObjects'
        'TransactionProcessingType'
        'TransactionSecurityPolicy'
        'Translations'
        'UIBundle'
        'UiFormatSpecificationSet'
        'UIObjectRelationConfig'
        'UiPlugin'
        'UiPreviewMessageTabDef'
        'UiViewDefinition'
        'UiWidgetBundle'
        'UserAccessPolicy'
        'UserAuthCertificate'
        'UserCriteria'
        'UserProfileSearchScope'
        'UserProvisioningConfig'
        'ValidationRule'
        'VehicleAssetEmssnSrcCnfg'
        'ViewDefinition'
        'VirtualVisitConfig'
        'VisualizationPlugin'
        'WaveAnalyticAssetCollection'
        'WaveApplication'
        'WaveComponent'
        'WaveDashboard'
        'WaveDataflow'
        'WaveDataset'
        'WaveLens'
        'WaveRecipe'
        'WaveTemplateBundle'
        'WaveXmd'
        'WebLink'
        'WebStoreBundle'
        'WebStoreTemplate'
        'Workflow'
        'WorkflowAlert'
        'WorkflowFieldUpdate'
        'WorkflowFlowAction'
        'WorkflowFlowAutomation'
        'WorkflowKnowledgePublish'
        'WorkflowOutboundMessage'
        'WorkflowRule'
        'WorkflowSend'
        'WorkflowTask'
        'WorkSkillRouting'
        'WorkSkillRoutingAttribute'
        'XOrgHub'
    )
}

#region Retrieve

function Retrieve-SalesforceComponent {
    <#
    .SYNOPSIS
    Retrieves one metadata component from an org.

    .DESCRIPTION
    Runs sf project retrieve start with --metadata Type, Type:Name or Type:Name.ChildName, or with -SourceDirectory, and returns the CLI's result as an object: status, success, done, the retrieved files (fullName, type, state and filePath of each) and any messages. The type completes from the org's metadata types and the types the CLI lists; a type in neither gives a warning but is still passed to sf. A failed retrieve throws with the CLI's message.

    It must run inside a Salesforce DX project, because the CLI writes the files into the project's package directories. If there is no sfdx-project.json in the current folder or any parent folder, it throws before calling the CLI and says how to fix it: change to a project folder, create one with New-SalesforceProject, or use Retrieve-SalesforceMetadata with a package.xml manifest, which needs no project.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project retrieve start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Type = --metadata; -Name = --metadata; -ChildName = --metadata; -SourceDirectory = --source-dir; -RootTypeWithDependencies = --root-type-with-dependencies; -TargetOrg = --target-org; -Wait = --wait; -OutputDirectory = --output-dir; -IgnoreConflicts = --ignore-conflicts.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Type
    Metadata type, for example ApexClass or CustomField. Required unless you give -SourceDirectory; completes from the org's metadata types and the types the CLI lists, and warns (without stopping) for a type in neither.

    .PARAMETER Name
    Name of the component, for example an object name for a field. Together with -Type it forms --metadata Type:Name.

    .PARAMETER ChildName
    Metadata component names to retrieve. Wildcards (`*`) supported as long as you use quotes, such as `ApexClass:MyClass*`. Passed to sf as --metadata.

    .PARAMETER SourceDirectory
    Local source folders or files whose components are retrieved from the org. Each path must exist. Use instead of -Type. Passed as one --source-dir per value.

    .PARAMETER RootTypeWithDependencies
    Metadata types to retrieve together with the components they depend on. Valid values: Bot, AiAgentDefinitionVersion. Passed as one --root-type-with-dependencies per value.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results to the terminal window. Passed to sf as --wait.

    .PARAMETER OutputDirectory
    Directory root for the retrieved source files. Passed to sf as --output-dir.

    .PARAMETER IgnoreConflicts
    Ignore conflicts and retrieve and save files to your local filesystem, even if they overwrite your local changes. Adds --ignore-conflicts.

    .EXAMPLE
    Retrieve-SalesforceComponent -Type ApexClass -Name AccountService -TargetOrg dev1
    Retrieve one class into the project.

    .EXAMPLE
    (Retrieve-SalesforceComponent -Type ApexClass -Name AccountService -TargetOrg dev1).files | Select-Object fullName, type, state, filePath
    Retrieve one class and list the files the CLI wrote.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][ArgumentCompleter({ & (Get-Module psfdx-metadata -All | Select-Object -First 1) { Complete-SalesforceMetadataType @args } @args })][string] $Type,
        [Parameter(Mandatory = $false)][string] $Name,
        [Parameter(Mandatory = $false)][string] $ChildName,
        [Parameter(Mandatory = $false)][string[]] $SourceDirectory,
        [Parameter(Mandatory = $false)][ValidateSet('Bot', 'AiAgentDefinitionVersion')][string[]] $RootTypeWithDependencies,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][switch] $IgnoreConflicts
    )

    if ($ChildName -and -not $Name) {
        throw "Specify -Name when using -ChildName."
    }

    $sourceDirs = @($SourceDirectory | Where-Object { $_ })
    if ([string]::IsNullOrWhiteSpace($Type) -and $sourceDirs.Count -eq 0) {
        throw "Specify -Type or -SourceDirectory when retrieving a component."
    }
    if ([string]::IsNullOrWhiteSpace($Type) -and $Name) {
        throw "Specify -Type when using -Name."
    }
    foreach ($dir in $sourceDirs) {
        if (-not (Test-Path -LiteralPath $dir)) { throw "Source path '$dir' does not exist." }
    }

    $arguments = @('project', 'retrieve', 'start')
    if (-not [string]::IsNullOrWhiteSpace($Type)) {
        Write-SalesforceMetadataTypeWarning -Type $Type -TargetOrg $TargetOrg
        $metadata = $Type
        if ($Name) {
            $metadata += ":$Name"
            if ($ChildName) { $metadata += ".$ChildName" }
        }
        $arguments += @('--metadata', $metadata)
    }
    foreach ($dir in $sourceDirs) { $arguments += @('--source-dir', $dir) }
    foreach ($rootType in @($RootTypeWithDependencies | Where-Object { $_ })) { $arguments += @('--root-type-with-dependencies', $rootType) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($OutputDirectory) {
        if (-not (Test-Path -Path $OutputDirectory -PathType Container)) {
            throw "Output directory '$OutputDirectory' does not exist."
        }
        $arguments += @('--output-dir', $OutputDirectory)
    }
    if ($IgnoreConflicts) { $arguments += '--ignore-conflicts' }
    $arguments += '--json'
    # Checked after the input, so a wrong -Type or path is reported first.
    if (-not (Find-SalesforceProjectFile)) {
        $here = (Get-Location).ProviderPath
        throw "Retrieve-SalesforceComponent must run inside a Salesforce DX project, but there is no sfdx-project.json in '$here' or any parent folder. Change to your project folder (Set-Location), create a project with New-SalesforceProject, or retrieve into a folder without a project with Retrieve-SalesforceMetadata -Manifest package.xml -OutputDirectory <folder>."
    }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

# Returns the path of the sfdx-project.json in the current folder or the nearest parent folder, or $null when there is none.
function Find-SalesforceProjectFile {
    [CmdletBinding()]
    Param()
    $folder = (Get-Location).ProviderPath
    while (-not [string]::IsNullOrEmpty($folder)) {
        $candidate = Join-Path $folder 'sfdx-project.json'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        $parent = Split-Path -Path $folder -Parent
        if ($parent -eq $folder) { break }
        $folder = $parent
    }
    return $null
}

function Retrieve-SalesforceMetadata {
    <#
    .SYNOPSIS
    Retrieves the metadata a manifest lists, as a package, into a folder.

    .DESCRIPTION
    Runs sf project retrieve start with --manifest and --target-metadata-dir, optionally unzipped. Both the manifest file and the output folder must exist.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project retrieve start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Manifest = --manifest; -OutputDirectory = --target-metadata-dir; -Wait = --wait; -Unzip = --unzip; -SinglePackage = --single-package; -ZipFileName = --zip-file-name; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Manifest
    File path for the manifest (package.xml) that specifies the components to retrieve. Passed to sf as --manifest. Required.

    .PARAMETER OutputDirectory
    Folder that receives the retrieved package. Passed as --target-metadata-dir. Required.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results to the terminal window. Passed to sf as --wait.

    .PARAMETER Unzip
    Extract the retrieved zip. Passed as --unzip.

    .PARAMETER SinglePackage
    Treat the manifest as a single package (the retrieved zip holds one package folder). Adds --single-package.

    .PARAMETER ZipFileName
    File name of the retrieved zip. Passed as --zip-file-name. The CLI uses unpackaged.zip when omitted.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Retrieve-SalesforceMetadata -Manifest manifest/package.xml -OutputDirectory .\retrieved -Unzip -TargetOrg dev1
    Retrieve and unzip.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Manifest,
        [Parameter(Mandatory = $true)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $Unzip,
        [Parameter(Mandatory = $false)][switch] $SinglePackage,
        [Parameter(Mandatory = $false)][string] $ZipFileName,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    if (-not (Test-Path -Path $Manifest -PathType Leaf)) {
        throw "Manifest file '$Manifest' does not exist."
    }
    if (-not (Test-Path -Path $OutputDirectory -PathType Container)) {
        throw "Output directory '$OutputDirectory' does not exist."
    }

    $arguments = @('project', 'retrieve', 'start', '--manifest', $Manifest)
    $arguments += @('--target-metadata-dir', $OutputDirectory)
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($Unzip) { $arguments += '--unzip' }
    if ($SinglePackage) { $arguments += '--single-package' }
    if ($ZipFileName) { $arguments += @('--zip-file-name', $ZipFileName) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
}

function Retrieve-SalesforcePackage {
    <#
    .SYNOPSIS
    Retrieves a package's metadata into a folder.

    .DESCRIPTION
    Runs sf project retrieve start with --package-name and --output-dir. The output folder must exist.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project retrieve start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Name = --package-name; -OutputDirectory = --output-dir; -Wait = --wait; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Name
    Name of the package to retrieve. Passed as --package-name. Required.

    .PARAMETER OutputDirectory
    Directory root for the retrieved source files. Passed to sf as --output-dir. Required.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results to the terminal window. Passed to sf as --wait.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Retrieve-SalesforcePackage -Name MyPackage -OutputDirectory .\pkg -TargetOrg dev1
    Retrieve one package.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    if (-not (Test-Path -Path $OutputDirectory -PathType Container)) {
        throw "Output directory '$OutputDirectory' does not exist."
    }

    $arguments = @('project', 'retrieve', 'start', '--package-name', $Name)
    $arguments += @('--output-dir', $OutputDirectory)
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
}

function Retrieve-SalesforceField {
    <#
    .SYNOPSIS
    Retrieves one custom field into the project.

    .DESCRIPTION
    A shortcut for Retrieve-SalesforceComponent -Type CustomField with the object as the name and the field as the child name.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Retrieve-SalesforceComponent. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER ObjectName
    API name of the object that holds the field. Required.

    .PARAMETER FieldName
    API name of the field, for example Rating__c. Required.

    .PARAMETER TargetOrg
    Username or alias of the org. If omitted, the Salesforce CLI uses the default target org.

    .EXAMPLE
    Retrieve-SalesforceField -ObjectName Account -FieldName Rating__c -TargetOrg dev1
    Retrieve Account.Rating__c.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $ObjectName,
        [Parameter(Mandatory = $true)][string] $FieldName,
        [Parameter(Mandatory = $false)][string] $TargetOrg)
    Retrieve-SalesforceComponent -Type 'CustomField' -Name $ObjectName -ChildName $FieldName -TargetOrg $TargetOrg
}

function Retrieve-SalesforceValidationRule {
    <#
    .SYNOPSIS
    Retrieves one validation rule into the project.

    .DESCRIPTION
    A shortcut for Retrieve-SalesforceComponent -Type ValidationRule with the object and rule name combined.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Retrieve-SalesforceComponent. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER ObjectName
    API name of the object that holds the rule. Required.

    .PARAMETER RuleName
    Name of the validation rule. Required.

    .PARAMETER TargetOrg
    Username or alias of the org. If omitted, the Salesforce CLI uses the default target org.

    .EXAMPLE
    Retrieve-SalesforceValidationRule -ObjectName Account -RuleName Require_Name -TargetOrg dev1
    Retrieve one rule.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $ObjectName,
        [Parameter(Mandatory = $true)][string] $RuleName,
        [Parameter(Mandatory = $false)][string] $TargetOrg)
    Retrieve-SalesforceComponent -Type 'ValidationRule' -Name $ObjectName -ChildName $RuleName -TargetOrg $TargetOrg
}

function Retrieve-SalesforceOrg {
    <#
    .SYNOPSIS
    Retrieves all the metadata of an org into the project.

    .DESCRIPTION
    Runs two commands. First sf project generate manifest --from-org --name=allMetadata --output-dir . writes allMetadata.xml in the current folder; then sf project retrieve start --manifest allMetadata.xml retrieves everything it lists. This can take a long time on a large org.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project generate manifest (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Command run: sf project retrieve start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -TargetOrg = --from-org (sf project generate manifest) and --target-org (sf project retrieve start); -IncludePackages = --include-packages=unlocked.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER TargetOrg
    Username or alias of the org to retrieve from. Passed as --from-org to sf project generate manifest and as --target-org to sf project retrieve start. If omitted, the CLI uses the default target org.

    .PARAMETER IncludePackages
    Also include the org's unlocked package contents. psfdx passes --include-packages=unlocked. Use New-SalesforceManifest for managed packages.

    .EXAMPLE
    Retrieve-SalesforceOrg -TargetOrg dev1
    Write allMetadata.xml and retrieve all metadata.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][switch] $IncludePackages
    )

    $arguments = @('project', 'generate', 'manifest')
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) {
        $arguments += @('--from-org', $TargetOrg)
    }
    $arguments += '--name=allMetadata'
    $arguments += @('--output-dir', '.')
    if ($IncludePackages) { $arguments += '--include-packages=unlocked' }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams

    $arguments = @('project', 'retrieve', 'start')
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) {
        $arguments += @('--target-org', $TargetOrg)
    }
    $arguments += @('--manifest', 'allMetadata.xml')
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
}

#endregion

#region Deploy

function Deploy-SalesforceComponent {
    <#
    .SYNOPSIS
    Deploys one metadata component, or a source path, to an org.

    .DESCRIPTION
    Runs sf project deploy start with --metadata Type:Name or --source-dir, with optional test level and tests. -DryRun adds --dry-run, which validates without deploying, so only a real deployment is confirmed. Supports -WhatIf and -Confirm (no prompt by default).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Type = --metadata; -Name = --metadata; -SourceDirectory = --source-dir; -IgnoreConflicts = --ignore-conflicts; -IgnoreWarnings = --ignore-warnings; -IgnoreErrors = --ignore-errors; -Wait = --wait; -TestLevel = --test-level; -Tests = --tests; -Async = --async; -CoverageFormatters = --coverage-formatters; -Junit = --junit; -ResultsDirectory = --results-dir; -DryRun = --dry-run; -ConciseResults = --concise; -DetailedResults = --verbose; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Type
    Metadata type, for example ApexClass or RecordType. Completes from the org's metadata types and the types the CLI lists; a type in neither gives a warning but is still passed. Needed unless -SourceDirectory is given. Passed to sf as --metadata.

    .PARAMETER Name
    Name of the component. Needs -Type. Passed as --metadata Type:Name.

    .PARAMETER SourceDirectory
    Path to the local source files to deploy. Passed to sf as --source-dir.

    .PARAMETER IgnoreConflicts
    Ignore conflicts and deploy local files, even if they overwrite changes in the org. Adds --ignore-conflicts.

    .PARAMETER IgnoreWarnings
    Ignore warnings and allow a deployment to complete successfully. Adds --ignore-warnings.

    .PARAMETER IgnoreErrors
    Ignore any errors and don't roll back deployment. Adds --ignore-errors.

    .PARAMETER Wait
    Number of minutes to wait for command to complete and display results. Passed to sf as --wait.

    .PARAMETER TestLevel
    How tests run. psfdx level names are translated to the CLI's (see the value mapping). Passed to sf as --test-level. Default: NoTests. Valid values: NoTests, SpecificTests, ReferencedTests, TestsInFolder, TestsInOrg, TestsInOrgAndPackages, RelevantTests. Value mapping to the CLI: NoTests = NoTestRun, SpecificTests = RunSpecifiedTests, ReferencedTests = RunSpecifiedTests, TestsInFolder = RunSpecifiedTests, TestsInOrg = RunLocalTests, TestsInOrgAndPackages = RunAllTestsInOrg, RelevantTests = RunRelevantTests. Production orgs reject NoTests (NoTestRun), so pass TestsInOrg, SpecificTests or another level when deploying to production. SpecificTests needs -Tests; ReferencedTests and TestsInFolder find the tests from -SourceDirectory.

    .PARAMETER Tests
    Test classes to run for -TestLevel SpecificTests. Passed as one --tests per name.

    .PARAMETER Async
    Start the deployment and return without waiting for it (use Get-SalesforceDeployStatus or Resume-SalesforceDeploy later). Adds --async.

    .PARAMETER CoverageFormatters
    Format of the code coverage results written to the results folder. Valid values: clover, cobertura, html-spa, html, json, json-summary, lcovonly, none, teamcity, text, text-summary. Passed as one --coverage-formatters per value.

    .PARAMETER Junit
    Also write JUnit test results. Adds --junit.

    .PARAMETER ResultsDirectory
    Folder that receives the test and coverage results. Passed as --results-dir.

    .PARAMETER DryRun
    Validate only. Passed as --dry-run; nothing is deployed.

    .PARAMETER ConciseResults
    Show concise output of the deploy result. Adds --concise.

    .PARAMETER DetailedResults
    Show verbose output of the deploy result. Adds --verbose.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Deploy-SalesforceComponent -Type ApexClass -Name AccountService -TargetOrg dev1 -WhatIf
    Preview deploying one class.

    .EXAMPLE
    Deploy-SalesforceComponent -SourceDirectory force-app -TestLevel TestsInOrg -DryRun -TargetOrg uat
    Validate a deployment with all local tests, deploying nothing.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    Param(
        [Parameter(Mandatory = $false)][ArgumentCompleter({ & (Get-Module psfdx-metadata -All | Select-Object -First 1) { Complete-SalesforceMetadataType @args } @args })][string] $Type,
        [Parameter(Mandatory = $false)][string] $Name,
        [Parameter(Mandatory = $false)][string] $SourceDirectory,
        [Parameter(Mandatory = $false)][switch] $IgnoreConflicts,
        [Parameter(Mandatory = $false)][switch] $IgnoreWarnings,
        [Parameter(Mandatory = $false)][switch] $IgnoreErrors,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][ValidateSet(
            'NoTests',
            'SpecificTests',
            'ReferencedTests',
            'TestsInFolder',
            'TestsInOrg',
            'TestsInOrgAndPackages',
            'RelevantTests')][string] $TestLevel = 'NoTests',
        [Parameter(Mandatory = $false)][string[]] $Tests,
        [Parameter(Mandatory = $false)][switch] $Async,
        [Parameter(Mandatory = $false)][ValidateSet('clover', 'cobertura', 'html-spa', 'html', 'json', 'json-summary', 'lcovonly', 'none', 'teamcity', 'text', 'text-summary')][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory,
        [Parameter(Mandatory = $false)][switch] $DryRun,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][switch] $DetailedResults,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    if ($ConciseResults -and $DetailedResults) {
        throw "Specify only one of -ConciseResults or -DetailedResults."
    }
    Test-SalesforceDeployWaitParams -HasWait ($PSBoundParameters.ContainsKey('Wait')) -Async ([bool]$Async)

    if (-not $Type -and -not $SourceDirectory) {
        throw "Specify -Type or -SourceDirectory when deploying metadata."
    }

    if (-not $Type -and $Name) {
        throw "Specify -Type when using -Name."
    }

    if ($Type) { Write-SalesforceMetadataTypeWarning -Type $Type -TargetOrg $TargetOrg }

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')

    $arguments = @('project', 'deploy', 'start')
    if ($Type) {
        $metadata = $Type
        if ($Name) { $metadata += ":$Name" }
        $arguments += @('--metadata', $metadata)
    }
    if ($SourceDirectory) {
        if (-not (Test-Path -LiteralPath $SourceDirectory)) {
            throw "Source path '$SourceDirectory' does not exist."
        }
        $arguments += @('--source-dir', $SourceDirectory)
    }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($IgnoreConflicts) { $arguments += '--ignore-conflicts' }
    if ($IgnoreWarnings) { $arguments += '--ignore-warnings' }
    if ($IgnoreErrors) { $arguments += '--ignore-errors' }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }

    $arguments += Get-SalesforceApexCliTestArguments @commonParams -SourceDirectory $SourceDirectory -TestLevel $TestLevel -Tests $Tests

    if ($Async) { $arguments += '--async' }
    $arguments += Get-SalesforceDeployReportArguments -CoverageFormatters $CoverageFormatters -Junit:$Junit -ResultsDirectory $ResultsDirectory
    if ($DryRun) { $arguments += '--dry-run' }
    if ($ConciseResults) { $arguments += '--concise' }
    if ($DetailedResults) { $arguments += '--verbose' }
    $arguments += '--json'
    # A dry run (--dry-run) deploys nothing, so only a real deployment needs confirming.
    $what = @($Type, $Name, $SourceDirectory | Where-Object { $_ }) -join ' '
    if (-not $DryRun -and -not $PSCmdlet.ShouldProcess("$what to the org", 'Deploy metadata')) { return }
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Deploy-SalesforceMetadata {
    <#
    .SYNOPSIS
    Deploys metadata described by a manifest or a metadata folder.

    .DESCRIPTION
    Runs sf project deploy start with --manifest, --metadata-dir or --single-package. Give exactly one of -Manifest, -InputDirectory and -ManifestPackage. Supports -WhatIf and -Confirm (no prompt by default).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy start (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Manifest = --manifest; -InputDirectory = --metadata-dir; -ManifestPackage = --single-package; -TargetOrg = --target-org; -IgnoreConflicts = --ignore-conflicts; -IgnoreWarnings = --ignore-warnings; -IgnoreErrors = --ignore-errors; -PreDestructiveChanges = --pre-destructive-changes; -PostDestructiveChanges = --post-destructive-changes; -PurgeOnDelete = --purge-on-delete; -Async = --async; -CoverageFormatters = --coverage-formatters; -Junit = --junit; -ResultsDirectory = --results-dir.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Manifest
    Path of package.xml. Passed as --manifest.

    .PARAMETER InputDirectory
    Folder of metadata in metadata (mdapi) format. Passed as --metadata-dir.

    .PARAMETER ManifestPackage
    Treat the metadata directory as a single package. Passed as --single-package.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .PARAMETER IgnoreConflicts
    Ignore conflicts and deploy local files, even if they overwrite changes in the org. Adds --ignore-conflicts.

    .PARAMETER IgnoreWarnings
    Ignore warnings and allow a deployment to complete successfully. Adds --ignore-warnings.

    .PARAMETER IgnoreErrors
    Ignore any errors and don't roll back deployment. Adds --ignore-errors.

    .PARAMETER PreDestructiveChanges
    Path of a destructiveChangesPre.xml file; the components it lists are deleted before the deploy. The file must exist. Passed as --pre-destructive-changes.

    .PARAMETER PostDestructiveChanges
    Path of a destructiveChangesPost.xml file; the components it lists are deleted after the deploy. The file must exist. Passed as --post-destructive-changes.

    .PARAMETER PurgeOnDelete
    Delete the destructive-changes components permanently instead of keeping them in the Recycle Bin. Needs -PreDestructiveChanges or -PostDestructiveChanges. Adds --purge-on-delete.

    .PARAMETER Async
    Start the deployment and return without waiting for it (use Get-SalesforceDeployStatus or Resume-SalesforceDeploy later). Adds --async.

    .PARAMETER CoverageFormatters
    Format of the code coverage results written to the results folder. Valid values: clover, cobertura, html-spa, html, json, json-summary, lcovonly, none, teamcity, text, text-summary. Passed as one --coverage-formatters per value.

    .PARAMETER Junit
    Also write JUnit test results. Adds --junit.

    .PARAMETER ResultsDirectory
    Folder that receives the test and coverage results. Passed as --results-dir.

    .EXAMPLE
    Deploy-SalesforceMetadata -Manifest manifest/package.xml -TargetOrg dev1 -WhatIf
    Preview deploying a manifest.

    .EXAMPLE
    Deploy-SalesforceMetadata -Manifest manifest/package.xml -PostDestructiveChanges manifest/destructiveChangesPost.xml -TargetOrg dev1
    Deploy a manifest, then delete the components listed in the destructive changes file.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    Param(
        [Parameter(Mandatory = $false)][string] $Manifest,
        [Parameter(Mandatory = $false)][string] $InputDirectory,
        [Parameter(Mandatory = $false)][switch] $ManifestPackage,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][switch] $IgnoreConflicts,
        [Parameter(Mandatory = $false)][switch] $IgnoreWarnings,
        [Parameter(Mandatory = $false)][switch] $IgnoreErrors,
        [Parameter(Mandatory = $false)][string] $PreDestructiveChanges,
        [Parameter(Mandatory = $false)][string] $PostDestructiveChanges,
        [Parameter(Mandatory = $false)][switch] $PurgeOnDelete,
        [Parameter(Mandatory = $false)][switch] $Async,
        [Parameter(Mandatory = $false)][ValidateSet('clover', 'cobertura', 'html-spa', 'html', 'json', 'json-summary', 'lcovonly', 'none', 'teamcity', 'text', 'text-summary')][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory
    )

    $optionsProvided = 0
    if ($Manifest) { $optionsProvided++ }
    if ($InputDirectory) { $optionsProvided++ }
    if ($ManifestPackage) { $optionsProvided++ }
    if ($optionsProvided -ne 1) {
        throw "Specify exactly one of -Manifest, -InputDirectory, or -ManifestPackage."
    }

    if ($Manifest -and -not (Test-Path -Path $Manifest -PathType Leaf)) {
        throw "Manifest file '$Manifest' does not exist."
    }
    if ($InputDirectory -and -not (Test-Path -Path $InputDirectory -PathType Container)) {
        throw "Input directory '$InputDirectory' does not exist."
    }

    $arguments = @('project', 'deploy', 'start')
    if ($Manifest) { $arguments += @('--manifest', $Manifest) }
    if ($InputDirectory) { $arguments += @('--metadata-dir', $InputDirectory) }
    if ($ManifestPackage) { $arguments += '--single-package' }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($IgnoreConflicts) { $arguments += '--ignore-conflicts' }
    if ($IgnoreWarnings) { $arguments += '--ignore-warnings' }
    if ($IgnoreErrors) { $arguments += '--ignore-errors' }
    $arguments += Get-SalesforceDestructiveChangeArguments -PreDestructiveChanges $PreDestructiveChanges -PostDestructiveChanges $PostDestructiveChanges -PurgeOnDelete:$PurgeOnDelete
    if ($Async) { $arguments += '--async' }
    $arguments += Get-SalesforceDeployReportArguments -CoverageFormatters $CoverageFormatters -Junit:$Junit -ResultsDirectory $ResultsDirectory
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    $what = @($Manifest, $InputDirectory | Where-Object { $_ }) -join ' '
    if ($ManifestPackage) { $what = 'the manifest package' }
    if (-not $PSCmdlet.ShouldProcess("$what to the org", 'Deploy metadata')) { return }
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

#endregion

#region Deploy lifecycle

function Get-SalesforceDeployReportArguments {
    # Private: the --coverage-formatters, --junit and --results-dir flags that deploy start, validate, report and resume share.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory
    )
    $arguments = @()
    foreach ($formatter in @($CoverageFormatters | Where-Object { $_ })) { $arguments += @('--coverage-formatters', $formatter) }
    if ($Junit) { $arguments += '--junit' }
    if ($ResultsDirectory) { $arguments += @('--results-dir', $ResultsDirectory) }
    return $arguments
}

function Get-SalesforceDestructiveChangeArguments {
    # Private: the --pre-destructive-changes, --post-destructive-changes and --purge-on-delete flags of deploy start and validate.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $PreDestructiveChanges,
        [Parameter(Mandatory = $false)][string] $PostDestructiveChanges,
        [Parameter(Mandatory = $false)][switch] $PurgeOnDelete
    )
    $arguments = @()
    if ($PreDestructiveChanges) {
        if (-not (Test-Path -LiteralPath $PreDestructiveChanges -PathType Leaf)) { throw "Pre-destructive changes file '$PreDestructiveChanges' does not exist." }
        $arguments += @('--pre-destructive-changes', $PreDestructiveChanges)
    }
    if ($PostDestructiveChanges) {
        if (-not (Test-Path -LiteralPath $PostDestructiveChanges -PathType Leaf)) { throw "Post-destructive changes file '$PostDestructiveChanges' does not exist." }
        $arguments += @('--post-destructive-changes', $PostDestructiveChanges)
    }
    if ($PurgeOnDelete) {
        if (-not $PreDestructiveChanges -and -not $PostDestructiveChanges) { throw "-PurgeOnDelete needs -PreDestructiveChanges or -PostDestructiveChanges." }
        $arguments += '--purge-on-delete'
    }
    return $arguments
}

function Get-SalesforceDeployJobParams {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $JobId,
        [Parameter(Mandatory = $false)][switch] $UseMostRecent
    )

    if ($JobId -and $UseMostRecent) {
        throw "Specify only one of -JobId or -UseMostRecent."
    }
    if (-not $JobId -and -not $UseMostRecent) {
        throw "Specify -JobId or -UseMostRecent."
    }
    if ($JobId) {
        if ($JobId -notmatch '^0Af[a-zA-Z0-9]{12}([a-zA-Z0-9]{3})?\z') {
            throw "Job ID '$JobId' is not a valid deploy job ID. Expected a 15 or 18 character ID starting with 0Af."
        }
        return @('--job-id', $JobId)
    }
    return @('--use-most-recent')
}

function Test-SalesforceDeployWaitParams {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][bool] $HasWait,
        [Parameter(Mandatory = $false)][bool] $Async
    )
    if ($HasWait -and $Async) {
        throw "Specify only one of -Wait or -Async."
    }
}

function Test-SalesforceDeployResultOptions {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][bool] $ConciseResults,
        [Parameter(Mandatory = $false)][bool] $DetailedResults
    )
    if ($ConciseResults -and $DetailedResults) {
        throw "Specify only one of -ConciseResults or -DetailedResults."
    }
}

function Test-SalesforceValidDeployWait {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][int] $Wait
    )
    if ($Wait -lt 0) {
        throw "-Wait must be zero or greater (minutes)."
    }
}

function Test-SalesforceDeploy {
    <#
    .SYNOPSIS
    Validates a deployment, running tests, without deploying it.

    .DESCRIPTION
    Runs sf project deploy validate. Nothing is deployed; a passing validation can be released later with Start-SalesforceQuickDeploy. The test level must run tests (NoTests is not offered).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy validate (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Manifest = --manifest; -SourceDirectory = --source-dir; -InputDirectory = --metadata-dir; -Metadata = --metadata; -PreDestructiveChanges = --pre-destructive-changes; -PostDestructiveChanges = --post-destructive-changes; -PurgeOnDelete = --purge-on-delete; -CoverageFormatters = --coverage-formatters; -Junit = --junit; -ResultsDirectory = --results-dir; -ManifestPackage = --single-package; -TestLevel = --test-level; -Tests = --tests; -IgnoreWarnings = --ignore-warnings; -Wait = --wait; -Async = --async; -ConciseResults = --concise; -DetailedResults = --verbose; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Manifest
    Full file path for manifest (package.xml) of components to validate for deployment. Passed to sf as --manifest.

    .PARAMETER SourceDirectory
    Path to the local source files to validate for deployment. Passed to sf as --source-dir.

    .PARAMETER InputDirectory
    Root of directory or zip file of metadata formatted files to deploy. Passed to sf as --metadata-dir.

    .PARAMETER Metadata
    Metadata components to validate, such as ApexClass:MyClass. Use instead of -Manifest, -SourceDirectory and -InputDirectory. Passed as one --metadata per value.

    .PARAMETER PreDestructiveChanges
    Path of a destructiveChangesPre.xml file; the components it lists are deleted before the deploy. The file must exist. Passed as --pre-destructive-changes.

    .PARAMETER PostDestructiveChanges
    Path of a destructiveChangesPost.xml file; the components it lists are deleted after the deploy. The file must exist. Passed as --post-destructive-changes.

    .PARAMETER PurgeOnDelete
    Delete the destructive-changes components permanently instead of keeping them in the Recycle Bin. Needs -PreDestructiveChanges or -PostDestructiveChanges. Adds --purge-on-delete.

    .PARAMETER CoverageFormatters
    Format of the code coverage results written to the results folder. Valid values: clover, cobertura, html-spa, html, json, json-summary, lcovonly, none, teamcity, text, text-summary. Passed as one --coverage-formatters per value.

    .PARAMETER Junit
    Also write JUnit test results. Adds --junit.

    .PARAMETER ResultsDirectory
    Folder that receives the test and coverage results. Passed as --results-dir.
    .PARAMETER ManifestPackage
    Indicates that the metadata zip file points to a directory structure for a single package. Adds --single-package.

    .PARAMETER TestLevel
    Deployment Apex testing level. Passed to sf as --test-level. Default: TestsInOrg. Valid values: SpecificTests, ReferencedTests, TestsInFolder, TestsInOrg, TestsInOrgAndPackages, RelevantTests. NoTests is not offered, because a validation is a check that tests pass. Value mapping to the CLI: SpecificTests = RunSpecifiedTests, ReferencedTests = RunSpecifiedTests, TestsInFolder = RunSpecifiedTests, TestsInOrg = RunLocalTests, TestsInOrgAndPackages = RunAllTestsInOrg, RelevantTests = RunRelevantTests.

    .PARAMETER Tests
    Apex test classes to run with -TestLevel SpecificTests. Passed as one --tests per name.

    .PARAMETER IgnoreWarnings
    Ignore warnings and allow a deployment to complete successfully. Adds --ignore-warnings.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results. Passed to sf as --wait.

    .PARAMETER Async
    Run the command asynchronously. Adds --async.

    .PARAMETER ConciseResults
    Show concise output of the validation result. Adds --concise.

    .PARAMETER DetailedResults
    Show verbose output of the validation result. Adds --verbose.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Test-SalesforceDeploy -SourceDirectory force-app -TestLevel TestsInOrg -TargetOrg prod
    Validate against production with all local tests.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $Manifest,
        [Parameter(Mandatory = $false)][string] $SourceDirectory,
        [Parameter(Mandatory = $false)][string] $InputDirectory,
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][string] $PreDestructiveChanges,
        [Parameter(Mandatory = $false)][string] $PostDestructiveChanges,
        [Parameter(Mandatory = $false)][switch] $PurgeOnDelete,
        [Parameter(Mandatory = $false)][ValidateSet('clover', 'cobertura', 'html-spa', 'html', 'json', 'json-summary', 'lcovonly', 'none', 'teamcity', 'text', 'text-summary')][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory,
        [Parameter(Mandatory = $false)][switch] $ManifestPackage,
        [Parameter(Mandatory = $false)][ValidateSet(
            'SpecificTests',
            'ReferencedTests',
            'TestsInFolder',
            'TestsInOrg',
            'TestsInOrgAndPackages',
            'RelevantTests')][string] $TestLevel = 'TestsInOrg',
        [Parameter(Mandatory = $false)][string[]] $Tests,
        [Parameter(Mandatory = $false)][switch] $IgnoreWarnings,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $Async,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][switch] $DetailedResults,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $optionsProvided = 0
    if ($Manifest) { $optionsProvided++ }
    if ($SourceDirectory) { $optionsProvided++ }
    if ($InputDirectory) { $optionsProvided++ }
    if (@($Metadata | Where-Object { $_ }).Count -gt 0) { $optionsProvided++ }
    if ($optionsProvided -ne 1) {
        throw "Specify exactly one of -Manifest, -SourceDirectory, -InputDirectory, or -Metadata."
    }
    if ($ManifestPackage -and -not $InputDirectory) {
        throw "-ManifestPackage can only be used with -InputDirectory."
    }
    Test-SalesforceDeployResultOptions -ConciseResults ([bool]$ConciseResults) -DetailedResults ([bool]$DetailedResults)
    Test-SalesforceDeployWaitParams -HasWait ($PSBoundParameters.ContainsKey('Wait')) -Async ([bool]$Async)
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    if ($Manifest -and -not (Test-Path -LiteralPath $Manifest -PathType Leaf)) {
        throw "Manifest file '$Manifest' does not exist."
    }
    if ($SourceDirectory -and -not (Test-Path -LiteralPath $SourceDirectory)) {
        throw "Source path '$SourceDirectory' does not exist."
    }
    if ($InputDirectory) {
        if (-not (Test-Path -LiteralPath $InputDirectory)) {
            throw "Input path '$InputDirectory' does not exist."
        }
        if (-not (Test-Path -LiteralPath $InputDirectory -PathType Container)) {
            $inputExtension = [System.IO.Path]::GetExtension($InputDirectory)
            if (-not [string]::Equals($inputExtension, '.zip', [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Input path '$InputDirectory' must be a directory or a .zip file."
            }
        }
    }

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters

    $arguments = @('project', 'deploy', 'validate')
    if ($Manifest) { $arguments += @('--manifest', $Manifest) }
    if ($SourceDirectory) { $arguments += @('--source-dir', $SourceDirectory) }
    if ($InputDirectory) { $arguments += @('--metadata-dir', $InputDirectory) }
    foreach ($component in @($Metadata | Where-Object { $_ })) { $arguments += @('--metadata', $component) }
    if ($ManifestPackage) { $arguments += '--single-package' }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($IgnoreWarnings) { $arguments += '--ignore-warnings' }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($Async) { $arguments += '--async' }
    $arguments += Get-SalesforceDestructiveChangeArguments -PreDestructiveChanges $PreDestructiveChanges -PostDestructiveChanges $PostDestructiveChanges -PurgeOnDelete:$PurgeOnDelete
    $arguments += Get-SalesforceDeployReportArguments -CoverageFormatters $CoverageFormatters -Junit:$Junit -ResultsDirectory $ResultsDirectory
    $arguments += Get-SalesforceApexCliTestArguments @commonParams -SourceDirectory $SourceDirectory -TestLevel $TestLevel -Tests $Tests
    if ($ConciseResults) { $arguments += '--concise' }
    if ($DetailedResults) { $arguments += '--verbose' }
    $arguments += '--json'
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Start-SalesforceQuickDeploy {
    <#
    .SYNOPSIS
    Deploys a validated deployment without running the tests again.

    .DESCRIPTION
    Runs sf project deploy quick for the validation job ID (or the most recent with -UseMostRecent). The validation must have passed recently. Asks for confirmation and supports -WhatIf.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy quick (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -JobId = --job-id; -Wait = --wait; -Async = --async; -ConciseResults = --concise; -DetailedResults = --verbose; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER JobId
    Job ID of the deployment you want to quick deploy. Passed to sf as --job-id.

    .PARAMETER UseMostRecent
    Use the validation the CLI ran most recently. Use instead of -JobId.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results. Passed to sf as --wait.

    .PARAMETER Async
    Run the command asynchronously. Adds --async.

    .PARAMETER ConciseResults
    Show concise output of the deploy result. Adds --concise.

    .PARAMETER DetailedResults
    Show verbose output of the deploy result. Adds --verbose.

    .PARAMETER TargetOrg
    Username or alias of the target org. Passed to sf as --target-org.

    .EXAMPLE
    Start-SalesforceQuickDeploy -JobId 0Af000000000001AAA -TargetOrg prod -WhatIf
    Preview the quick deploy.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $false)][string] $JobId,
        [Parameter(Mandatory = $false)][switch] $UseMostRecent,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $Async,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][switch] $DetailedResults,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $jobParams = Get-SalesforceDeployJobParams -JobId $JobId -UseMostRecent:$UseMostRecent
    Test-SalesforceDeployResultOptions -ConciseResults ([bool]$ConciseResults) -DetailedResults ([bool]$DetailedResults)
    Test-SalesforceDeployWaitParams -HasWait ($PSBoundParameters.ContainsKey('Wait')) -Async ([bool]$Async)
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    $arguments = @('project', 'deploy', 'quick') + $jobParams
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($Async) { $arguments += '--async' }
    if ($ConciseResults) { $arguments += '--concise' }
    if ($DetailedResults) { $arguments += '--verbose' }
    $arguments += '--json'

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    $target = if ($JobId) { $JobId } else { 'most recent validated deployment' }
    if ($PSCmdlet.ShouldProcess($target, 'Quick deploy validated deployment')) {
        $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        return Show-SalesforceResult -Result $result
    }
}

function Get-SalesforceDeployStatus {
    <#
    .SYNOPSIS
    Reports the status of a deployment.

    .DESCRIPTION
    Runs sf project deploy report for a job ID, or for the most recent deployment with -UseMostRecent. Give one of the two. With -Wait the CLI keeps polling.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy report (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -JobId = --job-id; -Wait = --wait; -TargetOrg = --target-org; -CoverageFormatters = --coverage-formatters; -Junit = --junit; -ResultsDirectory = --results-dir.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER JobId
    Job ID of the deploy operation you want to check the status of. Passed to sf as --job-id.

    .PARAMETER UseMostRecent
    Report on the deployment the CLI started most recently. Use instead of -JobId.

    .PARAMETER Wait
    Number of minutes to wait for command to complete and display results. Passed to sf as --wait.

    .PARAMETER TargetOrg
    Username or alias of the target org. Passed to sf as --target-org.

    .PARAMETER CoverageFormatters
    Format of the code coverage results written to the results folder. Valid values: clover, cobertura, html-spa, html, json, json-summary, lcovonly, none, teamcity, text, text-summary. Passed as one --coverage-formatters per value.

    .PARAMETER Junit
    Also write JUnit test results. Adds --junit.

    .PARAMETER ResultsDirectory
    Folder that receives the test and coverage results. Passed as --results-dir.
    .EXAMPLE
    Get-SalesforceDeployStatus -UseMostRecent -TargetOrg dev1
    Status of the last deployment.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $JobId,
        [Parameter(Mandatory = $false)][switch] $UseMostRecent,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][ValidateSet('clover', 'cobertura', 'html-spa', 'html', 'json', 'json-summary', 'lcovonly', 'none', 'teamcity', 'text', 'text-summary')][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory
    )

    $jobParams = Get-SalesforceDeployJobParams -JobId $JobId -UseMostRecent:$UseMostRecent
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    $arguments = @('project', 'deploy', 'report') + $jobParams
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    $arguments += Get-SalesforceDeployReportArguments -CoverageFormatters $CoverageFormatters -Junit:$Junit -ResultsDirectory $ResultsDirectory
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Resume-SalesforceDeploy {
    <#
    .SYNOPSIS
    Resumes watching a deployment that is still running.

    .DESCRIPTION
    Runs sf project deploy resume for a job ID, or the most recent one with -UseMostRecent. The CLI finds the org from its record of the job, so there is no -TargetOrg.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy resume (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -JobId = --job-id; -Wait = --wait; -ConciseResults = --concise; -DetailedResults = --verbose; -CoverageFormatters = --coverage-formatters; -Junit = --junit; -ResultsDirectory = --results-dir.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER JobId
    Job ID of the deploy operation you want to resume. Passed to sf as --job-id.

    .PARAMETER UseMostRecent
    Resume the deployment the CLI started most recently. Use instead of -JobId.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results. Passed to sf as --wait.

    .PARAMETER ConciseResults
    Show concise output of the deploy operation result. Adds --concise.

    .PARAMETER DetailedResults
    Show verbose output of the deploy operation result. Adds --verbose.

    .PARAMETER CoverageFormatters
    Format of the code coverage results written to the results folder. Valid values: clover, cobertura, html-spa, html, json, json-summary, lcovonly, none, teamcity, text, text-summary. Passed as one --coverage-formatters per value.

    .PARAMETER Junit
    Also write JUnit test results. Adds --junit.

    .PARAMETER ResultsDirectory
    Folder that receives the test and coverage results. Passed as --results-dir.
    .EXAMPLE
    Resume-SalesforceDeploy -UseMostRecent -Wait 10
    Wait up to ten more minutes for the last deployment.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $JobId,
        [Parameter(Mandatory = $false)][switch] $UseMostRecent,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][switch] $DetailedResults,
        [Parameter(Mandatory = $false)][ValidateSet('clover', 'cobertura', 'html-spa', 'html', 'json', 'json-summary', 'lcovonly', 'none', 'teamcity', 'text', 'text-summary')][string[]] $CoverageFormatters,
        [Parameter(Mandatory = $false)][switch] $Junit,
        [Parameter(Mandatory = $false)][string] $ResultsDirectory
    )

    $jobParams = Get-SalesforceDeployJobParams -JobId $JobId -UseMostRecent:$UseMostRecent
    Test-SalesforceDeployResultOptions -ConciseResults ([bool]$ConciseResults) -DetailedResults ([bool]$DetailedResults)
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    # sf project deploy resume has no --target-org; the org comes from the cached deployment.
    $arguments = @('project', 'deploy', 'resume') + $jobParams
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($ConciseResults) { $arguments += '--concise' }
    if ($DetailedResults) { $arguments += '--verbose' }
    $arguments += Get-SalesforceDeployReportArguments -CoverageFormatters $CoverageFormatters -Junit:$Junit -ResultsDirectory $ResultsDirectory
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Stop-SalesforceDeploy {
    <#
    .SYNOPSIS
    Cancels a deployment that is running.

    .DESCRIPTION
    Runs sf project deploy cancel for a job ID or the most recent one. Asks for confirmation and supports -WhatIf.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy cancel (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -JobId = --job-id; -Wait = --wait; -Async = --async; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER JobId
    Job ID of the deploy operation you want to cancel. Passed to sf as --job-id.

    .PARAMETER UseMostRecent
    Cancel the deployment the CLI started most recently. Use instead of -JobId.

    .PARAMETER Wait
    Number of minutes to wait for the command to complete and display results. Passed to sf as --wait.

    .PARAMETER Async
    Run the command asynchronously. Adds --async.

    .PARAMETER TargetOrg
    Username or alias of the target org. Passed to sf as --target-org.

    .EXAMPLE
    Stop-SalesforceDeploy -UseMostRecent -TargetOrg dev1 -WhatIf
    Preview the cancel.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $false)][string] $JobId,
        [Parameter(Mandatory = $false)][switch] $UseMostRecent,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $Async,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $jobParams = Get-SalesforceDeployJobParams -JobId $JobId -UseMostRecent:$UseMostRecent
    Test-SalesforceDeployWaitParams -HasWait ($PSBoundParameters.ContainsKey('Wait')) -Async ([bool]$Async)
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    $arguments = @('project', 'deploy', 'cancel') + $jobParams
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($Async) { $arguments += '--async' }
    $arguments += '--json'

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    $target = if ($JobId) { $JobId } else { 'most recent deployment' }
    if ($PSCmdlet.ShouldProcess($target, 'Cancel deployment')) {
        $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        return Show-SalesforceResult -Result $result
    }
}


function Get-SalesforceDeploySummary {
    <#
    .SYNOPSIS
    Summarises a deployment or validation in one flat object: status, counts, component failures, test failures and coverage gaps.

    .DESCRIPTION
    Runs sf project deploy report for a job ID, or the most recent job with -UseMostRecent, and returns one flat object: JobId, Status, Success, IsComplete, CheckOnly, TestLevel, RunTestsEnabled, StartDate, CompletedDate, ComponentsDeployed, ComponentErrors, ComponentsTotal, TestsCompleted, TestErrors, TestsTotal, ComponentFailures, TestFailures, CoverageWarnings, LowCoverage, ErrorMessage and Details.
    A failed deployment is summarised, not thrown: the CLI reports it with a non-zero status, and this cmdlet reads the deployment result from that report. It throws only when the report has no deployment result, for example when the job ID is unknown or the org is not authorized.
    ComponentFailures has ComponentType, FullName, FileName, LineNumber, ColumnNumber, ProblemType and Problem for each failed component. TestFailures has ClassName, MethodName, Message and StackTrace for each failed test. CoverageWarnings has Name and Message for each coverage warning the org reported. LowCoverage lists the classes and triggers in the test result's coverage below 75 percent, with Name, Type, LinesCovered, LinesNotCovered and CoveragePercent.
    IsComplete is false while the job is still queued or running; the counts are then the ones reported so far. TestLevel is filled only when the report includes one; the deployment result usually does not, so it is often $null (RunTestsEnabled says whether tests ran). Details is the CLI's complete deployment result, unchanged.
    You can also pipe in a result you already have, such as the output of Get-SalesforceDeployStatus; then no command runs.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy report (plugin @salesforce/plugin-deploy-retrieve)
        Parameter to flag: -JobId = --job-id; -UseMostRecent = --use-most-recent; -Wait = --wait; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER JobId
    ID of the deployment or validation job (0Af...). Give this or -UseMostRecent. Passed to sf as --job-id.

    .PARAMETER UseMostRecent
    Optional switch. Summarise the most recent deployment instead of a given job. Adds --use-most-recent.

    .PARAMETER Wait
    Optional. Minutes for the CLI to wait for the job to finish before reporting. Passed to sf as --wait.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .PARAMETER InputObject
    A deployment result you already have (from the pipeline). When given, no command runs. Not a CLI flag.

    .EXAMPLE
    Get-SalesforceDeploySummary -JobId 0Af000000000001AAA -TargetOrg prod
    The status, failures and coverage gaps of one deployment.

    .EXAMPLE
    (Get-SalesforceDeploySummary -UseMostRecent -TargetOrg dev1).ComponentFailures | Format-Table FullName, LineNumber, Problem
    The components that failed in the latest deployment, and why.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(DefaultParameterSetName = 'Report')]
    Param(
        [Parameter(Mandatory = $false, ParameterSetName = 'Report')][string] $JobId,
        [Parameter(Mandatory = $false, ParameterSetName = 'Report')][switch] $UseMostRecent,
        [Parameter(Mandatory = $false, ParameterSetName = 'Report')][int] $Wait,
        [Parameter(Mandatory = $false, ParameterSetName = 'Report')][string] $TargetOrg,
        [Parameter(Mandatory = $true, ParameterSetName = 'Input', ValueFromPipeline = $true)][psobject] $InputObject
    )
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Input') {
            ConvertTo-SalesforceDeploySummary -Result $InputObject
            return
        }
        $jobParams = Get-SalesforceDeployJobParams -JobId $JobId -UseMostRecent:$UseMostRecent
        if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }
        $arguments = @('project', 'deploy', 'report') + $jobParams
        if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
        if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
        $arguments += '--json'
        $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
        $raw = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        $converted = ConvertFrom-SalesforceJsonOutput -Output $raw
        $deployResult = $null
        foreach ($key in 'result', 'data') {
            $candidate = $null
            if ($null -ne $converted.PSObject.Properties[$key]) { $candidate = $converted.$key }
            if (($null -ne $candidate) -and ($null -ne $candidate.PSObject.Properties['status']) -and (($null -ne $candidate.PSObject.Properties['id']) -or ($null -ne $candidate.PSObject.Properties['details']))) { $deployResult = $candidate; break }
        }
        if ($null -eq $deployResult) {
            # Not a deployment result (an unknown job, no authorization): the normal error handling throws the CLI message.
            return Show-SalesforceResult -Result $raw
        }
        ConvertTo-SalesforceDeploySummary -Result $deployResult
    }
}

# Flattens a Metadata API deployment result into the summary object. Values are copied, never invented: a missing one is $null.
function ConvertTo-SalesforceDeploySummary {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)][psobject] $Result)
    $details = Get-SalesforceDescribeValue -InputObject $Result -Name 'details'
    $tests = $null
    if ($null -ne $details) { $tests = Get-SalesforceDescribeValue -InputObject $details -Name 'runTestResult' }

    $componentFailures = New-Object System.Collections.Generic.List[object]
    if ($null -ne $details) {
        foreach ($failure in @(Get-SalesforceDescribeValue -InputObject $details -Name 'componentFailures' | Where-Object { $null -ne $_ })) {
            $row = [ordered]@{}
            foreach ($pair in @(@('ComponentType', 'componentType'), @('FullName', 'fullName'), @('FileName', 'fileName'), @('LineNumber', 'lineNumber'), @('ColumnNumber', 'columnNumber'), @('ProblemType', 'problemType'), @('Problem', 'problem'))) {
                $row[$pair[0]] = Get-SalesforceDescribeValue -InputObject $failure -Name $pair[1]
            }
            $componentFailures.Add([pscustomobject]$row)
        }
    }
    $testFailures = New-Object System.Collections.Generic.List[object]
    $coverageWarnings = New-Object System.Collections.Generic.List[object]
    $lowCoverage = New-Object System.Collections.Generic.List[object]
    if ($null -ne $tests) {
        foreach ($failure in @(Get-SalesforceDescribeValue -InputObject $tests -Name 'failures' | Where-Object { $null -ne $_ })) {
            $row = [ordered]@{}
            foreach ($pair in @(@('ClassName', 'name'), @('MethodName', 'methodName'), @('Message', 'message'), @('StackTrace', 'stackTrace'))) {
                $row[$pair[0]] = Get-SalesforceDescribeValue -InputObject $failure -Name $pair[1]
            }
            $testFailures.Add([pscustomobject]$row)
        }
        foreach ($warning in @(Get-SalesforceDescribeValue -InputObject $tests -Name 'codeCoverageWarnings' | Where-Object { $null -ne $_ })) {
            $row = [ordered]@{}
            $row['Name'] = Get-SalesforceDescribeValue -InputObject $warning -Name 'name'
            $row['Message'] = Get-SalesforceDescribeValue -InputObject $warning -Name 'message'
            $coverageWarnings.Add([pscustomobject]$row)
        }
        foreach ($coverage in @(Get-SalesforceDescribeValue -InputObject $tests -Name 'codeCoverage' | Where-Object { $null -ne $_ })) {
            [long]$locations = 0
            [long]$notCovered = 0
            if (-not [long]::TryParse([string](Get-SalesforceDescribeValue -InputObject $coverage -Name 'numLocations'), [ref]$locations)) { continue }
            if (-not [long]::TryParse([string](Get-SalesforceDescribeValue -InputObject $coverage -Name 'numLocationsNotCovered'), [ref]$notCovered)) { continue }
            if ($locations -le 0) { continue }
            $percent = [math]::Round(([decimal]($locations - $notCovered) * 100) / [decimal]$locations, 2)
            if ($percent -ge 75) { continue }
            $row = [ordered]@{}
            $row['Name'] = Get-SalesforceDescribeValue -InputObject $coverage -Name 'name'
            $row['Type'] = Get-SalesforceDescribeValue -InputObject $coverage -Name 'type'
            $row['LinesCovered'] = $locations - $notCovered
            $row['LinesNotCovered'] = $notCovered
            $row['CoveragePercent'] = $percent
            $lowCoverage.Add([pscustomobject]$row)
        }
    }

    $summary = [ordered]@{}
    foreach ($pair in @(@('JobId', 'id'), @('Status', 'status'), @('Success', 'success'))) { $summary[$pair[0]] = Get-SalesforceDescribeValue -InputObject $Result -Name $pair[1] }
    $summary['IsComplete'] = ((Get-SalesforceDescribeValue -InputObject $Result -Name 'done') -eq $true)
    foreach ($pair in @(@('CheckOnly', 'checkOnly'), @('TestLevel', 'testLevel'), @('RunTestsEnabled', 'runTestsEnabled'), @('StartDate', 'startDate'), @('CompletedDate', 'completedDate'),
        @('ComponentsDeployed', 'numberComponentsDeployed'), @('ComponentErrors', 'numberComponentErrors'), @('ComponentsTotal', 'numberComponentsTotal'),
        @('TestsCompleted', 'numberTestsCompleted'), @('TestErrors', 'numberTestErrors'), @('TestsTotal', 'numberTestsTotal'))) {
        $summary[$pair[0]] = Get-SalesforceDescribeValue -InputObject $Result -Name $pair[1]
    }
    $summary['ComponentFailures'] = $componentFailures.ToArray()
    $summary['TestFailures'] = $testFailures.ToArray()
    $summary['CoverageWarnings'] = $coverageWarnings.ToArray()
    $summary['LowCoverage'] = $lowCoverage.ToArray()
    $summary['ErrorMessage'] = Get-SalesforceDescribeValue -InputObject $Result -Name 'errorMessage'
    $summary['Details'] = $Result
    return [pscustomobject]$summary
}

#endregion

#region Deploy and retrieve preview

function ConvertTo-SalesforcePreviewObject {
    # Private: turns the result of `sf project deploy|retrieve preview` into one object with the lists the CLI reports.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][AllowNull()] $Result,
        [Parameter(Mandatory = $true)][ValidateSet('Deploy', 'Retrieve')][string] $Operation
    )

    $names = @()
    if ($null -ne $Result) { $names = @($Result.PSObject.Properties.Name) }
    $get = {
        param($Name)
        if ($names -contains $Name -and $null -ne $Result.$Name) { return @($Result.$Name) }
        return @()
    }
    $toDeploy = @(& $get 'toDeploy')
    $toRetrieve = @(& $get 'toRetrieve')
    $toDelete = @(& $get 'toDelete')
    $conflicts = @(& $get 'conflicts')
    $ignored = @(& $get 'ignored')
    $changeCount = $toDeploy.Count + $toRetrieve.Count + $toDelete.Count
    $summary = 'No changes'
    if ($changeCount -gt 0 -or $conflicts.Count -gt 0) {
        $summary = "$($toDeploy.Count) to deploy, $($toRetrieve.Count) to retrieve, $($toDelete.Count) to delete, $($conflicts.Count) conflict(s)"
    }
    return [pscustomobject]@{
        Operation    = $Operation
        HasChanges   = ($changeCount -gt 0)
        HasConflicts = ($conflicts.Count -gt 0)
        Summary      = $summary
        ToDeploy     = $toDeploy
        ToRetrieve   = $toRetrieve
        ToDelete     = $toDelete
        Conflicts    = $conflicts
        Ignored      = $ignored
    }
}

function Get-SalesforcePreviewResult {
    # Private: runs a preview command and adds guidance when the org has no source tracking.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string[]] $Arguments,
        [Parameter(Mandatory = $true)][ValidateSet('Deploy', 'Retrieve')][string] $Operation,
        [Parameter(Mandatory = $false)][hashtable] $CommonParams = @{}
    )

    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $Arguments @CommonParams
    try {
        $parsed = Show-SalesforceResult -Result $result
    } catch {
        if ($_.Exception.Message -match 'track') {
            throw "$($_.Exception.Message) The preview commands need an org with source tracking (a scratch org or a tracked sandbox). Use Deploy-SalesforceMetadata or Retrieve-SalesforceMetadata directly for other orgs."
        }
        throw
    }
    return ConvertTo-SalesforcePreviewObject -Result $parsed -Operation $Operation
}

function Get-SalesforceDeployPreview {
    <#
    .SYNOPSIS
    Shows what a deploy would send, and what conflicts with the org, without deploying (sf project deploy preview).

    .DESCRIPTION
    Read-only: nothing is deployed, retrieved or deleted. Returns one object with ToDeploy, ToRetrieve, ToDelete, Conflicts and Ignored,
    plus HasChanges, HasConflicts and Summary. With no changes the lists are empty and Summary is 'No changes'.
    Source tracking is required: scratch orgs and tracked sandboxes work; other orgs return the CLI error with guidance.
    Narrow the preview with -SourceDirectory, -Manifest (one package.xml; the CLI accepts only one) or -Metadata (any combination the CLI accepts).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project deploy preview (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -SourceDirectory = --source-dir; -Manifest = --manifest; -Metadata = --metadata; -IgnoreConflicts = --ignore-conflicts; -ConciseResults = --concise; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER SourceDirectory
    Path to the local source files to preview. Passed to sf as --source-dir.

    .PARAMETER Manifest
    Full file path for manifest (package.xml) of components to preview. Passed to sf as --manifest.

    .PARAMETER Metadata
    Metadata component names to preview. Passed to sf as --metadata.

    .PARAMETER IgnoreConflicts
    Don't display conflicts in preview of the deployment. Adds --ignore-conflicts.
    .PARAMETER ConciseResults
    Show concise output. Adds --concise.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Get-SalesforceDeployPreview -TargetOrg my-sandbox

    .EXAMPLE
    $p = Get-SalesforceDeployPreview -SourceDirectory force-app/main/default/classes; if ($p.HasConflicts) { $p.Conflicts }

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string[]] $SourceDirectory,
        [Parameter(Mandatory = $false)][string] $Manifest,
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][switch] $IgnoreConflicts,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    if ($Manifest -and -not (Test-Path -LiteralPath $Manifest -PathType Leaf)) { throw "Manifest file '$Manifest' does not exist." }
    foreach ($dir in @($SourceDirectory)) {
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { throw "Source path '$dir' does not exist." }
    }
    $arguments = @('project', 'deploy', 'preview')
    foreach ($d in @($SourceDirectory)) { if ($d) { $arguments += @('--source-dir', $d) } }
    if ($Manifest) { $arguments += @('--manifest', $Manifest) }
    foreach ($m in @($Metadata)) { if ($m) { $arguments += @('--metadata', $m) } }
    if ($IgnoreConflicts) { $arguments += '--ignore-conflicts' }
    if ($ConciseResults) { $arguments += '--concise' }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    return Get-SalesforcePreviewResult -Arguments $arguments -Operation 'Deploy' -CommonParams $commonParams
}

function Get-SalesforceRetrievePreview {
    <#
    .SYNOPSIS
    Shows what a retrieve would bring down, and what conflicts with local files, without retrieving (sf project retrieve preview).

    .DESCRIPTION
    Read-only: nothing is retrieved or changed. Returns the same object as Get-SalesforceDeployPreview. The CLI command takes no selection
    flags, so it previews the org's tracked changes. Source tracking is required (see Get-SalesforceDeployPreview).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project retrieve preview (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -IgnoreConflicts = --ignore-conflicts; -ConciseResults = --concise; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER IgnoreConflicts
    Don't display conflicts in the preview of the retrieval. Adds --ignore-conflicts.
    .PARAMETER ConciseResults
    Show concise output. Adds --concise.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Get-SalesforceRetrievePreview -TargetOrg my-scratch

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][switch] $IgnoreConflicts,
        [Parameter(Mandatory = $false)][switch] $ConciseResults,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    $arguments = @('project', 'retrieve', 'preview')
    if ($IgnoreConflicts) { $arguments += '--ignore-conflicts' }
    if ($ConciseResults) { $arguments += '--concise' }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    return Get-SalesforcePreviewResult -Arguments $arguments -Operation 'Retrieve' -CommonParams $commonParams
}

#endregion

#region Manifest and source conversion

function New-SalesforceManifest {
    <#
    .SYNOPSIS
    Writes a package.xml manifest from metadata names, local source or an org.

    .DESCRIPTION
    Runs sf project generate manifest and returns the CLI result (the path of the manifest written). Build the manifest from -Metadata names, from -SourceDirectory files, or from the metadata of an org with -FromOrg. Use -Type to write a destructive-changes or package manifest instead of package.xml. The output folder must already exist.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project generate manifest (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Metadata = --metadata; -ExcludedMetadata = --excluded-metadata; -SourceDirectory = --source-dir; -FromOrg = --from-org; -IncludePackages = --include-packages; -Name = --name; -OutputDirectory = --output-dir; -Type = --type.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Metadata
    Metadata components to put in the manifest, such as ApexClass:MyClass. Passed as one --metadata per value.

    .PARAMETER ExcludedMetadata
    Metadata types to leave out of a manifest built with -FromOrg. Passed as one --excluded-metadata per value.

    .PARAMETER SourceDirectory
    Local source folders or files to build the manifest from. Passed as one --source-dir per value. Each path must exist.

    .PARAMETER FromOrg
    Username or alias of an org to build the manifest from. Passed as --from-org.

    .PARAMETER IncludePackages
    Also include the contents of managed or unlocked packages when building from an org. Valid values: managed, unlocked. Passed as one --include-packages per value.

    .PARAMETER Name
    File name of the manifest, without the .xml extension. Passed as --name. The CLI chooses a name from -Type when omitted.

    .PARAMETER OutputDirectory
    Folder that receives the manifest. It must exist. Passed as --output-dir.

    .PARAMETER Type
    Kind of manifest to write. Valid values: pre, post, destroy, package. Passed as --type.

    .EXAMPLE
    New-SalesforceManifest -SourceDirectory force-app -Name package -OutputDirectory manifest
    Write manifest/package.xml for everything in force-app.

    .EXAMPLE
    New-SalesforceManifest -FromOrg dev1 -ExcludedMetadata Report,Dashboard -IncludePackages unlocked
    Build a manifest from an org, leaving out reports and dashboards and adding unlocked package contents.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][string[]] $ExcludedMetadata,
        [Parameter(Mandatory = $false)][string[]] $SourceDirectory,
        [Parameter(Mandatory = $false)][string] $FromOrg,
        [Parameter(Mandatory = $false)][ValidateSet('managed', 'unlocked')][string[]] $IncludePackages,
        [Parameter(Mandatory = $false)][string] $Name,
        [Parameter(Mandatory = $false)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][ValidateSet('pre', 'post', 'destroy', 'package')][string] $Type
    )

    foreach ($dir in @($SourceDirectory | Where-Object { $_ })) {
        if (-not (Test-Path -LiteralPath $dir)) { throw "Source path '$dir' does not exist." }
    }
    if ($OutputDirectory -and -not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
        throw "Output directory '$OutputDirectory' does not exist."
    }

    $arguments = @('project', 'generate', 'manifest')
    foreach ($component in @($Metadata | Where-Object { $_ })) { $arguments += @('--metadata', $component) }
    foreach ($component in @($ExcludedMetadata | Where-Object { $_ })) { $arguments += @('--excluded-metadata', $component) }
    foreach ($dir in @($SourceDirectory | Where-Object { $_ })) { $arguments += @('--source-dir', $dir) }
    if ($FromOrg) { $arguments += @('--from-org', $FromOrg) }
    foreach ($package in @($IncludePackages | Where-Object { $_ })) { $arguments += @('--include-packages', $package) }
    if ($Name) { $arguments += @('--name', $Name) }
    if ($OutputDirectory) { $arguments += @('--output-dir', $OutputDirectory) }
    if ($Type) { $arguments += @('--type', $Type) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function ConvertTo-SalesforceSourceFormat {
    <#
    .SYNOPSIS
    Converts Metadata API (mdapi) files into the source format of a Salesforce DX project.

    .DESCRIPTION
    Runs sf project convert mdapi. The files in -RootDirectory, which you retrieved as a package, are converted into source format and written to -OutputDirectory, or to the default package folder of the project. Use -Manifest, -Metadata or -MetadataDirectory to convert only part of them. Works on local files only; it does not touch an org.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project convert mdapi (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -RootDirectory = --root-dir; -OutputDirectory = --output-dir; -Manifest = --manifest; -Metadata = --metadata; -MetadataDirectory = --metadata-dir.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER RootDirectory
    Folder that holds the Metadata API files. It must exist. Passed as --root-dir. Required.

    .PARAMETER OutputDirectory
    Folder that receives the source format files. Passed as --output-dir. The CLI uses the default package folder when omitted.

    .PARAMETER Manifest
    Path of a package.xml that selects what to convert. The file must exist. Passed as --manifest.

    .PARAMETER Metadata
    Metadata components to convert, such as ApexClass:MyClass. Passed as one --metadata per value.

    .PARAMETER MetadataDirectory
    Folders inside -RootDirectory to convert. Passed as one --metadata-dir per value.

    .EXAMPLE
    ConvertTo-SalesforceSourceFormat -RootDirectory .\retrieved -OutputDirectory force-app
    Convert a retrieved package into source format.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $RootDirectory,
        [Parameter(Mandatory = $false)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][string] $Manifest,
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][string[]] $MetadataDirectory
    )

    if (-not (Test-Path -LiteralPath $RootDirectory -PathType Container)) { throw "Root directory '$RootDirectory' does not exist." }
    if ($Manifest -and -not (Test-Path -LiteralPath $Manifest -PathType Leaf)) { throw "Manifest file '$Manifest' does not exist." }

    $arguments = @('project', 'convert', 'mdapi', '--root-dir', $RootDirectory)
    if ($OutputDirectory) { $arguments += @('--output-dir', $OutputDirectory) }
    if ($Manifest) { $arguments += @('--manifest', $Manifest) }
    foreach ($component in @($Metadata | Where-Object { $_ })) { $arguments += @('--metadata', $component) }
    foreach ($dir in @($MetadataDirectory | Where-Object { $_ })) { $arguments += @('--metadata-dir', $dir) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function ConvertTo-SalesforceMetadataApiFormat {
    <#
    .SYNOPSIS
    Converts Salesforce DX source files into Metadata API (mdapi) format.

    .DESCRIPTION
    Runs sf project convert source. The source in the project (or in -RootDirectory or -SourceDirectory) is converted into the format that Metadata API deploys, and written to -OutputDirectory. Works on local files only; it does not touch an org.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project convert source (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -RootDirectory = --root-dir; -SourceDirectory = --source-dir; -OutputDirectory = --output-dir; -Manifest = --manifest; -Metadata = --metadata; -PackageName = --package-name.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER RootDirectory
    Folder that holds the source files. Passed as --root-dir. The CLI uses the project package folders when omitted.

    .PARAMETER SourceDirectory
    Source folders or files to convert. Each path must exist. Passed as one --source-dir per value.

    .PARAMETER OutputDirectory
    Folder that receives the converted files. Passed as --output-dir.

    .PARAMETER Manifest
    Path of a package.xml that selects what to convert. The file must exist. Passed as --manifest.

    .PARAMETER Metadata
    Metadata components to convert, such as ApexClass:MyClass. Passed as one --metadata per value.

    .PARAMETER PackageName
    Name of the package the converted files belong to. Passed as --package-name.

    .EXAMPLE
    ConvertTo-SalesforceMetadataApiFormat -SourceDirectory force-app -OutputDirectory .\mdapi
    Convert force-app to Metadata API format.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $RootDirectory,
        [Parameter(Mandatory = $false)][string[]] $SourceDirectory,
        [Parameter(Mandatory = $false)][string] $OutputDirectory,
        [Parameter(Mandatory = $false)][string] $Manifest,
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][string] $PackageName
    )

    if ($RootDirectory -and -not (Test-Path -LiteralPath $RootDirectory -PathType Container)) { throw "Root directory '$RootDirectory' does not exist." }
    foreach ($dir in @($SourceDirectory | Where-Object { $_ })) {
        if (-not (Test-Path -LiteralPath $dir)) { throw "Source path '$dir' does not exist." }
    }
    if ($Manifest -and -not (Test-Path -LiteralPath $Manifest -PathType Leaf)) { throw "Manifest file '$Manifest' does not exist." }

    $arguments = @('project', 'convert', 'source')
    if ($RootDirectory) { $arguments += @('--root-dir', $RootDirectory) }
    foreach ($dir in @($SourceDirectory | Where-Object { $_ })) { $arguments += @('--source-dir', $dir) }
    if ($OutputDirectory) { $arguments += @('--output-dir', $OutputDirectory) }
    if ($Manifest) { $arguments += @('--manifest', $Manifest) }
    foreach ($component in @($Metadata | Where-Object { $_ })) { $arguments += @('--metadata', $component) }
    if ($PackageName) { $arguments += @('--package-name', $PackageName) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Enable-SalesforceSourceBehavior {
    <#
    .SYNOPSIS
    Turns on a beta source behavior, such as decomposed permission sets, and updates the project to use it (beta).

    .DESCRIPTION
    Runs sf project convert source-behavior, a beta command, so its name, flags and result can change in a later CLI release. It rewrites the source files of the project and adds the behavior to sfdx-project.json. Supports -WhatIf and -Confirm (no prompt by default). -DryRun asks the CLI to show what it would change and changes nothing, so it runs without confirmation.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project convert source-behavior (plugin @salesforce/plugin-deploy-retrieve, beta)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Behavior = --behavior; -DryRun = --dry-run; -PreserveTempDirectory = --preserve-temp-dir; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Behavior
    The behavior to turn on. Valid values: decomposeCustomLabelsBeta2, decomposeCustomLabelsBeta, decomposePermissionSetBeta, decomposePermissionSetBeta2, decomposeSharingRulesBeta, decomposeWorkflowBeta, decomposeExternalServiceRegistrationBeta. Passed as --behavior. Required.

    .PARAMETER DryRun
    Show what would change without changing it. Adds --dry-run.

    .PARAMETER PreserveTempDirectory
    Keep the temporary folder the CLI uses during the conversion. Adds --preserve-temp-dir.

    .PARAMETER TargetOrg
    Username or alias of the target org. Passed to sf as --target-org.

    .EXAMPLE
    Enable-SalesforceSourceBehavior -Behavior decomposePermissionSetBeta2 -DryRun
    See what the behavior would change.

    .NOTES
    This runs a beta Salesforce CLI command. Beta commands can change or be removed without notice; psfdx does not promise they stay stable.
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    Param(
        [Parameter(Mandatory = $true)][ValidateSet(
            'decomposeCustomLabelsBeta2',
            'decomposeCustomLabelsBeta',
            'decomposePermissionSetBeta',
            'decomposePermissionSetBeta2',
            'decomposeSharingRulesBeta',
            'decomposeWorkflowBeta',
            'decomposeExternalServiceRegistrationBeta')][string] $Behavior,
        [Parameter(Mandatory = $false)][switch] $DryRun,
        [Parameter(Mandatory = $false)][switch] $PreserveTempDirectory,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $arguments = @('project', 'convert', 'source-behavior', '--behavior', $Behavior)
    if ($DryRun) { $arguments += '--dry-run' }
    if ($PreserveTempDirectory) { $arguments += '--preserve-temp-dir' }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    # A dry run changes nothing, so only a real conversion needs confirming.
    if (-not $DryRun -and -not $PSCmdlet.ShouldProcess('the project source files', "Enable source behavior $Behavior")) { return }
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Get-SalesforceIgnoredFiles {
    <#
    .SYNOPSIS
    Lists the files in the project package folders that .forceignore leaves out.

    .DESCRIPTION
    Runs sf project list ignored and returns one path per ignored file. Read-only. Use -SourceDirectory to check one folder instead of every package directory.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project list ignored (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -SourceDirectory = --source-dir.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER SourceDirectory
    Folder or file to check. It must exist. Passed as --source-dir. The CLI checks every package directory when omitted.

    .EXAMPLE
    Get-SalesforceIgnoredFiles -SourceDirectory force-app/main/default/classes
    Which class files does .forceignore skip.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $SourceDirectory
    )

    if ($SourceDirectory -and -not (Test-Path -LiteralPath $SourceDirectory)) { throw "Source path '$SourceDirectory' does not exist." }

    $arguments = @('project', 'list', 'ignored')
    if ($SourceDirectory) { $arguments += @('--source-dir', $SourceDirectory) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

#endregion

#region Delete source and source tracking

function Remove-SalesforceSource {
    <#
    .SYNOPSIS
    Deletes components from the org and from the local project.

    .DESCRIPTION
    Runs sf project delete source. The named source files or metadata components are deleted from a org that does not use source tracking, and their files are deleted from the project. Asks for confirmation and supports -WhatIf; -NoPrompt skips the question. -CheckOnly validates the delete without making it, so it needs no confirmation. Give -SourceDirectory or -Metadata. psfdx confirms first, so it always passes --no-prompt and the CLI does not ask a second time.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project delete source (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -SourceDirectory = --source-dir; -Metadata = --metadata; -CheckOnly = --check-only; -ForceOverwrite = --force-overwrite; -TrackSource = --track-source; -TestLevel = --test-level; -Tests = --tests; -Wait = --wait; -DetailedResults = --verbose; -NoPrompt = --no-prompt; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER SourceDirectory
    Source folders or files to delete. Each path must exist. Passed as one --source-dir per value.

    .PARAMETER Metadata
    Metadata components to delete, such as ApexClass:MyClass. Passed as one --metadata per value.

    .PARAMETER CheckOnly
    Validate the delete, run any tests, and change nothing. Adds --check-only.

    .PARAMETER ForceOverwrite
    Delete even if it overwrites changes in a source-tracked org. Adds --force-overwrite.

    .PARAMETER TrackSource
    Update source tracking after the delete. Adds --track-source.

    .PARAMETER TestLevel
    Apex testing level. Passed to sf as --test-level. Valid values: NoTests, SpecificTests, TestsInOrg, TestsInOrgAndPackages, RelevantTests. Value mapping to the CLI: NoTests = NoTestRun, SpecificTests = RunSpecifiedTests, TestsInOrg = RunLocalTests, TestsInOrgAndPackages = RunAllTestsInOrg, RelevantTests = RunRelevantTests. The CLI default applies when omitted.

    .PARAMETER Tests
    Apex test classes to run with -TestLevel SpecificTests. Passed as one --tests per name.

    .PARAMETER Wait
    Number of minutes to wait for the command to finish. Passed as --wait.

    .PARAMETER DetailedResults
    Show verbose output of the delete result. Adds --verbose.

    .PARAMETER NoPrompt
    Do not ask for confirmation. Use it in unattended scripts. -WhatIf still shows what would happen without deleting.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Remove-SalesforceSource -Metadata ApexClass:OldHelper -TargetOrg dev1 -WhatIf
    Preview deleting one class from the org and the project.

    .EXAMPLE
    Remove-SalesforceSource -SourceDirectory force-app/main/default/classes/OldHelper.cls -CheckOnly -TargetOrg dev1
    Validate the delete without making it.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $false)][string[]] $SourceDirectory,
        [Parameter(Mandatory = $false)][string[]] $Metadata,
        [Parameter(Mandatory = $false)][switch] $CheckOnly,
        [Parameter(Mandatory = $false)][switch] $ForceOverwrite,
        [Parameter(Mandatory = $false)][switch] $TrackSource,
        [Parameter(Mandatory = $false)][ValidateSet(
            'NoTests',
            'SpecificTests',
            'TestsInOrg',
            'TestsInOrgAndPackages',
            'RelevantTests')][string] $TestLevel,
        [Parameter(Mandatory = $false)][string[]] $Tests,
        [Parameter(Mandatory = $false)][int] $Wait,
        [Parameter(Mandatory = $false)][switch] $DetailedResults,
        [Parameter(Mandatory = $false)][switch] $NoPrompt,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $sourceDirs = @($SourceDirectory | Where-Object { $_ })
    $components = @($Metadata | Where-Object { $_ })
    if ($sourceDirs.Count -eq 0 -and $components.Count -eq 0) { throw "Specify -SourceDirectory or -Metadata." }
    foreach ($dir in $sourceDirs) {
        if (-not (Test-Path -LiteralPath $dir)) { throw "Source path '$dir' does not exist." }
    }
    if ($PSBoundParameters.ContainsKey('Wait')) { Test-SalesforceValidDeployWait -Wait $Wait }

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')

    $arguments = @('project', 'delete', 'source')
    foreach ($dir in $sourceDirs) { $arguments += @('--source-dir', $dir) }
    foreach ($component in $components) { $arguments += @('--metadata', $component) }
    if ($CheckOnly) { $arguments += '--check-only' }
    if ($ForceOverwrite) { $arguments += '--force-overwrite' }
    if ($TrackSource) { $arguments += '--track-source' }
    if ($PSBoundParameters.ContainsKey('TestLevel')) {
        $arguments += Get-SalesforceApexCliTestArguments @commonParams -TestLevel $TestLevel -Tests $Tests
    } elseif (@($Tests | Where-Object { $_ }).Count -gt 0) {
        throw "-Tests needs -TestLevel SpecificTests."
    }
    if ($PSBoundParameters.ContainsKey('Wait')) { $arguments += @('--wait', $Wait) }
    if ($DetailedResults) { $arguments += '--verbose' }
    # psfdx asks first (or the caller said not to), so the CLI must not ask a second time.
    $arguments += '--no-prompt'
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'

    # A check-only run deletes nothing. -NoPrompt is the caller's decision not to be asked; it does not turn off -WhatIf.
    if ($NoPrompt -or $CheckOnly) { $ConfirmPreference = 'None' }
    $what = (@($sourceDirs) + @($components)) -join ', '
    if (-not $CheckOnly -and -not $PSCmdlet.ShouldProcess($what, 'Delete source from the org and the project')) { return }
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Remove-SalesforceSourceTracking {
    <#
    .SYNOPSIS
    Deletes the local source tracking information of an org.

    .DESCRIPTION
    Runs sf project delete tracking. The local files that record what has changed between the project and the org are deleted; nothing in the org or in your source files changes, but the next deploy or retrieve cannot tell what changed. Asks for confirmation and supports -WhatIf; -NoPrompt skips the question. psfdx confirms first, so it always passes --no-prompt and the CLI does not ask a second time.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project delete tracking (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -NoPrompt = --no-prompt; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER NoPrompt
    Do not ask for confirmation. Use it in unattended scripts. -WhatIf still shows what would happen without deleting.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Remove-SalesforceSourceTracking -TargetOrg dev1 -WhatIf
    Preview deleting the tracking files of dev1.

    .NOTES
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $false)][switch] $NoPrompt,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $arguments = @('project', 'delete', 'tracking', '--no-prompt')
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    if ($NoPrompt) { $ConfirmPreference = 'None' }
    $target = if ($TargetOrg) { $TargetOrg } else { 'the default target org' }
    if ($PSCmdlet.ShouldProcess($target, 'Delete local source tracking information')) {
        $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        return Show-SalesforceResult -Result $result
    }
}

function Reset-SalesforceSourceTracking {
    <#
    .SYNOPSIS
    Resets local and remote source tracking of an org to a revision.

    .DESCRIPTION
    Runs sf project reset tracking. Source tracking is reset to the latest revision in the org, or to the revision number you give with -Revision. After a reset the next deploy or retrieve starts from that point, so changes made before it are no longer reported. Asks for confirmation and supports -WhatIf; -NoPrompt skips the question. psfdx confirms first, so it always passes --no-prompt and the CLI does not ask a second time.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project reset tracking (plugin @salesforce/plugin-deploy-retrieve)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Revision = --revision; -NoPrompt = --no-prompt; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Revision
    SourceMember revision number to reset to. Passed as --revision. The CLI uses the latest revision when omitted; 0 resets to the beginning.

    .PARAMETER NoPrompt
    Do not ask for confirmation. Use it in unattended scripts. -WhatIf still shows what would happen without resetting.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Reset-SalesforceSourceTracking -Revision 0 -TargetOrg my-scratch -WhatIf
    Preview resetting tracking to the beginning.

    .NOTES
    Changes data or settings in the org. Try it with -WhatIf first where the cmdlet supports it.
    Changes local files or local Salesforce CLI configuration on this computer.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $false)][ValidateRange(0, [int]::MaxValue)][int] $Revision,
        [Parameter(Mandatory = $false)][switch] $NoPrompt,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )

    $arguments = @('project', 'reset', 'tracking')
    if ($PSBoundParameters.ContainsKey('Revision')) { $arguments += @('--revision', $Revision) }
    $arguments += '--no-prompt'
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $commonParams.Remove('WhatIf'); $commonParams.Remove('Confirm')
    if ($NoPrompt) { $ConfirmPreference = 'None' }
    $target = if ($TargetOrg) { $TargetOrg } else { 'the default target org' }
    if ($PSCmdlet.ShouldProcess($target, 'Reset source tracking')) {
        $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        return Show-SalesforceResult -Result $result
    }
}

#endregion


#region Describe

function Describe-SalesforceObjects {
    <#
    .SYNOPSIS
    Lists the objects in an org.

    .DESCRIPTION
    Runs sf sobject list and returns the object names. With no category the CLI lists all objects.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf sobject list (plugin @salesforce/plugin-schema)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -TargetOrg = --target-org; -Category = --sobject.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Category
    Which objects to list. Valid values: all, standard, custom. The CLI default is all. Passed to sf as --sobject.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Describe-SalesforceObjects -TargetOrg dev1
    Every object name.

    .EXAMPLE
    Describe-SalesforceObjects -Category custom -TargetOrg dev1
    Only the custom objects.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-schema

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][ValidateSet('all', 'standard', 'custom')][string] $Category
    )
    $arguments = @('sobject', 'list')
    if ($Category) { $arguments += @('--sobject', $Category.ToLowerInvariant()) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Describe-SalesforceObject {
    <#
    .SYNOPSIS
    Describes one object: fields, relationships and settings.

    .DESCRIPTION
    Runs sf sobject describe and returns the full description as an object. Use Describe-SalesforceFields for just the field list.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf sobject describe (plugin @salesforce/plugin-schema)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Name = --sobject; -TargetOrg = --target-org; -UseToolingApi = --use-tooling-api.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Name
    API name of the object. Passed as --sobject. Required.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .PARAMETER UseToolingApi
    Use Tooling API to display metadata for Tooling API objects. Adds --use-tooling-api.

    .EXAMPLE
    Describe-SalesforceObject -Name Account -TargetOrg dev1
    The full description of Account.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-schema

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][switch] $UseToolingApi
    )
    $arguments = @('sobject', 'describe')
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += @('--sobject', $Name)
    if ($UseToolingApi) { $arguments += '--use-tooling-api' }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Describe-SalesforceFields {
    <#
    .SYNOPSIS
    Lists the fields of an object.

    .DESCRIPTION
    Describes the object with Describe-SalesforceObject and returns the complete describe of each field, sorted by name: every property the API returns, including custom, nillable, referenceTo, relationshipName, calculated, calculatedFormula, length, precision, scale, unique, externalId, picklistValues, createable and updateable. False, null and empty values are kept as the API sent them. A namespaced field keeps its prefix in name (ns__Field__c).
    The default table still shows name, label, type and byteLength; use Select-Object or Format-List * to see the rest. Earlier versions returned only those four properties, so Export-Csv now writes every property: select the columns you want first.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Describe-SalesforceObject. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER ObjectName
    API name of the object. Required.

    .PARAMETER TargetOrg
    Username or alias of the org. If omitted, the Salesforce CLI uses the default target org.

    .PARAMETER UseToolingApi
    Describe a Tooling API object instead of a standard or custom one.

    .EXAMPLE
    Describe-SalesforceFields -ObjectName Account -TargetOrg dev1
    The fields of Account.

    .EXAMPLE
    Describe-SalesforceFields -ObjectName Account -TargetOrg dev1 | Where-Object custom | Select-Object name, type, nillable, referenceTo, calculated
    The custom fields of Account with their type, whether they can be empty, what a lookup points to, and whether they are formulas.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $ObjectName,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][switch] $UseToolingApi
    )
    $result = Describe-SalesforceObject -Name $ObjectName -TargetOrg $TargetOrg -UseToolingApi:$UseToolingApi
    $fields = @($result.fields | Where-Object { $null -ne $_ } | Sort-Object name)
    # Keep the complete field describe; only the default table view is narrowed to the four columns earlier versions returned.
    $display = New-Object System.Management.Automation.PSPropertySet('DefaultDisplayPropertySet', [string[]]@('name', 'label', 'type', 'byteLength'))
    $standardMembers = [System.Management.Automation.PSMemberInfo[]]@($display)
    foreach ($field in $fields) {
        $field | Add-Member -MemberType MemberSet -Name PSStandardMembers -Value $standardMembers -Force
    }
    return $fields
}

#endregion

#region Inventories

function Get-SalesforceFieldInventory {
    <#
    .SYNOPSIS
    Lists the fields of one or more objects as a flat inventory: API name, type, custom, nillable, lookup target, formula and namespace.

    .DESCRIPTION
    Describes each object with Describe-SalesforceObject and returns one flat object per field, sorted by object and field name, with ObjectName, Name, Label, Type, Length, Precision, Scale, Custom, Nillable, ReferenceTo, RelationshipName, Calculated, Formula, NamespacePrefix, Unique, ExternalId, Createable, Updateable, DefaultedOnCreate and PicklistValues (the active values of a picklist, empty for other fields).
    Every value is copied from the field describe. A property the describe does not include is $null, never a guess. ReferenceTo is always an array (empty for a field that is not a lookup). NamespacePrefix is read from the API name: a name such as acme__Score__c has the prefix acme, because a field's own name cannot contain a double underscore; standard fields and local custom fields have none.
    -CustomOnly keeps only custom fields. Use Describe-SalesforceFields when you need every property of the describe.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Describe-SalesforceObject. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER ObjectName
    API names of the objects, for example Account or Invoice__c. Required. Each object is described once.

    .PARAMETER CustomOnly
    Optional switch. Return only custom fields (custom is true).

    .PARAMETER TargetOrg
    Username or alias of the org. If omitted, the Salesforce CLI uses the default target org.

    .EXAMPLE
    Get-SalesforceFieldInventory -ObjectName Account -CustomOnly -TargetOrg dev1 | Format-Table Name, Type, Nillable, ReferenceTo, Calculated
    The custom fields of Account.

    .EXAMPLE
    Get-SalesforceFieldInventory -ObjectName Account, Contact -TargetOrg dev1 | Where-Object Type -eq 'reference' | Select-Object ObjectName, Name, ReferenceTo
    Every lookup on Account and Contact and the objects it points to.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]] $ObjectName,
        [Parameter(Mandatory = $false)][switch] $CustomOnly,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($object in @($ObjectName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)) {
        $describe = Describe-SalesforceObject -Name $object -TargetOrg $TargetOrg
        foreach ($field in @($describe.fields | Where-Object { $null -ne $_ })) {
            if ($CustomOnly -and ($field.custom -ne $true)) { continue }
            $rows.Add([pscustomobject][ordered]@{
                ObjectName        = $object
                Name              = Get-SalesforceDescribeValue -InputObject $field -Name 'name'
                Label             = Get-SalesforceDescribeValue -InputObject $field -Name 'label'
                Type              = Get-SalesforceDescribeValue -InputObject $field -Name 'type'
                Length            = Get-SalesforceDescribeValue -InputObject $field -Name 'length'
                Precision         = Get-SalesforceDescribeValue -InputObject $field -Name 'precision'
                Scale             = Get-SalesforceDescribeValue -InputObject $field -Name 'scale'
                Custom            = Get-SalesforceDescribeValue -InputObject $field -Name 'custom'
                Nillable          = Get-SalesforceDescribeValue -InputObject $field -Name 'nillable'
                ReferenceTo       = @(Get-SalesforceDescribeValue -InputObject $field -Name 'referenceTo' | Where-Object { $null -ne $_ })
                RelationshipName  = Get-SalesforceDescribeValue -InputObject $field -Name 'relationshipName'
                Calculated        = Get-SalesforceDescribeValue -InputObject $field -Name 'calculated'
                Formula           = Get-SalesforceDescribeValue -InputObject $field -Name 'calculatedFormula'
                NamespacePrefix   = Get-SalesforceNamespacePrefix -ApiName ([string]$field.name)
                Unique            = Get-SalesforceDescribeValue -InputObject $field -Name 'unique'
                ExternalId        = Get-SalesforceDescribeValue -InputObject $field -Name 'externalId'
                Createable        = Get-SalesforceDescribeValue -InputObject $field -Name 'createable'
                Updateable        = Get-SalesforceDescribeValue -InputObject $field -Name 'updateable'
                DefaultedOnCreate = Get-SalesforceDescribeValue -InputObject $field -Name 'defaultedOnCreate'
                PicklistValues    = @(Get-SalesforcePicklistValue -Field $field)
            })
        }
    }
    return @($rows | Sort-Object -Property @{ Expression = { $_.ObjectName } }, @{ Expression = { $_.Name } })
}

# The active picklist values of a field (their API values), in the order the describe lists them; empty for other fields.
function Get-SalesforcePicklistValue {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)] $Field)
    if ($null -eq $Field.PSObject.Properties['picklistValues']) { return @() }
    return @(@($Field.picklistValues) | Where-Object { ($null -ne $_) -and ($_.active -ne $false) } | ForEach-Object { $_.value })
}

# The value of one describe property, or $null when the describe does not include it.
function Get-SalesforceDescribeValue {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)] $InputObject,
        [Parameter(Mandatory = $true)][string] $Name
    )
    if ($null -eq $InputObject.PSObject.Properties[$Name]) { return $null }
    return $InputObject.$Name
}

# The namespace of an API name such as acme__Score__c (acme), or $null. A component's own name cannot contain a double underscore,
# so a name with two (prefix__name__suffix) is namespaced.
function Get-SalesforceNamespacePrefix {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $false)][AllowEmptyString()][string] $ApiName)
    if ($ApiName -match '\A([A-Za-z][A-Za-z0-9]*)__[A-Za-z0-9_]+__[A-Za-z]+\z') { return $Matches[1] }
    return $null
}

function Get-SalesforceFlows {
    <#
    .SYNOPSIS
    Lists the flows in an org with their active version, API version and whether a newer draft exists.

    .DESCRIPTION
    Queries the Tooling API objects FlowDefinition and Flow (the flow versions) and returns one object per flow definition: Name (the API name), Label, NamespacePrefix, ProcessType, IsActive, ActiveVersionNumber, ActiveVersionApiVersion, LatestVersionNumber, LatestVersionStatus, HasNewerDraft, DefinitionId, ActiveVersionId, LatestVersionId and VersionDataComplete.
    IsActive is true when the definition has an active version. An inactive flow has no ActiveVersionNumber or ActiveVersionApiVersion ($null, not 0). LatestVersionStatus is the status of the newest version as Salesforce reports it (Active, Draft, InvalidDraft or Obsolete). HasNewerDraft is true when the newest version is a draft that is not the active one. ProcessType (Flow, AutoLaunchedFlow, Workflow for record-triggered and process flows, and so on) comes from the active version, or from the latest version of an inactive flow.
    VersionDataComplete is false when a version the definition points to was not returned by the query; the values that would come from it are then $null.
    -ActiveOnly keeps only active flows. -Name keeps one flow by API name (ignoring case).

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf data query (plugin @salesforce/plugin-data)
        Parameter to flag: -TargetOrg = --target-org.
        It runs two Tooling API queries (--use-tooling-api), one on FlowDefinition and one on Flow, with --result-format json.

    .PARAMETER ActiveOnly
    Optional switch. Return only flows that have an active version.

    .PARAMETER Name
    Optional. The API name (DeveloperName) of one flow. The filter runs in PowerShell, after the query, and ignores case.

    .PARAMETER TargetOrg
    Username or alias of the org. If omitted, the Salesforce CLI uses the default target org. Passed to sf as --target-org.

    .EXAMPLE
    Get-SalesforceFlows -ActiveOnly -TargetOrg dev1 | Format-Table Name, ProcessType, ActiveVersionNumber, ActiveVersionApiVersion
    The active flows, their active version and its API version.

    .EXAMPLE
    Get-SalesforceFlows -TargetOrg dev1 | Where-Object HasNewerDraft | Select-Object Name, ActiveVersionNumber, LatestVersionNumber
    Flows that have an unactivated draft newer than the active version.

    .LINK
    https://developer.salesforce.com/docs/atlas.en-us.api_tooling.meta/api_tooling/tooling_api_objects_flowdefinition.htm

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][switch] $ActiveOnly,
        [Parameter(Mandatory = $false)][string] $Name,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $definitions = @()
    $versions = @()
    foreach ($query in @(
        'SELECT Id, DeveloperName, MasterLabel, NamespacePrefix, ActiveVersionId, LatestVersionId FROM FlowDefinition',
        'SELECT Id, DefinitionId, VersionNumber, Status, ApiVersion, ProcessType FROM Flow')) {
        $arguments = @('data', 'query', '--query', $query, '--use-tooling-api')
        if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
        $arguments += @('--result-format', 'json')
        $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
        $records = @(Show-SalesforceResult -Result $result -ReturnRecords | Where-Object { $null -ne $_ })
        if ($query -like '*FROM FlowDefinition') { $definitions = $records } else { $versions = $records }
    }

    $byId = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
    foreach ($version in $versions) {
        if ($version.Id) { $byId[([string]$version.Id).Substring(0, [Math]::Min(15, ([string]$version.Id).Length))] = $version }
    }
    $findVersion = {
        param($id)
        if ([string]::IsNullOrEmpty([string]$id)) { return $null }
        $key = ([string]$id).Substring(0, [Math]::Min(15, ([string]$id).Length))
        if ($byId.ContainsKey($key)) { return $byId[$key] }
        return $null
    }

    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($definition in $definitions) {
        if ($Name -and -not [string]::Equals([string]$definition.DeveloperName, $Name, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $isActive = -not [string]::IsNullOrEmpty([string]$definition.ActiveVersionId)
        if ($ActiveOnly -and -not $isActive) { continue }
        $active = & $findVersion $definition.ActiveVersionId
        $latest = & $findVersion $definition.LatestVersionId
        $complete = (($isActive -eq $false) -or ($null -ne $active)) -and ([string]::IsNullOrEmpty([string]$definition.LatestVersionId) -or ($null -ne $latest))
        $processType = $null
        if ($active) { $processType = $active.ProcessType } elseif ($latest) { $processType = $latest.ProcessType }
        $activeNumber = $null; $activeApi = $null
        if ($active) { $activeNumber = $active.VersionNumber; $activeApi = $active.ApiVersion }
        $latestNumber = $null; $latestStatus = $null
        if ($latest) { $latestNumber = $latest.VersionNumber; $latestStatus = $latest.Status }
        $newerDraft = $false
        if ($latest -and ([string]$definition.LatestVersionId -ne [string]$definition.ActiveVersionId) -and (@('Draft', 'InvalidDraft') -contains [string]$latest.Status)) { $newerDraft = $true }
        $rows.Add([pscustomobject][ordered]@{
            Name                    = $definition.DeveloperName
            Label                   = $definition.MasterLabel
            NamespacePrefix         = $definition.NamespacePrefix
            ProcessType             = $processType
            IsActive                = $isActive
            ActiveVersionNumber     = $activeNumber
            ActiveVersionApiVersion = $activeApi
            LatestVersionNumber     = $latestNumber
            LatestVersionStatus     = $latestStatus
            HasNewerDraft           = $newerDraft
            DefinitionId            = $definition.Id
            ActiveVersionId         = $definition.ActiveVersionId
            LatestVersionId         = $definition.LatestVersionId
            VersionDataComplete     = $complete
        })
    }
    return @($rows | Sort-Object -Property @{ Expression = { [string]$_.NamespacePrefix } }, @{ Expression = { [string]$_.Name } })
}

#endregion

#region Org comparison

# True when an error says the thing asked for does not exist or is not supported in that org (absence), rather than
# that the org could not be reached or read (an access failure, which must never be reported as a difference).
function Test-SalesforceAbsenceError {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $false)][AllowEmptyString()][string] $Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    if ($Message -match '(?i)no authorization|NamedOrgNotFound|NoOrgFound|INVALID_SESSION|expired|access token|not authorized|insufficient access|INSUFFICIENT_ACCESS|ECONN|ETIMEDOUT|ENOTFOUND|network') { return $false }
    return ($Message -match '(?i)NOT_FOUND|INVALID_TYPE|does not exist|not supported|is not a valid|Unknown type|could not be found|cannot be found|UNKNOWN_EXCEPTION.*type')
}

# A value in a form that compares reliably: arrays become a sorted comma-separated string, everything else a string; $null stays $null.
function ConvertTo-SalesforceComparableValue {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $false)][AllowNull()] $Value)
    if ($null -eq $Value) { return $null }
    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
        # Each item is a JSON string, so a value that contains the separator cannot look like two values ("A, B" versus "A" and "B").
        $items = @(@($Value | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ }) | Sort-Object -CaseSensitive)
        return '[' + ((@($items | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress })) -join ',') + ']'
    }
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $Value)
}

function New-SalesforceDifference {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)][System.Collections.IDictionary] $Values)
    return [pscustomobject]$Values
}

function Compare-SalesforceFields {
    <#
    .SYNOPSIS
    Compares the fields of objects in two orgs: fields missing from either org, and changed type, length, requiredness, lookups, formulas and picklist values.

    .DESCRIPTION
    Reads the field inventory of each object in the source and the target org with Get-SalesforceFieldInventory and returns one object per difference, with ObjectName, FieldName, NamespacePrefix, Difference, Property, SourceValue, TargetValue, SourceOrg and TargetOrg. Nothing is deployed or changed in either org.
    Difference is MissingInTarget or MissingInSource for a field that exists in one org only (Property is Type and the values are its type), Changed for a property that differs (one row per property), or ObjectMissingInTarget, ObjectMissingInSource or ObjectMissingInBoth when the object itself is absent.
    The properties compared are Type, Length, Precision, Scale, Nillable (whether the field can be empty), Custom, ReferenceTo, RelationshipName, Calculated, Formula, Unique, ExternalId and PicklistValues (the active values). Lists are compared as sorted sets, so only a different set of values is a difference, not a different order. Field names are matched ignoring case, as Salesforce does.
    An object that does not exist in an org is reported as a difference. Any other failure, such as a missing authorization or no access to the object, throws with the org's name, so an access problem is never reported as an absent object. Identical orgs return nothing. The rows are sorted by object, field and property, so two runs give the same output.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Get-SalesforceFieldInventory. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER SourceOrg
    Username or alias of the org to compare from. Required.

    .PARAMETER TargetOrg
    Username or alias of the org to compare with. Required.

    .PARAMETER ObjectName
    API names of the objects to compare. Required.

    .PARAMETER CustomOnly
    Optional switch. Compare custom fields only.

    .EXAMPLE
    Compare-SalesforceFields -SourceOrg uat -TargetOrg prod -ObjectName Account, Opportunity | Format-Table ObjectName, FieldName, Difference, Property, SourceValue, TargetValue
    The field differences between UAT and production on two objects.

    .EXAMPLE
    Compare-SalesforceFields -SourceOrg dev1 -TargetOrg uat -ObjectName Invoice__c -CustomOnly | Where-Object Difference -eq 'MissingInTarget'
    Custom fields that exist in dev1 but not yet in UAT.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $SourceOrg,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $TargetOrg,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]] $ObjectName,
        [Parameter(Mandatory = $false)][switch] $CustomOnly
    )
    $properties = @('Type', 'Length', 'Precision', 'Scale', 'Nillable', 'Custom', 'ReferenceTo', 'RelationshipName', 'Calculated', 'Formula', 'Unique', 'ExternalId', 'PicklistValues')
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($object in @($ObjectName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)) {
        $sides = @{}
        foreach ($side in @(@('Source', $SourceOrg), @('Target', $TargetOrg))) {
            try {
                $sides[$side[0]] = @(Get-SalesforceFieldInventory -ObjectName $object -CustomOnly:$CustomOnly -TargetOrg $side[1])
            } catch {
                $message = $_.Exception.Message
                if (-not (Test-SalesforceAbsenceError -Message $message)) { throw "Could not read the fields of $object in the $($side[0].ToLowerInvariant()) org $($side[1]): $message" }
                $sides[$side[0]] = $null
            }
        }
        $base = [ordered]@{ ObjectName = $object; FieldName = $null; NamespacePrefix = $null; Difference = $null; Property = $null; SourceValue = $null; TargetValue = $null; SourceOrg = $SourceOrg; TargetOrg = $TargetOrg }
        if (($null -eq $sides['Source']) -or ($null -eq $sides['Target'])) {
            $row = [ordered]@{} + $base
            if (($null -eq $sides['Source']) -and ($null -eq $sides['Target'])) { $row.Difference = 'ObjectMissingInBoth' }
            elseif ($null -eq $sides['Source']) { $row.Difference = 'ObjectMissingInSource' }
            else { $row.Difference = 'ObjectMissingInTarget' }
            $rows.Add((New-SalesforceDifference -Values $row))
            continue
        }
        $source = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
        $target = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($field in $sides['Source']) { $source[[string]$field.Name] = $field }
        foreach ($field in $sides['Target']) { $target[[string]$field.Name] = $field }
        $names = @(@($source.Keys) + @($target.Keys) | Sort-Object -Unique)
        foreach ($name in $names) {
            $inSource = $source.ContainsKey($name)
            $inTarget = $target.ContainsKey($name)
            $field = $null
            if ($inSource) { $field = $source[$name] } else { $field = $target[$name] }
            if (-not ($inSource -and $inTarget)) {
                $row = [ordered]@{} + $base
                $row.FieldName = $field.Name; $row.NamespacePrefix = $field.NamespacePrefix; $row.Property = 'Type'
                if ($inSource) { $row.Difference = 'MissingInTarget'; $row.SourceValue = $field.Type } else { $row.Difference = 'MissingInSource'; $row.TargetValue = $field.Type }
                $rows.Add((New-SalesforceDifference -Values $row))
                continue
            }
            foreach ($property in $properties) {
                $sourceValue = ConvertTo-SalesforceComparableValue -Value $source[$name].$property
                $targetValue = ConvertTo-SalesforceComparableValue -Value $target[$name].$property
                if ([string]::Equals($sourceValue, $targetValue, [System.StringComparison]::Ordinal)) { continue }
                $row = [ordered]@{} + $base
                $row.FieldName = $source[$name].Name; $row.NamespacePrefix = $source[$name].NamespacePrefix
                $row.Difference = 'Changed'; $row.Property = $property; $row.SourceValue = $sourceValue; $row.TargetValue = $targetValue
                $rows.Add((New-SalesforceDifference -Values $row))
            }
        }
    }
    return $rows.ToArray()
}

function Compare-SalesforcePermissions {
    <#
    .SYNOPSIS
    Compares the object and field permissions that named permission sets and profiles grant in two orgs.

    .DESCRIPTION
    Reads the named permission sets and profiles and their ObjectPermissions and FieldPermissions in the source and the target org with SOQL, and returns one object per difference, with Scope (PermissionSet or Profile), Name, Kind (Container, Object or Field), ObjectName, FieldName, Permission, Difference, SourceValue, TargetValue, SourceOrg and TargetOrg. Nothing is deployed or changed in either org.
    Only the permission sets and profiles you name are compared: give -PermissionSet, -Profile or both. A permission set or profile that exists in one org only is reported once, with Kind Container and Difference MissingInTarget, MissingInSource or MissingInBoth, and its permissions are not compared. For one that exists in both, each object permission (Read, Create, Edit, Delete, ViewAllRecords, ModifyAllRecords) and field permission (Read, Edit) that differs is one row with Difference Changed and the two true or false values. An object or field with no permission record in an org has no access there, as in Salesforce, so it compares as false.
    This compares what the named permission sets and profiles grant. It is not a user's effective access, which also depends on their other permission sets and groups, muting permission sets, sharing and the user's licence. -ObjectName limits the comparison to some objects and their fields.
    A query that fails for any reason, such as a missing authorization, throws with the org's name. Identical orgs return nothing. The rows are sorted, so two runs give the same output.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf data query (plugin @salesforce/plugin-data)
        Parameter to flag: -SourceOrg = --target-org; -TargetOrg = --target-org.
        It runs three queries in each org (PermissionSet, ObjectPermissions and FieldPermissions) with --result-format json. Names are passed as quoted SOQL literals.

    .PARAMETER SourceOrg
    Username or alias of the org to compare from. Required. Passed to sf as --target-org for the source queries.

    .PARAMETER TargetOrg
    Username or alias of the org to compare with. Required. Passed to sf as --target-org for the target queries.

    .PARAMETER PermissionSet
    API names of the permission sets to compare. Give this, -Profile or both.

    .PARAMETER Profile
    Names of the profiles to compare, for example 'System Administrator'. Give this, -PermissionSet or both.

    .PARAMETER ObjectName
    Optional. Compare only the permissions on these objects and their fields.

    .EXAMPLE
    Compare-SalesforcePermissions -SourceOrg uat -TargetOrg prod -PermissionSet Sales_Ops -ObjectName Opportunity | Format-Table Kind, ObjectName, FieldName, Permission, SourceValue, TargetValue
    How the Sales_Ops permission set differs on Opportunity between UAT and production.

    .EXAMPLE
    Compare-SalesforcePermissions -SourceOrg dev1 -TargetOrg uat -Profile 'Standard User' | Where-Object Kind -eq 'Object'
    The object permissions of the Standard User profile that differ.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $SourceOrg,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $TargetOrg,
        [Parameter(Mandatory = $false)][string[]] $PermissionSet,
        [Parameter(Mandatory = $false)][string[]] $Profile,
        [Parameter(Mandatory = $false)][string[]] $ObjectName
    )
    $permissionSets = @($PermissionSet | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    $profiles = @($Profile | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    if (($permissionSets.Count + $profiles.Count) -eq 0) { throw 'Give -PermissionSet, -Profile or both: only the permission sets and profiles you name are compared.' }
    $objects = @($ObjectName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)

    $containerFilters = @()
    if ($permissionSets.Count -gt 0) { $containerFilters += '(IsOwnedByProfile = false AND Name IN (' + ((@($permissionSets | ForEach-Object { ConvertTo-SalesforceSoqlLiteral -Value $_ })) -join ', ') + '))' }
    if ($profiles.Count -gt 0) { $containerFilters += '(IsOwnedByProfile = true AND Profile.Name IN (' + ((@($profiles | ForEach-Object { ConvertTo-SalesforceSoqlLiteral -Value $_ })) -join ', ') + '))' }
    $containerQuery = 'SELECT Id, Name, IsOwnedByProfile, Profile.Name FROM PermissionSet WHERE ' + ($containerFilters -join ' OR ')
    $objectFilter = ''
    if ($objects.Count -gt 0) { $objectFilter = ' AND SobjectType IN (' + ((@($objects | ForEach-Object { ConvertTo-SalesforceSoqlLiteral -Value $_ })) -join ', ') + ')' }

    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $grants = @{}
    foreach ($side in @(@('Source', $SourceOrg), @('Target', $TargetOrg))) {
        # Names are matched ignoring case, as Salesforce does; the keys keep the case the org returned.
        $state = @{
            Containers = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
            Object     = New-Object 'System.Collections.Generic.Dictionary[string,bool]' ([System.StringComparer]::OrdinalIgnoreCase)
            Field      = New-Object 'System.Collections.Generic.Dictionary[string,bool]' ([System.StringComparer]::OrdinalIgnoreCase)
        }
        $idToKey = @{}
        foreach ($step in 'Containers', 'Object', 'Field') {
            $query = $containerQuery
            if ($step -ne 'Containers') {
                if ($idToKey.Count -eq 0) { break }
                $parentFilter = 'ParentId IN (' + ((@($idToKey.Keys | Sort-Object | ForEach-Object { ConvertTo-SalesforceSoqlLiteral -Value $_ })) -join ', ') + ')'
                if ($step -eq 'Object') { $query = 'SELECT ParentId, SobjectType, PermissionsRead, PermissionsCreate, PermissionsEdit, PermissionsDelete, PermissionsViewAllRecords, PermissionsModifyAllRecords FROM ObjectPermissions WHERE ' + $parentFilter + $objectFilter }
                else { $query = 'SELECT ParentId, SobjectType, Field, PermissionsRead, PermissionsEdit FROM FieldPermissions WHERE ' + $parentFilter + $objectFilter }
            }
            $arguments = @('data', 'query', '--query', $query, '--target-org', $side[1], '--result-format', 'json')
            $raw = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
            try {
                $records = @(Show-SalesforceResult -Result $raw -ReturnRecords | Where-Object { $null -ne $_ })
            } catch {
                throw "Could not read permissions in the $($side[0].ToLowerInvariant()) org $($side[1]): $($_.Exception.Message)"
            }
            foreach ($record in $records) {
                if ($step -eq 'Containers') {
                    $key = $null
                    if ($record.IsOwnedByProfile -eq $true) {
                        $profileName = $null
                        if ($record.Profile) { $profileName = $record.Profile.Name }
                        if ($profileName) { $key = 'Profile|' + $profileName }
                    } else { $key = 'PermissionSet|' + $record.Name }
                    if ($key) { $state.Containers[$key] = [string]$record.Id; $idToKey[[string]$record.Id] = $key }
                } elseif ($step -eq 'Object') {
                    $key = $idToKey[[string]$record.ParentId]
                    if (-not $key) { continue }
                    foreach ($permission in 'Read', 'Create', 'Edit', 'Delete', 'ViewAllRecords', 'ModifyAllRecords') {
                        $state.Object[($key + '|' + [string]$record.SobjectType + '||' + $permission)] = ($record.('Permissions' + $permission) -eq $true)
                    }
                } else {
                    $key = $idToKey[[string]$record.ParentId]
                    if (-not $key) { continue }
                    foreach ($permission in 'Read', 'Edit') {
                        $state.Field[($key + '|' + [string]$record.SobjectType + '|' + [string]$record.Field + '|' + $permission)] = ($record.('Permissions' + $permission) -eq $true)
                    }
                }
            }
        }
        $grants[$side[0]] = $state
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $requested = @(@($permissionSets | ForEach-Object { 'PermissionSet|' + $_ }) + @($profiles | ForEach-Object { 'Profile|' + $_ }))
    $compared = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $requested) {
        $scope, $name = $key -split '\|', 2
        $inSource = $grants['Source'].Containers.ContainsKey($key)
        $inTarget = $grants['Target'].Containers.ContainsKey($key)
        if ($inSource -and $inTarget) { $compared[$key] = @{ Scope = $scope; Name = $name }; continue }
        $difference = 'MissingInBoth'
        if ($inSource) { $difference = 'MissingInTarget' } elseif ($inTarget) { $difference = 'MissingInSource' }
        $rows.Add([pscustomobject][ordered]@{ Scope = $scope; Name = $name; Kind = 'Container'; ObjectName = $null; FieldName = $null; Permission = $null; Difference = $difference; SourceValue = $inSource; TargetValue = $inTarget; SourceOrg = $SourceOrg; TargetOrg = $TargetOrg })
    }
    foreach ($kind in 'Object', 'Field') {
        $source = $grants['Source'].$kind
        $target = $grants['Target'].$kind
        $keys = New-Object 'System.Collections.Generic.List[string]'
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($candidate in @(@($source.Keys) + @($target.Keys))) { if ($seen.Add($candidate)) { $keys.Add($candidate) } }
        foreach ($permissionKey in $keys) {
            $parts = $permissionKey -split '\|'
            $containerKey = ($parts[0] + '|' + $parts[1])
            if (-not $compared.ContainsKey($containerKey)) { continue }
            $sourceValue = $false
            if ($source.ContainsKey($permissionKey)) { $sourceValue = $source[$permissionKey] }
            $targetValue = $false
            if ($target.ContainsKey($permissionKey)) { $targetValue = $target[$permissionKey] }
            if ($sourceValue -eq $targetValue) { continue }
            $container = $compared[$containerKey]
            $fieldName = $null
            if ($kind -eq 'Field') { $fieldName = $parts[3] }
            $rows.Add([pscustomobject][ordered]@{
                Scope = $container.Scope; Name = $container.Name; Kind = $kind; ObjectName = $parts[2]; FieldName = $fieldName; Permission = $parts[4]
                Difference = 'Changed'; SourceValue = $sourceValue; TargetValue = $targetValue; SourceOrg = $SourceOrg; TargetOrg = $TargetOrg
            })
        }
    }
    return @($rows | Sort-Object -Property Scope, Name, @{ Expression = { @{ Container = 0; Object = 1; Field = 2 }[$_.Kind] } }, ObjectName, FieldName, Permission)
}

function Compare-SalesforceMetadata {
    <#
    .SYNOPSIS
    Compares the metadata components of chosen types in two orgs: components missing from either org and, with -IncludeContent, components whose content differs.

    .DESCRIPTION
    Lists the components of each metadata type in the source and the target org with Get-SalesforceMetadataComponents and returns one object per difference, with MetadataType, FullName, NamespacePrefix, Difference, Detail, SourceValue, TargetValue, SourceOrg and TargetOrg. Nothing is deployed or changed in either org.
    Difference is MissingInTarget or MissingInSource for a component that exists in one org only. With -IncludeContent each type is also retrieved from both orgs into temporary folders (Metadata API format) and the files of components in both orgs are compared after normalising line endings, trailing spaces and blank lines; a file that still differs is one ContentChanged row, with Detail set to its path and SourceValue and TargetValue set to the SHA-256 hash of each normalised file. FullName is then read from the file name. The temporary folders are deleted afterwards.
    A type that an org cannot list or retrieve (an unsupported type, or one that needs a folder, such as Report) is reported as Unsupported or RetrieveFailed, with the CLI message in Detail and the org it applies to in SourceValue or TargetValue, instead of being skipped silently. A missing authorization or other access failure throws with the org's name, so it is never reported as missing components. Identical orgs return nothing. Rows are sorted by type and name.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf project retrieve start (plugin @salesforce/plugin-deploy-retrieve)
        Parameter to flag: -SourceOrg = --target-org; -TargetOrg = --target-org; -MetadataType = --metadata.
        With -IncludeContent it runs sf project retrieve start --metadata <type> --target-metadata-dir <temporary folder> --unzip --json once per type and org; it needs no Salesforce DX project.
        It is also built on other psfdx cmdlets: Get-SalesforceMetadataComponents, which runs sf org list metadata.

    .PARAMETER SourceOrg
    Username or alias of the org to compare from. Required. Passed to sf as --target-org.

    .PARAMETER TargetOrg
    Username or alias of the org to compare with. Required. Passed to sf as --target-org.

    .PARAMETER MetadataType
    Metadata types to compare, for example ApexClass, Flow or CustomObject. Required. With -IncludeContent each is passed to sf as --metadata.

    .PARAMETER IncludeContent
    Optional switch. Also retrieve the components and compare their content. Slower, and it downloads the metadata of these types from both orgs.

    .EXAMPLE
    Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType ApexClass, Flow | Format-Table MetadataType, FullName, Difference
    Classes and flows that exist in only one of the two orgs.

    .EXAMPLE
    Compare-SalesforceMetadata -SourceOrg uat -TargetOrg prod -MetadataType ApexClass -IncludeContent | Where-Object Difference -eq 'ContentChanged'
    Classes whose code differs between UAT and production.

    .LINK
    https://github.com/salesforcecli/plugin-deploy-retrieve

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $SourceOrg,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $TargetOrg,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]] $MetadataType,
        [Parameter(Mandatory = $false)][switch] $IncludeContent
    )
    $rows = New-Object System.Collections.Generic.List[object]
    $sides = @(@('Source', $SourceOrg), @('Target', $TargetOrg))
    $newRow = {
        param($type, $fullName, $namespace, $difference, $detail, $sourceValue, $targetValue)
        [pscustomobject][ordered]@{ MetadataType = $type; FullName = $fullName; NamespacePrefix = $namespace; Difference = $difference; Detail = $detail; SourceValue = $sourceValue; TargetValue = $targetValue; SourceOrg = $SourceOrg; TargetOrg = $TargetOrg }
    }
    foreach ($type in @($MetadataType | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)) {
        $listing = @{}
        $unsupported = $false
        foreach ($side in $sides) {
            try {
                $components = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($component in @(Get-SalesforceMetadataComponents -MetadataType $type -TargetOrg $side[1] | Where-Object { $null -ne $_ })) {
                    if ($component.fullName) { $components[[string]$component.fullName] = $component }
                }
                $listing[$side[0]] = $components
            } catch {
                $message = $_.Exception.Message
                if (-not (Test-SalesforceAbsenceError -Message $message)) { throw "Could not list $type in the $($side[0].ToLowerInvariant()) org $($side[1]): $message" }
                $sourceValue = $null; $targetValue = $null
                if ($side[0] -eq 'Source') { $sourceValue = $side[1] } else { $targetValue = $side[1] }
                $rows.Add((& $newRow $type $null $null 'Unsupported' $message $sourceValue $targetValue))
                $unsupported = $true
            }
        }
        if ($unsupported) { continue }
        $names = @(@($listing['Source'].Keys) + @($listing['Target'].Keys) | Sort-Object -Unique)
        $common = New-Object System.Collections.Generic.List[string]
        foreach ($name in $names) {
            $inSource = $listing['Source'].ContainsKey($name)
            $inTarget = $listing['Target'].ContainsKey($name)
            if ($inSource -and $inTarget) { $common.Add($name); continue }
            $component = $null
            if ($inSource) { $component = $listing['Source'][$name] } else { $component = $listing['Target'][$name] }
            $namespace = $null
            if ($null -ne $component.PSObject.Properties['namespacePrefix']) { $namespace = $component.namespacePrefix }
            if ($inSource) { $rows.Add((& $newRow $type $component.fullName $namespace 'MissingInTarget' $null $component.fullName $null)) }
            else { $rows.Add((& $newRow $type $component.fullName $namespace 'MissingInSource' $null $null $component.fullName)) }
        }
        if (-not $IncludeContent -or $common.Count -eq 0) { continue }

        $work = Join-Path ([System.IO.Path]::GetTempPath()) ('psfdx-compare-' + [guid]::NewGuid().ToString('N'))
        try {
            $files = @{}
            $failed = $false
            foreach ($side in $sides) {
                $folder = Join-Path $work $side[0].ToLowerInvariant()
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
                $arguments = @('project', 'retrieve', 'start', '--metadata', $type, '--target-metadata-dir', $folder, '--unzip', '--target-org', $side[1], '--json')
                $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
                try {
                    $raw = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
                    $null = Show-SalesforceResult -Result $raw
                } catch {
                    $message = $_.Exception.Message
                    # An access failure throws; anything else (an unretrievable type) is reported for that org.
                    if ($message -match '(?i)no authorization|NamedOrgNotFound|NoOrgFound|INVALID_SESSION|expired|access token|ECONN|ETIMEDOUT|ENOTFOUND') { throw "Could not retrieve $type from the $($side[0].ToLowerInvariant()) org $($side[1]): $message" }
                    $sourceValue = $null; $targetValue = $null
                    if ($side[0] -eq 'Source') { $sourceValue = $side[1] } else { $targetValue = $side[1] }
                    $rows.Add((& $newRow $type $null $null 'RetrieveFailed' $message $sourceValue $targetValue))
                    $failed = $true
                    break
                }
                $files[$side[0]] = Get-SalesforceRetrievedFileHash -Folder $folder
            }
            if ($failed) { continue }
            $commonNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($name in $common) { [void]$commonNames.Add($name) }
            # Every file on either side: a file added to or removed from a component in both orgs is a content difference too.
            $paths = New-Object 'System.Collections.Generic.SortedSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($path in @($files['Source'].Keys) + @($files['Target'].Keys)) { [void]$paths.Add($path) }
            foreach ($path in $paths) {
                $sourceHash = $null
                if ($files['Source'].ContainsKey($path)) { $sourceHash = $files['Source'][$path] }
                $targetHash = $null
                if ($files['Target'].ContainsKey($path)) { $targetHash = $files['Target'][$path] }
                if ($sourceHash -eq $targetHash) { continue }
                $owner = Resolve-SalesforceComponentOwner -Path $path -Names $commonNames
                # A file of a component that exists in one org only is already reported as MissingInSource or MissingInTarget.
                if ($owner.Resolved -and -not $owner.Common) { continue }
                $rows.Add((& $newRow $type $owner.FullName $null 'ContentChanged' $path $sourceHash $targetHash))
            }
        } finally {
            if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    # The last key keeps the source org's row before the target org's when the rest are equal (Sort-Object is not stable on Windows PowerShell 5.1).
    return @($rows | Sort-Object -Property MetadataType, @{ Expression = { [string]$_.FullName } }, Difference, @{ Expression = { [string]$_.Detail } }, @{ Expression = { if ($null -ne $_.SourceValue) { 0 } else { 1 } } })
}

# SHA-256 of each retrieved file after normalising line endings, trailing spaces and blank lines, keyed by its path relative to the
# folder that holds package.xml (package.xml itself is left out).
function Get-SalesforceRetrievedFileHash {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)][string] $Folder)
    $hashes = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $manifest = Get-ChildItem -LiteralPath $Folder -Recurse -File -Filter 'package.xml' | Select-Object -First 1
    $root = $Folder
    if ($manifest) { $root = $manifest.DirectoryName }
    $rootFull = (Resolve-Path -LiteralPath $root).ProviderPath.TrimEnd('\', '/')
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $manifestPath = ''
        if ($manifest) { $manifestPath = $manifest.FullName }
        foreach ($file in @(Get-ChildItem -LiteralPath $rootFull -Recurse -File | Where-Object { $_.FullName -ne $manifestPath })) {
            $relative = $file.FullName.Substring($rootFull.Length).TrimStart('\', '/').Replace('\', '/')
            $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
            $text = ConvertFrom-SalesforceTextBytes -Bytes $bytes
            if ($null -ne $text) {
                # Text is normalised; a binary file (not valid UTF-8, or containing NUL bytes) is hashed exactly as it is.
                $lines = @($text.Replace("`r`n", "`n").Replace("`r", "`n").Split("`n") | ForEach-Object { $_.TrimEnd() } | Where-Object { $_ -ne '' })
                $bytes = [System.Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
            }
            $hashes[$relative] = 'sha256:' + (([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant())
        }
    } finally { $sha.Dispose() }
    return $hashes
}

# The text of a file, or $null when it is binary: not valid UTF-8, or containing a NUL byte.
function ConvertFrom-SalesforceTextBytes {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]] $Bytes)
    if ([Array]::IndexOf($Bytes, [byte]0) -ge 0) { return $null }
    try { return (New-Object System.Text.UTF8Encoding($false, $true)).GetString($Bytes) } catch { return $null }
}

# The component a retrieved file belongs to. A Metadata API path is <folder>/<file> for most types (classes/AccountService.cls),
# <folder>/<bundle>/<file> for bundles (aura/Card/CardController.js belongs to Card) and <folder>/<subfolder>/<file> for types in
# folders (reports/Sales/Pipeline.report is Sales/Pipeline). The candidates are tried against the names listed in both orgs; Resolved
# says whether one matched, and Common whether that component is in both orgs. An unmatched file keeps no name rather than a guess.
function Resolve-SalesforceComponentOwner {
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()] $Names
    )
    $parts = @($Path -split '/' | Where-Object { $_ })
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($parts.Count -ge 3) {
        $candidates.Add($parts[1])
        $candidates.Add((Get-SalesforceComponentNameFromFile -Path (($parts[1..($parts.Count - 1)]) -join '/') -KeepFolders))
    }
    $candidates.Add((Get-SalesforceComponentNameFromFile -Path $Path))
    foreach ($candidate in $candidates) {
        if ($Names.Contains($candidate)) { return [pscustomobject]@{ FullName = $candidate; Resolved = $true; Common = $true } }
    }
    return [pscustomobject]@{ FullName = $null; Resolved = $false; Common = $false }
}

# The component name in a Metadata API file path: classes/AccountService.cls-meta.xml and classes/AccountService.cls give AccountService.
# With -KeepFolders the folders before the file name are kept (Sales/Pipeline.report gives Sales/Pipeline).
function Get-SalesforceComponentNameFromFile {
    [CmdletBinding()]
    Param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $false)][switch] $KeepFolders)
    $parts = @($Path -split '/')
    $leaf = $parts[-1]
    if ($leaf.EndsWith('-meta.xml', [System.StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - '-meta.xml'.Length) }
    $dot = $leaf.LastIndexOf('.')
    if ($dot -gt 0) { $leaf = $leaf.Substring(0, $dot) }
    if ($KeepFolders -and $parts.Count -gt 1) { return ((@($parts[0..($parts.Count - 2)]) + $leaf) -join '/') }
    return $leaf
}

#endregion

#region Types and Utilities

function Describe-SalesforceMetadataTypes {
    <#
    .SYNOPSIS
    Lists the metadata types enabled in an org.

    .DESCRIPTION
    Runs sf org list metadata-types and returns the type names (the xmlName of each type), for example ApexClass. With -Detailed it returns the complete object for each type instead: xmlName, directoryName, suffix, inFolder, metaFile and childXmlNames. Returns an empty array when the org reports none. A CLI failure, such as a missing authorization, throws instead of returning an empty list.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf org list metadata-types (plugin @salesforce/plugin-org)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -TargetOrg = --target-org; -OutputFile = --output-file.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .PARAMETER OutputFile
    Path of a file for the CLI to write the full result to (the type names with their suffix, directory and whether they have folders). Passed to sf as --output-file. The folder it goes in must exist. The cmdlet still returns the type names, or the full objects with -Detailed.

    .PARAMETER Detailed
    Optional switch. Return the complete object for each metadata type (xmlName, directoryName, suffix, inFolder, metaFile, childXmlNames) instead of only its name. Applied by psfdx; no CLI flag.

    .EXAMPLE
    Describe-SalesforceMetadataTypes -TargetOrg dev1
    Every metadata type the org supports.

    .EXAMPLE
    Describe-SalesforceMetadataTypes -TargetOrg dev1 -Detailed | Where-Object inFolder | Select-Object xmlName, directoryName
    The metadata types that live in folders, such as Report and EmailTemplate.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-org

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][string] $OutputFile,
        [Parameter(Mandatory = $false)][switch] $Detailed
    )
    $arguments = @('org', 'list', 'metadata-types')
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) {
        $arguments += @('--target-org', $TargetOrg)
    }
    if ($OutputFile) {
        $outputParent = Split-Path -Path $OutputFile -Parent
        if ($outputParent -and -not (Test-Path -LiteralPath $outputParent)) { throw "Output folder '$outputParent' does not exist." }
        $arguments += @('--output-file', $OutputFile)
    }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    $details = Show-SalesforceResult -Result $result
    $metadataObjects = $null
    if (($null -ne $details) -and ($null -ne $details.PSObject.Properties['metadataObjects'])) { $metadataObjects = $details.metadataObjects }
    if (-not $metadataObjects) {
        return @()
    }
    if ($Detailed) { return @($metadataObjects | Where-Object { $null -ne $_ }) }
    return $metadataObjects |
        ForEach-Object { $_.xmlName } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
}

function Get-SalesforceMetadataComponents {
    <#
    .SYNOPSIS
    Lists the metadata components of one type that exist in an org.

    .DESCRIPTION
    Runs sf org list metadata for a metadata type, for example ApexClass or CustomObject, and returns one object per component (fullName, fileName, type, id, createdDate, lastModifiedDate and who changed it). Use Describe-SalesforceMetadataTypes to see which types an org has. Types that live in folders, such as Report or EmailTemplate, need -Folder.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf org list metadata (plugin @salesforce/plugin-org)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -MetadataType = --metadata-type; -Folder = --folder; -OutputFile = --output-file; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER MetadataType
    Metadata type to list, for example ApexClass. Passed to sf as --metadata-type. Required. Tab completion offers the org's types and the types the CLI lists; a type in neither gives a warning but is still passed.

    .PARAMETER Folder
    Folder that holds the components, for types that are stored in folders. Passed to sf as --folder.

    .PARAMETER OutputFile
    Path of a file for the CLI to write the result to. Passed to sf as --output-file. The folder it goes in must exist. The cmdlet still returns the components.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    Get-SalesforceMetadataComponents -MetadataType ApexClass -TargetOrg dev1 | Select-Object fullName, lastModifiedDate
    Every Apex class in dev1 and when it last changed.

    .EXAMPLE
    Get-SalesforceMetadataComponents -MetadataType Report -Folder Sales -TargetOrg dev1
    The reports in the Sales folder.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-org

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ArgumentCompleter({ & (Get-Module psfdx-metadata -All | Select-Object -First 1) { Complete-SalesforceMetadataType @args } @args })][string] $MetadataType,
        [Parameter(Mandatory = $false)][string] $Folder,
        [Parameter(Mandatory = $false)][string] $OutputFile,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    Write-SalesforceMetadataTypeWarning -Type $MetadataType -TargetOrg $TargetOrg
    if ($OutputFile) {
        $outputParent = Split-Path -Path $OutputFile -Parent
        if ($outputParent -and -not (Test-Path -LiteralPath $outputParent)) { throw "Output folder '$outputParent' does not exist." }
    }
    $arguments = @('org', 'list', 'metadata', '--metadata-type', $MetadataType)
    if ($Folder) { $arguments += @('--folder', $Folder) }
    if ($OutputFile) { $arguments += @('--output-file', $OutputFile) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function Build-SalesforceQuery {
    <#
    .SYNOPSIS
    Builds a SELECT statement that lists every field of an object.

    .DESCRIPTION
    Reads the object's fields with Describe-SalesforceFields and returns the query text, for example SELECT Id,Name FROM Account. Use the switches to leave out groups of fields. Returns an empty string when the object has no fields. Field and object names are checked so only valid API names end up in the query.

    SALESFORCE CLI
        This cmdlet does not run an sf command.
        It is built on other psfdx cmdlets: Describe-SalesforceFields. They run the sf commands; this cmdlet adds PowerShell logic on top.

    .PARAMETER ObjectName
    API name of the object. Required.

    .PARAMETER TargetOrg
    Username or alias of the org to describe. If omitted, the Salesforce CLI uses the default target org.

    .PARAMETER UseToolingApi
    Describe a Tooling API object instead of a standard or custom one.

    .PARAMETER ExcludeAuditFields
    Leave out CreatedById, CreatedDate, LastModifiedById, LastModifiedDate, SystemModstamp and IsDeleted.

    .PARAMETER ExcludeNameFields
    Leave out Name, FirstName, LastName and Subject.

    .PARAMETER ExcludeContextFields
    Leave out OwnerId, RecordTypeId, CurrencyIsoCode and Division.

    .EXAMPLE
    Build-SalesforceQuery -ObjectName Account -ExcludeAuditFields -TargetOrg dev1
    A query for the fields of Account without the audit fields.

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $ObjectName,
        [Parameter(Mandatory = $false)][string] $TargetOrg,
        [Parameter(Mandatory = $false)][switch] $UseToolingApi,

        [Parameter(Mandatory = $false)][switch] $ExcludeAuditFields,
        [Parameter(Mandatory = $false)][switch] $ExcludeNameFields,
        [Parameter(Mandatory = $false)][switch] $ExcludeContextFields
    )
    $fields = Describe-SalesforceFields -ObjectName $ObjectName -TargetOrg $TargetOrg -UseToolingApi:$UseToolingApi
    if ($null -eq $fields) {
        return ""
    }

    $fieldNames = @()
    foreach ($field in $fields) {
        $fieldNames += $field.name
    }
    if ($ExcludeAuditFields) {
        $auditFields = @(
            'CreatedById',
            'CreatedDate',
            'LastModifiedById',
            'LastModifiedDate',
            'SystemModstamp',
            'IsDeleted'
        )
        $fieldNames = $fieldNames | Where-Object { $auditFields -notcontains $_ }
    }
    if ($ExcludeNameFields) {
        $nameFields = @(
            'Name',
            'FirstName',
            'LastName',
            'Subject'
        )
        $fieldNames = $fieldNames | Where-Object { $nameFields -notcontains $_ }
    }
    if ($ExcludeContextFields) {
        $contextFields = @(
            'OwnerId',
            'RecordTypeId',
            'CurrencyIsoCode',
            'Division'
        )
        $fieldNames = $fieldNames | Where-Object { $contextFields -notcontains $_ }
    }
    $fieldNames = @($fieldNames)
    if ($fieldNames.Count -eq 0) {
        # Every field was excluded; 'SELECT FROM X' is not valid SOQL
        return ""
    }

    return "SELECT " + (@($fieldNames | ForEach-Object { ConvertTo-SalesforceSoqlIdentifier -Value $_ }) -join ",") + " FROM " + (ConvertTo-SalesforceSoqlIdentifier -Value $ObjectName)
}

#endregion

#region Custom Metadata Types

# Wraps sf cmdt generate object, field, record, records and fromorg. They write metadata files into the current Salesforce DX project and return the CLI result as an object; only fromorg reads an org.

function New-SalesforceCustomMetadataType {
    <#
    .SYNOPSIS
    Creates the files of a new custom metadata type in the project.

    .DESCRIPTION
    Runs sf cmdt generate object, which writes the metadata file of a custom metadata type under a folder named <TypeName>__mdt. It works on local files and needs no org; run it inside a Salesforce DX project. Add fields with New-SalesforceCustomMetadataField and records with New-SalesforceCustomMetadataRecord. The result lists the type name, label, plural label and visibility.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf cmdt generate object (plugin @salesforce/plugin-custom-metadata)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -TypeName = --type-name; -Label = --label; -PluralLabel = --plural-label; -Visibility = --visibility; -OutputDirectory = --output-directory.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER TypeName
    Unique API name of the custom metadata type, without the __mdt suffix, for example MyCustomType. Letters, digits and underscores only. Passed to sf as --type-name. Required.

    .PARAMETER Label
    Label of the type. By default the CLI uses the type name. Passed to sf as --label.

    .PARAMETER PluralLabel
    Plural form of the label. By default the CLI uses the label. Passed to sf as --plural-label.

    .PARAMETER Visibility
    Who can see the type. Valid values: PackageProtected, Protected, Public. The CLI default is Public. Passed to sf as --visibility.

    .PARAMETER OutputDirectory
    Folder to write the type to, for example force-app/main/default/objects. By default the CLI writes to a <TypeName>__mdt folder in the current folder. Passed to sf as --output-directory.

    .EXAMPLE
    New-SalesforceCustomMetadataType -TypeName Feature_Flag -Label 'Feature Flag' -PluralLabel 'Feature Flags' -Visibility Protected -OutputDirectory force-app/main/default/objects
    Create a protected type in the project's objects folder.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-custom-metadata

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $TypeName,
        [Parameter(Mandatory = $false)][string] $Label,
        [Parameter(Mandatory = $false)][string] $PluralLabel,
        [Parameter(Mandatory = $false)][ValidateSet('PackageProtected', 'Protected', 'Public')][string] $Visibility,
        [Parameter(Mandatory = $false)][string] $OutputDirectory
    )
    $arguments = @('cmdt', 'generate', 'object', '--type-name', $TypeName)
    if ($Label) { $arguments += @('--label', $Label) }
    if ($PluralLabel) { $arguments += @('--plural-label', $PluralLabel) }
    if ($Visibility) { $arguments += @('--visibility', (@('PackageProtected', 'Protected', 'Public') | Where-Object { $_ -eq $Visibility } | Select-Object -First 1)) }
    if ($OutputDirectory) { $arguments += @('--output-directory', $OutputDirectory) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function New-SalesforceCustomMetadataField {
    <#
    .SYNOPSIS
    Creates the file of a new field of a custom metadata type.

    .DESCRIPTION
    Runs sf cmdt generate field, which writes a field definition file. Point -OutputDirectory at the type's folder, for example force-app/main/default/objects/MyCmdt__mdt, so the file lands in its fields folder. It works on local files and needs no org. A Picklist field needs -PicklistValues; -DecimalPlaces is for Number and Percent fields.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf cmdt generate field (plugin @salesforce/plugin-custom-metadata)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Name = --name; -Type = --type; -Label = --label; -DecimalPlaces = --decimal-places; -PicklistValues = --picklist-values; -OutputDirectory = --output-directory.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Name
    Unique API name of the field, without the __c suffix. Letters, digits and underscores only. Passed to sf as --name. Required.

    .PARAMETER Type
    Type of the field. Valid values: Checkbox, Date, DateTime, Email, Number, Percent, Phone, Picklist, Text, TextArea, LongTextArea, Url. Passed to sf as --type. Required.

    .PARAMETER Label
    Label of the field. By default the CLI uses the name. Passed to sf as --label.

    .PARAMETER DecimalPlaces
    Number of decimal places, for a Number or Percent field. Passed to sf as --decimal-places.

    .PARAMETER PicklistValues
    Values of a Picklist field. Each value is passed as its own --picklist-values. Required for a Picklist field. Passed to sf as --picklist-values.

    .PARAMETER OutputDirectory
    Folder to write the field definition to. By default the CLI writes to a fields folder in the current folder. Passed to sf as --output-directory.

    .EXAMPLE
    New-SalesforceCustomMetadataField -Name Mode -Type Picklist -PicklistValues On, Off, Auto -OutputDirectory force-app/main/default/objects/Feature_Flag__mdt
    Add a picklist field to a type.

    .EXAMPLE
    New-SalesforceCustomMetadataField -Name Threshold -Type Number -DecimalPlaces 2 -OutputDirectory force-app/main/default/objects/Feature_Flag__mdt
    Add a number field with two decimal places.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-custom-metadata

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $Name,
        [Parameter(Mandatory = $true)][ValidateSet('Checkbox', 'Date', 'DateTime', 'Email', 'Number', 'Percent', 'Phone', 'Picklist', 'Text', 'TextArea', 'LongTextArea', 'Url')][string] $Type,
        [Parameter(Mandatory = $false)][string] $Label,
        [Parameter(Mandatory = $false)][ValidateRange(0, 18)][int] $DecimalPlaces,
        [Parameter(Mandatory = $false)][string[]] $PicklistValues,
        [Parameter(Mandatory = $false)][string] $OutputDirectory
    )
    # ValidateSet ignores case, but the CLI does not: send the type spelled the way the CLI lists it.
    $Type = @('Checkbox', 'Date', 'DateTime', 'Email', 'Number', 'Percent', 'Phone', 'Picklist', 'Text', 'TextArea', 'LongTextArea', 'Url') | Where-Object { $_ -eq $Type } | Select-Object -First 1
    $values = @($PicklistValues | Where-Object { $_ })
    if ($Type -eq 'Picklist' -and $values.Count -eq 0) { throw 'A Picklist field needs -PicklistValues.' }
    if ($Type -ne 'Picklist' -and $values.Count -gt 0) { throw '-PicklistValues is only for a Picklist field.' }
    if ($PSBoundParameters.ContainsKey('DecimalPlaces') -and $Type -notin 'Number', 'Percent') { throw '-DecimalPlaces is only for a Number or Percent field.' }
    $arguments = @('cmdt', 'generate', 'field', '--name', $Name, '--type', $Type)
    if ($Label) { $arguments += @('--label', $Label) }
    if ($PSBoundParameters.ContainsKey('DecimalPlaces')) { $arguments += @('--decimal-places', $DecimalPlaces) }
    foreach ($value in $values) { $arguments += @('--picklist-values', $value) }
    if ($OutputDirectory) { $arguments += @('--output-directory', $OutputDirectory) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function New-SalesforceCustomMetadataRecord {
    <#
    .SYNOPSIS
    Creates the file of a new record of a custom metadata type.

    .DESCRIPTION
    Runs sf cmdt generate record, which writes a record file. The type must already be in the project (-InputDirectory says where to read its definition from). Give the field values as a hashtable in -Values, for example @{ Color__c = 'Red'; Size__c = 32 }; each pair is passed to the CLI as Field=Value. It works on local files and needs no org.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf cmdt generate record (plugin @salesforce/plugin-custom-metadata)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -TypeName = --type-name; -RecordName = --record-name; -Label = --label; -Protected = --protected; -InputDirectory = --input-directory; -OutputDirectory = --output-directory.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER TypeName
    API name of the custom metadata type. The CLI needs the __mdt suffix, for example MyCmdt__mdt. Passed to sf as --type-name. Required.

    .PARAMETER RecordName
    Name of the new record. Passed to sf as --record-name. Required.

    .PARAMETER Label
    Label of the record. By default the CLI uses the record name. Passed to sf as --label.

    .PARAMETER Protected
    Protect the record when it is in a managed package. The switch sends the value true; without it the CLI default, false, applies. Passed to sf as --protected.

    .PARAMETER Values
    Field values as field name and value pairs. Field names are checked; a value may not contain a double quote or a line break. Each pair is passed to sf as Field=Value.

    .PARAMETER InputDirectory
    Folder to read the type definition from. The CLI default is force-app/main/default/objects. The folder must exist. Passed to sf as --input-directory.

    .PARAMETER OutputDirectory
    Folder to write the record to. The CLI default is force-app/main/default/customMetadata. Passed to sf as --output-directory.

    .EXAMPLE
    New-SalesforceCustomMetadataRecord -TypeName Feature_Flag__mdt -RecordName Checkout -Label 'Checkout' -Values @{ Mode__c = 'On'; Threshold__c = 2.5 }
    Create a record with two field values.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-custom-metadata

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $TypeName,
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $RecordName,
        [Parameter(Mandatory = $false)][string] $Label,
        [Parameter(Mandatory = $false)][switch] $Protected,
        [Parameter(Mandatory = $false)][System.Collections.IDictionary] $Values,
        [Parameter(Mandatory = $false)][string] $InputDirectory,
        [Parameter(Mandatory = $false)][string] $OutputDirectory
    )
    if ($InputDirectory -and -not (Test-Path -LiteralPath $InputDirectory -PathType Container)) { throw "Input directory '$InputDirectory' does not exist." }
    $pairs = @()
    if ($null -ne $Values) {
        foreach ($key in $Values.Keys) {
            $field = [string] $key
            if ($field -notmatch '^[A-Za-z][A-Za-z0-9_]*\z') { throw "'$field' is not a valid field name." }
            # A PowerShell boolean prints as True or False, which is not a valid XML boolean in the record file: write true or false.
            if ($Values[$key] -is [bool]) { $text = if ($Values[$key]) { 'true' } else { 'false' } }
            else { $text = [System.Convert]::ToString($Values[$key], [System.Globalization.CultureInfo]::InvariantCulture) }
            if ($text -match '["\r\n]') { throw "The value of '$field' contains a double quote or a line break, which the CLI cannot take safely." }
            $pairs += "$field=$text"
        }
    }
    $arguments = @('cmdt', 'generate', 'record', '--type-name', $TypeName, '--record-name', $RecordName)
    if ($Label) { $arguments += @('--label', $Label) }
    if ($Protected) { $arguments += @('--protected', 'true') }
    if ($InputDirectory) { $arguments += @('--input-directory', $InputDirectory) }
    if ($OutputDirectory) { $arguments += @('--output-directory', $OutputDirectory) }
    $arguments += $pairs
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function New-SalesforceCustomMetadataRecordsFromCsv {
    <#
    .SYNOPSIS
    Creates custom metadata record files from the rows of a CSV file.

    .DESCRIPTION
    Runs sf cmdt generate records, which writes one record file per CSV row. The type must already be in the project. The Name column gives each record its name unless you pick another with -NameColumn; the other columns are field names. It returns one object per record. It works on local files and needs no org.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf cmdt generate records (plugin @salesforce/plugin-custom-metadata)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Csv = --csv; -TypeName = --type-name; -NameColumn = --name-column; -InputDirectory = --input-directory; -OutputDirectory = --output-directory.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Csv
    Path of the CSV file. The file must exist. Passed to sf as --csv. Required.

    .PARAMETER TypeName
    API name of the custom metadata type. The CLI adds the __mdt suffix when it is left off. Passed to sf as --type-name. Required.

    .PARAMETER NameColumn
    CSV column that gives each record its name. The CLI default is Name. Passed to sf as --name-column.

    .PARAMETER InputDirectory
    Folder to read the type definition from. The CLI default is force-app/main/default/objects. The folder must exist. Passed to sf as --input-directory.

    .PARAMETER OutputDirectory
    Folder to write the records to. The CLI default is force-app/main/default/customMetadata. Passed to sf as --output-directory.

    .EXAMPLE
    New-SalesforceCustomMetadataRecordsFromCsv -Csv .\flags.csv -TypeName Feature_Flag -NameColumn Key
    One record per row, named from the Key column.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-custom-metadata

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Csv,
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $TypeName,
        [Parameter(Mandatory = $false)][string] $NameColumn,
        [Parameter(Mandatory = $false)][string] $InputDirectory,
        [Parameter(Mandatory = $false)][string] $OutputDirectory
    )
    if (-not (Test-Path -LiteralPath $Csv -PathType Leaf)) { throw "CSV file '$Csv' does not exist." }
    if ($InputDirectory -and -not (Test-Path -LiteralPath $InputDirectory -PathType Container)) { throw "Input directory '$InputDirectory' does not exist." }
    $arguments = @('cmdt', 'generate', 'records', '--csv', $Csv, '--type-name', $TypeName)
    if ($NameColumn) { $arguments += @('--name-column', $NameColumn) }
    if ($InputDirectory) { $arguments += @('--input-directory', $InputDirectory) }
    if ($OutputDirectory) { $arguments += @('--output-directory', $OutputDirectory) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

function New-SalesforceCustomMetadataTypeFromOrg {
    <#
    .SYNOPSIS
    Creates a custom metadata type, and a record for every row, from an object in an org.

    .DESCRIPTION
    Runs sf cmdt generate fromorg. It reads the fields and the records of a custom object or custom setting in the org and writes a custom metadata type with those fields and one record per row into the project, so you can move the data to custom metadata. A field of a type that custom metadata does not support becomes a text field, unless you pass -IgnoreUnsupported. Only local files are written; nothing in the org changes.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf cmdt generate fromorg (plugin @salesforce/plugin-custom-metadata)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -DevName = --dev-name; -SObject = --sobject; -Label = --label; -PluralLabel = --plural-label; -Visibility = --visibility; -IgnoreUnsupported = --ignore-unsupported; -TypeOutputDirectory = --type-output-directory; -RecordsOutputDirectory = --records-output-dir; -TargetOrg = --target-org.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER DevName
    API name for the new custom metadata type, without the __mdt suffix. Passed to sf as --dev-name. Required.

    .PARAMETER SObject
    API name of the object in the org to copy, for example My_Settings__c. Passed to sf as --sobject. Required.

    .PARAMETER Label
    Label of the type. By default the CLI uses the name. Passed to sf as --label.

    .PARAMETER PluralLabel
    Plural form of the label. By default the CLI uses the label. Passed to sf as --plural-label.

    .PARAMETER Visibility
    Who can see the type. Valid values: PackageProtected, Protected, Public. The CLI default is Public. Passed to sf as --visibility.

    .PARAMETER IgnoreUnsupported
    Leave out fields of an unsupported type instead of turning them into text fields. Adds --ignore-unsupported.

    .PARAMETER TypeOutputDirectory
    Folder to write the type to. The CLI default is force-app/main/default/objects. Passed to sf as --type-output-directory.

    .PARAMETER RecordsOutputDirectory
    Folder to write the records to. The CLI default is force-app/main/default/customMetadata. Passed to sf as --records-output-dir.

    .PARAMETER TargetOrg
    Username or alias of the target org. Not required if the `target-org` configuration variable is already set. Passed to sf as --target-org.

    .EXAMPLE
    New-SalesforceCustomMetadataTypeFromOrg -DevName App_Config -SObject App_Config__c -IgnoreUnsupported -TargetOrg dev1
    Turn the App_Config__c custom setting into a custom metadata type.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-custom-metadata

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $DevName,
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $SObject,
        [Parameter(Mandatory = $false)][string] $Label,
        [Parameter(Mandatory = $false)][string] $PluralLabel,
        [Parameter(Mandatory = $false)][ValidateSet('PackageProtected', 'Protected', 'Public')][string] $Visibility,
        [Parameter(Mandatory = $false)][switch] $IgnoreUnsupported,
        [Parameter(Mandatory = $false)][string] $TypeOutputDirectory,
        [Parameter(Mandatory = $false)][string] $RecordsOutputDirectory,
        [Parameter(Mandatory = $false)][string] $TargetOrg
    )
    $arguments = @('cmdt', 'generate', 'fromorg', '--dev-name', $DevName, '--sobject', $SObject)
    if ($Label) { $arguments += @('--label', $Label) }
    if ($PluralLabel) { $arguments += @('--plural-label', $PluralLabel) }
    if ($Visibility) { $arguments += @('--visibility', (@('PackageProtected', 'Protected', 'Public') | Where-Object { $_ -eq $Visibility } | Select-Object -First 1)) }
    if ($IgnoreUnsupported) { $arguments += '--ignore-unsupported' }
    if ($TypeOutputDirectory) { $arguments += @('--type-output-directory', $TypeOutputDirectory) }
    if ($RecordsOutputDirectory) { $arguments += @('--records-output-dir', $RecordsOutputDirectory) }
    if ($PSBoundParameters.ContainsKey('TargetOrg') -and -not [string]::IsNullOrWhiteSpace($TargetOrg)) { $arguments += @('--target-org', $TargetOrg) }
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

#endregion

#region Schema generators

# Wraps sf schema generate sobject, field, platformevent and tab. They write metadata files into the current Salesforce DX project. Three of them are interactive and run through Invoke-Salesforce -Interactive; tab takes everything from its parameters.

function Assert-SalesforceInteractiveSession {
    # Private: stops with a clear message when the session cannot ask questions, so an interactive generator does not wait for input that never comes.
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][string] $Command
    )
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw "$Command asks questions, so it needs a terminal. Run it in an interactive PowerShell session, not in a script, job or pipeline whose input or output is redirected."
    }
}

function New-SalesforceCustomObject {
    <#
    .SYNOPSIS
    Creates the source files of a new custom object in the project, asking questions.

    .DESCRIPTION
    Runs sf schema generate sobject, which writes the metadata files of a custom object, with its Name field. It is interactive: it asks you questions (the API name, plural label, field type and so on, with suggestions based on the label), so it needs a terminal and a Salesforce DX project folder. Run it as a plain command. If you assign its output to a variable or pipe it, PowerShell captures the output and you cannot see the questions. It returns nothing; the files it writes are the result. Use -UseDefaultFeatures to switch on the optional features, such as reports and search, without being asked about each. To add fields afterwards use New-SalesforceCustomField.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf schema generate sobject (plugin @salesforce/plugin-sobject)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Label = --label; -UseDefaultFeatures = --use-default-features.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Label
    Label of the custom object, for example My Object. The command suggests the API name and plural label from it. Passed to sf as --label. Required.

    .PARAMETER UseDefaultFeatures
    Turn on all the optional object features without asking. Adds --use-default-features.

    .EXAMPLE
    New-SalesforceCustomObject -Label 'Invoice' -UseDefaultFeatures
    Create the Invoice object and answer the rest of the questions at the prompt.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-sobject

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $Label,
        [Parameter(Mandatory = $false)][switch] $UseDefaultFeatures
    )
    Assert-SalesforceInteractiveSession -Command 'sf schema generate sobject'
    $arguments = @('schema', 'generate', 'sobject', '--label', $Label)
    if ($UseDefaultFeatures) { $arguments += '--use-default-features' }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments -Interactive @commonParams
}

function New-SalesforceCustomField {
    <#
    .SYNOPSIS
    Creates the source files of a new custom field on an object in the project, asking questions.

    .DESCRIPTION
    Runs sf schema generate field, which writes the metadata file of a custom field on a standard or custom object. The object's source files must already be in the project (retrieve them first if they are not). It is interactive: it asks you questions (the API name, plural label, field type and so on, with suggestions based on the label), so it needs a terminal and a Salesforce DX project folder. Run it as a plain command. If you assign its output to a variable or pipe it, PowerShell captures the output and you cannot see the questions. It returns nothing; the files it writes are the result.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf schema generate field (plugin @salesforce/plugin-sobject)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Label = --label; -ObjectDirectory = --object.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Label
    Label of the field, for example Invoice Total. The command suggests the API name from it. Passed to sf as --label. Required.

    .PARAMETER ObjectDirectory
    Folder that holds the object's source files, for example force-app/main/default/objects/Invoice__c. If you leave it out the command asks for the object. The folder must exist. Passed to sf as --object.

    .EXAMPLE
    New-SalesforceCustomField -Label 'Invoice Total' -ObjectDirectory force-app/main/default/objects/Invoice__c
    Add a field to the Invoice object and answer the questions about its type.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-sobject

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $Label,
        [Parameter(Mandatory = $false)][string] $ObjectDirectory
    )
    if ($ObjectDirectory -and -not (Test-Path -LiteralPath $ObjectDirectory -PathType Container)) { throw "Object folder '$ObjectDirectory' does not exist." }
    Assert-SalesforceInteractiveSession -Command 'sf schema generate field'
    $arguments = @('schema', 'generate', 'field', '--label', $Label)
    if ($ObjectDirectory) { $arguments += @('--object', $ObjectDirectory) }
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments -Interactive @commonParams
}

function New-SalesforcePlatformEvent {
    <#
    .SYNOPSIS
    Creates the source files of a new platform event in the project, asking questions.

    .DESCRIPTION
    Runs sf schema generate platformevent, which writes the metadata file of a platform event. It is interactive: it asks you questions (the API name, plural label, field type and so on, with suggestions based on the label), so it needs a terminal and a Salesforce DX project folder. Run it as a plain command. If you assign its output to a variable or pipe it, PowerShell captures the output and you cannot see the questions. It returns nothing; the files it writes are the result.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf schema generate platformevent (plugin @salesforce/plugin-sobject)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -Label = --label.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER Label
    Label of the platform event, for example Order Shipped. The command suggests the API name from it. Passed to sf as --label. Required.

    .EXAMPLE
    New-SalesforcePlatformEvent -Label 'Order Shipped'
    Create the platform event and answer the rest of the questions at the prompt.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-sobject

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $Label
    )
    Assert-SalesforceInteractiveSession -Command 'sf schema generate platformevent'
    $arguments = @('schema', 'generate', 'platformevent', '--label', $Label)
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    Invoke-Salesforce -FilePath 'sf' -Arguments $arguments -Interactive @commonParams
}

function New-SalesforceCustomTab {
    <#
    .SYNOPSIS
    Creates the source file of a new custom tab for a custom object.

    .DESCRIPTION
    Runs sf schema generate tab, which writes a custom tab file. Unlike the other schema generators it asks no questions: everything comes from the parameters. Run it inside a Salesforce DX project. The custom object's own source files do not have to be in the project. It returns the CLI result as an object.

    SALESFORCE CLI
        Executable: sf. PSFDX checks for Salesforce CLI v2 or newer and caches the executable path in the current session.
        Command run: sf schema generate tab (plugin @salesforce/plugin-sobject)
          Every flag of this command is passed by some psfdx cmdlet (apart from --flags-dir and --api-version).
        Parameter to flag: -ObjectName = --object; -Directory = --directory; -Icon = --icon.
        psfdx adds --json when it needs to read the result. It does not pass --api-version or --flags-dir.

    .PARAMETER ObjectName
    API name of the custom object the tab is for, for example Invoice__c. Letters, digits and underscores only. Passed to sf as --object. Required.

    .PARAMETER Directory
    Path of the tabs folder that will hold the tab file, for example force-app/main/default/tabs. The folder must already exist; the CLI does not create it. Passed to sf as --directory. Required.

    .PARAMETER Icon
    Number from 1 to 100 that picks the tab's color scheme and icon. The CLI default is 1, which is also used here. Passed to sf as --icon.

    .EXAMPLE
    New-SalesforceCustomTab -ObjectName Invoice__c -Directory force-app/main/default/tabs -Icon 54
    Create a tab for the Invoice object with icon 54.

    .LINK
    https://developer.salesforce.com/docs/platform/salesforce-cli-reference/guide/cli_reference.html

    .LINK
    https://github.com/salesforcecli/plugin-sobject

    .LINK
    https://github.com/tonygward/psfdx/blob/main/docs/cli-parity.md

    .LINK
    https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_commonparameters
    #>
    [CmdletBinding()]
    Param(
        [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]*\z')][string] $ObjectName,
        [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string] $Directory,
        [Parameter(Mandatory = $false)][ValidateRange(1, 100)][int] $Icon
    )
    # The CLI does not create the tabs folder and fails with a bare ENOENT when it is missing.
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { throw "Tabs folder '$Directory' does not exist. Create it first, for example force-app/main/default/tabs." }
    if (-not $PSBoundParameters.ContainsKey('Icon')) { $Icon = 1 }
    $arguments = @('schema', 'generate', 'tab', '--object', $ObjectName, '--directory', $Directory, '--icon', $Icon)
    $arguments += '--json'
    $commonParams = Get-PsfdxCommonParameterSplat -BoundParameters $PSBoundParameters
    $result = Invoke-Salesforce -FilePath 'sf' -Arguments $arguments @commonParams
    return Show-SalesforceResult -Result $result
}

#endregion

