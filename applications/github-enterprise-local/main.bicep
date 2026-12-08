// Single-command GHES deployment. Publishes both template specs before deploying the two WO stages.
@description('Azure Local cluster name')
param clusterName string

@description('Required cluster-local path to the source GHES VHDX.')
param LocalSharePath string

@description('Resource ID of the Azure Local storage container used by the image and VM configuration.')
param StoragePathId string

@description('Name of the logical network resource.')
param LogicalNetworkName string

@description('Static IP assigned to GHES and the start of the workload IP pool.')
param StartIp string

@description('End of the workload IP pool.')
param EndIp string

@description('Required name of the GHES virtual machine and Arc machine.')
@minLength(1)
param VmName string

@description('Administrator username for the GHES VM.')
param AdminUsername string

@description('Administrator password.')
@secure()
param AdminPassword string

@description('Number of virtual processors assigned to the VM. Input values: 4, 8, 16 or 32 vCPUs.')
@minValue(4)
@maxValue(32)
@allowed([
  4
  8
  16
  32
])
param CPU int = 16

@description('Memory assigned to the VM in MB. Supported range: 32768-131072 MB.')
@minValue(32768)
@maxValue(131072)
param Memory int = 32768

@description('Size of each data disk in GB. Minimum value is 500')
@minValue(500)
param DiskSizeGB int = 500

@description('Canonical ARM resource ID of an existing RBAC-enabled Key Vault. The vault may be in any resource group or subscription in the same Entra tenant.')
@minLength(80)
param KeyVaultResourceId string

@description('GitHub Management Console password.')
@secure()
param GithubManagementConsolePassword string

@description('Base64-encoded GHES .ghl license file.')
@secure()
param LicenseBase64 string

@description('Leave blank if tenant has no context.')
param existingContextId string = ''

@description('Optional domain controller DNS hostname, e.g. dc01.corp.contoso.com. Do not include a scheme or port. LDAP configuration requires the complete set.')
param DomainController string = ''

@description('Optional LDAP base domain name in distinguished-name format, e.g. DC=corp,DC=contoso,DC=com for corp.contoso.com. To scope searches to an OU, use OU=Employees,DC=corp,DC=contoso,DC=com.')
param LdapBaseDomainName string = ''

@description('Optional AD account used by GHES to query LDAP. Supply its UPN, e.g. ghesadmin@corp.contoso.com, or full distinguished name. This is not the VM or Management Console username.')
param GHESAdminUsername string = ''

@description('Optional password for the AD account in GHESAdminUsername; written to Key Vault only when supplied. This is not the VM or Management Console password.')
@maxLength(4096)
@secure()
param GHESAdminPassword string = ''

@description('Optional comma-separated LDAP groups.')
param LdapUserGroups string = ''

@description('Optional LDAP site-admin group.')
param LdapAdminGroup string = ''

@description('LDAP connection method. SSL uses port 636; Plain uses port 389. The port is set automatically.')
@allowed([
  'Plain'
  'SSL'
])
param LdapMethod string = 'SSL'

@description('Optional base64 PEM TLS certificate/full chain; written to Key Vault only when supplied.')
@maxLength(24000)
@secure()
param TlsCertificateBase64 string = ''

@description('Optional base64 unencrypted RSA private key; written to Key Vault only when supplied.')
@maxLength(24000)
@secure()
param TlsPrivateKeyBase64 string = ''

@description('Optional base64 PEM CA, processed only with TLS.')
@maxLength(24000)
@secure()
param TlsCaBase64 string = ''

@description('Optional single OpenSSH public key.')
param SshPublicKey string = ''

@description('Azure location for GHES deployment resources.')
param Location string = 'eastus'
@description('Name of the Workload Orchestration cloud target.')
param cloudTargetName string = 'cloud-target'
@description('Name of the context created when existingContextId is blank.')
param contextName string = 'defaultContext'
@description('Default hierarchy name when the context has no hierarchy.')
param contextHierarchyName string = 'line'
@description('Shared capability registered on the context, target and solutions.')
param infraCapabilityName string = 'ghes-infrastructure'
@description('Infrastructure solution-template name.')
param ghesSolutionTemplateName string = 'ghes-solution-template'
@description('Post-configuration solution-template name.')
param ghesPostConfigSolutionTemplateName string = 'ghes-postconfig-template'
@description('Create-only infrastructure solution version. Increment after configuration changes.')
param ghesSolutionTemplateVersionName string = '1.0.0'
@description('Infrastructure template spec published automatically in this resource group.')
param ghesSpecName string = 'ghesspec'
@description('Post-configuration template spec published automatically in this resource group.')
param ghesPostConfigSpecName string = 'ghes-postconfig-spec'
@description('Infrastructure template-spec version to publish.')
param ghesSpecVersion string = '1.0.0'
@description('Custom location override. Blank derives it from clusterName.')
param CustomLocationId string = ''
@description('Name of the GHES gallery image.')
param VmImageName string = 'ghes-image'
@description('Create the gallery image; false references an existing image.')
param CreateImage bool = true
@description('Existing image ID when CreateImage is false. Blank uses VmImageName in this resource group.')
param ExistingImageResourceId string = ''
@description('Logical-network IP allocation method.')
param IpAllocationMethod string = 'Static'
@description('Subnet CIDR override. Required for masks other than /8, /16 or /24.')
param AddressPrefix string = ''
@description('Subnet VLAN ID; zero means untagged.')
@minValue(0)
@maxValue(4094)
param Vlan int = 0
@description('Virtual-switch override. Blank derives it from deployment settings.')
param VmSwitchName string = ''
@description('DNS server override. Empty uses deployment settings.')
param DnsServers array = []
@description('Gateway override. Blank uses deployment settings.')
param DefaultGateway string = ''
@description('Fallback VM-name prefix for the infrastructure template.')
param VmNamePrefix string = 'ghes'
@description('Key Vault secret name for the Management Console password.')
param ManagementConsolePasswordSecretName string = 'ghes-mgmt-console-password'
@description('Key Vault secret name for the VM password.')
param AdminPasswordSecretName string = 'ghes-admin-password'
@description('Full GHES hostname override. Blank combines GithubHostLabel and the cluster domain.')
param GithubHostName string = ''
@description('GHES hostname label prepended to the cluster domain.')
param GithubHostLabel string = 'githubenterpriselocal'
@description('Key Vault secret name for the first half of the base64 license.')
param LicensePart1SecretName string = 'ghl-license-part1'
@description('Key Vault secret name for the second half of the base64 license.')
param LicensePart2SecretName string = 'ghl-license-part2'
@description('Enable GHES subdomain isolation.')
param SubdomainIsolation bool = false
@description('Allow built-in GHES signups.')
param SignupEnabled bool = false
@description('Enable public GitHub Pages.')
param PublicPages bool = false
@description('GHES Manage API port.')
param ManagePort int = 8443
@description('Timeout in minutes for each of the two configuration applies.')
@minValue(10)
@maxValue(1440)
param ApplyTimeoutMinutes int = 180
@description('Timeout in minutes for appliance readiness.')
@minValue(5)
@maxValue(240)
param ReadyTimeoutMinutes int = 30
@allowed([
  false
])
@description('Configuration apply is required; only false is supported.')
param SkipApply bool = false
@description('Run post-configuration health checks.')
param Verify bool = true
@description('Fail post-configuration when health checks fail.')
param VerifyStrict bool = false
@description('Return before Run Command completion instead of waiting.')
param AsyncExecution bool = false
@description('Arc Run Command resource name.')
param RunCommandName string = 'ghes-postconfig'
@description('Create-only post-configuration solution version. Increment after configuration changes.')
param ghesPostConfigSolutionTemplateVersionName string = '1.0.0'

@description('Post-configuration template-spec version to publish.')
param ghesPostConfigSpecVersion string = '1.0.0'

@description('Key Vault secret name for the LDAP bind password.')
param LdapBindPasswordSecretName string = 'ghes-ldap-bind-password'

@description('LDAP username attribute.')
@minLength(1)
@maxLength(64)
param LdapUid string = 'sAMAccountName'

@description('Key Vault secret name for the TLS certificate.')
param TlsCertificateSecretName string = 'ghes-tls-certificate'

@description('Key Vault secret name for the TLS private key.')
param TlsPrivateKeySecretName string = 'ghes-tls-private-key'

@description('Key Vault secret name for the optional TLS CA.')
param TlsCaSecretName string = 'ghes-tls-ca'

var keyVaultSecretsUserRoleDefinitionId = '4633458b-17de-408a-b874-0445c86b69e6'
var keyVaultIdSegments = split(KeyVaultResourceId, '/')
var keyVaultSubscriptionId = keyVaultIdSegments[2]
var keyVaultResourceGroupName = keyVaultIdSegments[4]
var keyVaultName = keyVaultIdSegments[8]
var canonicalKeyVaultResourceId = '/subscriptions/${keyVaultSubscriptionId}/resourceGroups/${keyVaultResourceGroupName}/providers/Microsoft.KeyVault/vaults/${keyVaultName}'
var ghesTemplate = loadJsonContent('./ArmTemplates/ghes-infrastructure.json')
var createContext = empty(existingContextId)
var contextIdParts = split(createContext ? resourceId('Microsoft.Edge/contexts', contextName) : existingContextId, '/')
var existingContextSubscriptionId = contextIdParts[2]
var existingContextResourceGroup = contextIdParts[4]
var existingContextName = contextIdParts[8]
var effectiveContextId = (createContext ? context.id : existingContextId)
var postConfigTemplate = loadJsonContent('./ArmTemplates/ghes-post-config.json')
var LdapPort = LdapMethod == 'SSL' ? '636' : '389'

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  name: keyVaultName
}

resource clusterDeploymentSettings 'Microsoft.AzureStackHCI/clusters/deploymentSettings@2024-04-01' existing = {
  name: '${clusterName}/default'
}

resource existingContext 'Microsoft.Edge/contexts@2026-03-01' existing = if (!createContext) {
  scope: resourceGroup(existingContextSubscriptionId, existingContextResourceGroup)
  name: existingContextName
}

var existingCapabilities = createContext ? [] : existingContext!.properties.capabilities
var existingHierarchies = createContext ? [] : existingContext!.properties.hierarchies
var contextCapabilities = contains(map(existingCapabilities, capability => capability.name), infraCapabilityName)
  ? existingCapabilities
  : concat(existingCapabilities, [
      {
        name: infraCapabilityName
        description: 'Capability used by the GHES deployment.'
        state: 'active'
      }
    ])
var contextHierarchies = empty(existingHierarchies)
  ? [
      {
        name: contextHierarchyName
        description: 'Hierarchy used by the GHES cloud target.'
      }
    ]
  : existingHierarchies

@onlyIfNotExists()
resource ghesSolutionVersion 'Microsoft.Edge/solutionTemplates/versions@2026-05-01-preview' = {
  parent: ghesSolutionTemplate
  name: ghesSolutionTemplateVersionName
  properties: {
    configurations: {
      configs: {
        clusterName: clusterName
        ImageName: VmImageName
        CustomLocationId: CustomLocationId
        LocalSharePath: LocalSharePath
        StoragePathId: StoragePathId
        CreateImage: CreateImage
        ExistingImageResourceId: ExistingImageResourceId
        LogicalNetworkName: LogicalNetworkName
        IpAllocationMethod: IpAllocationMethod
        AddressPrefix: AddressPrefix
        Vlan: Vlan
        Location: Location
        VmSwitchName: VmSwitchName
        StartIp: StartIp
        EndIp: EndIp
        DnsServers: DnsServers
        DefaultGateway: DefaultGateway
        VmName: VmName
        VmNamePrefix: VmNamePrefix
        KeyVaultId: canonicalKeyVaultResourceId
        AdminUsername: AdminUsername
        AdminPasswordKeyName: AdminPasswordSecretName
        CPU: CPU
        Memory: Memory
        DiskSizeGB: DiskSizeGB
      }
    }
    specification: {
      components: [
        {
          name: 'ghesAll'
          type: 'armtemplate'
          properties: {
            template: {
              subscriptionId: subscription().subscriptionId
              resourceGroupName: resourceGroup().name
              name: ghesSpecName
              version: ghesSpecVersion
            }
          }
        }
      ]
    }
  }
  dependsOn: [
    ghesSpec
    ghesSpecVersionResource
  ]
}

@onlyIfNotExists()
resource ghesPostConfigSolutionVersion 'Microsoft.Edge/solutionTemplates/versions@2026-05-01-preview' = {
  parent: ghesPostConfigSolutionTemplate
  name: ghesPostConfigSolutionTemplateVersionName
  properties: {
    configurations: {
      configs: {
        Location: Location
        VmName: VmName
        KeyVaultUri: keyVault.properties.vaultUri
        LicenseBase64Part1KeyName: LicensePart1SecretName
        LicenseBase64Part2KeyName: LicensePart2SecretName
        GithubHostName: ((!empty(GithubHostName))
          ? GithubHostName
          : '${GithubHostLabel}.${clusterDeploymentSettings.properties.deploymentConfiguration.scaleUnits[0].deploymentData.domainFqdn}')
        SubdomainIsolation: SubdomainIsolation
        SignupEnabled: SignupEnabled
        PublicPages: PublicPages
        ManagePort: ManagePort
        ApplyTimeoutMinutes: ApplyTimeoutMinutes
        ReadyTimeoutMinutes: ReadyTimeoutMinutes
        SkipApply: SkipApply
        AsyncExecution: AsyncExecution
        RunCommandName: RunCommandName
        ManagementConsolePasswordSecretName: ManagementConsolePasswordSecretName
        LdapHost: DomainController
        LdapPort: LdapPort
        LdapBaseDn: LdapBaseDomainName
        LdapBindDn: GHESAdminUsername
        LdapBindPasswordSecretName: (empty(GHESAdminPassword) ? '' : LdapBindPasswordSecretName)
        LdapUserGroups: LdapUserGroups
        LdapAdminGroup: LdapAdminGroup
        LdapUid: LdapUid
        LdapMethod: LdapMethod
        TlsCertificateSecretName: (empty(TlsCertificateBase64) ? '' : TlsCertificateSecretName)
        TlsPrivateKeySecretName: (empty(TlsPrivateKeyBase64) ? '' : TlsPrivateKeySecretName)
        TlsCaSecretName: (empty(TlsCaBase64) ? '' : TlsCaSecretName)
        InstallTlsCa: (((!empty(TlsCertificateBase64)) || (!empty(TlsPrivateKeyBase64))) && (!empty(TlsCaBase64)))
        Verify: Verify
        VerifyStrict: VerifyStrict
        SshPublicKey: SshPublicKey
        ConfigureLdap: ((!empty(DomainController)) || (!empty(LdapBaseDomainName)) || (!empty(GHESAdminUsername)) || (!empty(GHESAdminPassword)) || (!empty(LdapUserGroups)))
        ConfigureTls: ((!empty(TlsCertificateBase64)) || (!empty(TlsPrivateKeyBase64)))
      }
    }
    specification: {
      components: [
        {
          name: 'ghesPostConfig'
          type: 'armtemplate'
          properties: {
            template: {
              subscriptionId: subscription().subscriptionId
              resourceGroupName: resourceGroup().name
              name: ghesPostConfigSpecName
              version: ghesPostConfigSpecVersion
            }
          }
        }
      ]
    }
  }
  dependsOn: [
    ghesPostConfigSpec
    ghesPostConfigSpecVersionResource
  ]
}

resource ghesSpec 'Microsoft.Resources/templateSpecs@2022-02-01' = {
  name: ghesSpecName
  location: Location
  properties: {
    displayName: 'GitHub Enterprise Server infrastructure on Azure Local'
    description: 'Stage 1 GHES infrastructure through Arc machine and VM instance creation.'
  }
}

resource ghesSpecVersionResource 'Microsoft.Resources/templateSpecs/versions@2022-02-01' = {
  parent: ghesSpec
  name: ghesSpecVersion
  location: Location
  properties: {
    description: 'Stage 1 GHES infrastructure through Arc machine and VM instance creation.'
    mainTemplate: ghesTemplate
  }
}

resource ghesPostConfigSpec 'Microsoft.Resources/templateSpecs@2022-02-01' = {
  name: ghesPostConfigSpecName
  location: Location
  properties: {
    displayName: 'GitHub Enterprise Server post-configuration on Azure Local'
    description: 'Stage 2 private script delivery and Arc Run Command template.'
  }
}

resource ghesPostConfigSpecVersionResource 'Microsoft.Resources/templateSpecs/versions@2022-02-01' = {
  parent: ghesPostConfigSpec
  name: ghesPostConfigSpecVersion
  location: Location
  properties: {
    description: 'Stage 2 private script storage, upload, SAS, and Arc Run Command resources.'
    mainTemplate: postConfigTemplate
  }
}

resource context 'Microsoft.Edge/contexts@2026-03-01' = if (createContext) {
  name: contextName
  location: Location
  properties: {
    capabilities: [
      {
        name: infraCapabilityName
        description: 'Capability used by the GHES deployment.'
        state: 'active'
      }
    ]
    hierarchies: [
      {
        name: contextHierarchyName
        description: 'Hierarchy used by the GHES cloud target.'
      }
    ]
  }
}

resource cloudTarget 'Microsoft.Edge/targets@2026-05-01-preview' = {
  name: cloudTargetName
  location: Location
  properties: {
    capabilities: [
      infraCapabilityName
    ]
    contextId: effectiveContextId
    description: 'Cloud target for ARM template infrastructure deployment'
    displayName: 'Cloud Infrastructure Target'
    hierarchyLevel: last(contextHierarchies).name
  }
  dependsOn: [
    updateExistingContext
  ]
}

resource capabilityPropagationDelay 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'ghes-capability-delay'
  location: Location
  kind: 'AzureCLI'
  properties: {
    azCliVersion: '2.89.1'
    scriptContent: 'sleep 5'
    timeout: 'PT5M'
    cleanupPreference: 'Always'
    retentionInterval: 'P1D'
    forceUpdateTag: deployment().name
  }
  dependsOn: [
    cloudTarget
  ]
}

resource ghesSolutionTemplate 'Microsoft.Edge/solutionTemplates@2026-03-01' = {
  name: ghesSolutionTemplateName
  location: Location
  properties: {
    description: 'Stage 1 GHES infrastructure solution template.'
    capabilities: [
      infraCapabilityName
    ]
  }
  dependsOn: [
    capabilityPropagationDelay
  ]
}

resource ghesDeployment 'Microsoft.Edge/solutionDeployments@2026-05-01-preview' = {
  name: 'ghesDeployment'
  location: Location
  properties: {
    solutionTemplateProperties: {
      name: ghesSolutionTemplateName
      version: ghesSolutionTemplateVersionName
    }
    targetProperties: {
      targetIds: [
        cloudTarget.id
      ]
    }
  }
  dependsOn: [
    ghesSolutionVersion
    keyVaultSecrets
  ]
}

resource ghesPostConfigSolutionTemplate 'Microsoft.Edge/solutionTemplates@2026-03-01' = {
  name: ghesPostConfigSolutionTemplateName
  location: Location
  properties: {
    description: 'Stage 2 GHES private script delivery and post-configuration solution template.'
    capabilities: [
      infraCapabilityName
    ]
  }
  dependsOn: [
    capabilityPropagationDelay
  ]
}

resource ghesPostConfigDeployment 'Microsoft.Edge/solutionDeployments@2026-05-01-preview' = {
  name: 'ghes-postconfig-deploy'
  location: Location
  properties: {
    solutionTemplateProperties: {
      name: ghesPostConfigSolutionTemplateName
      version: ghesPostConfigSolutionTemplateVersionName
    }
    targetProperties: {
      targetIds: [
        cloudTarget.id
      ]
    }
  }
  dependsOn: [
    deferredKeyVaultRbac
    ghesPostConfigSolutionVersion
  ]
}

module keyVaultSecrets './BicepTemplates/modules/key-vault-secrets.bicep' = {
  name: 'ghes-secrets'
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  params: {
    adminPassword: AdminPassword
    managementConsolePassword: GithubManagementConsolePassword
    licenseBase64: LicenseBase64
    adminPasswordSecretName: AdminPasswordSecretName
    managementConsolePasswordSecretName: ManagementConsolePasswordSecretName
    licensePart1SecretName: LicensePart1SecretName
    licensePart2SecretName: LicensePart2SecretName
    keyVaultName: keyVaultName
    ldapBindPassword: GHESAdminPassword
    tlsCertificateBase64: TlsCertificateBase64
    tlsPrivateKeyBase64: TlsPrivateKeyBase64
    tlsCaBase64: TlsCaBase64
    ldapBindPasswordSecretName: LdapBindPasswordSecretName
    tlsCertificateSecretName: TlsCertificateSecretName
    tlsPrivateKeySecretName: TlsPrivateKeySecretName
    tlsCaSecretName: TlsCaSecretName
  }
}

module updateExistingContext './BicepTemplates/modules/update-context.bicep' = if (!createContext) {
  name: 'updateExistingContext-${uniqueString('updateExistingContext',deployment().name)}'
  scope: resourceGroup(existingContextSubscriptionId, existingContextResourceGroup)
  params: {
    contextName: existingContextName
    location: createContext ? Location : existingContext!.location
    tags: createContext ? {} : (existingContext!.tags ?? {})
    capabilities: contextCapabilities
    hierarchies: contextHierarchies
  }
}

module deferredKeyVaultRbac './BicepTemplates/modules/key-vault-rbac.bicep' = {
  name: 'ghes-deferred-key-vault-rbac'
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  params: {
    keyVaultName: keyVaultName
    machineName: VmName
    machineSubscriptionId: subscription().subscriptionId
    machineResourceGroupName: resourceGroup().name
    roleDefinitionId: keyVaultSecretsUserRoleDefinitionId
  }
  dependsOn: [
    ghesDeployment
  ]
}

@description('Resource ID of the Key Vault containing the GHES passwords.')
output keyVaultResourceId string = canonicalKeyVaultResourceId
@description('URI of the Key Vault containing the GHES passwords.')
output keyVaultUri string = keyVault.properties.vaultUri
@description('Resource ID of the stage 1 infrastructure Template Spec version.')
output infrastructureTemplateSpecVersionId string = ghesSpecVersionResource.id
@description('Resource ID of the stage 2 post-configuration Template Spec version.')
output postConfigTemplateSpecVersionId string = ghesPostConfigSpecVersionResource.id
@description('Resource ID of the stage 1 infrastructure Solution Deployment.')
output infrastructureSolutionDeploymentId string = ghesDeployment.id
@description('Resource ID of the stage 2 post-configuration Solution Deployment.')
output postConfigSolutionDeploymentId string = ghesPostConfigDeployment.id
@description('Resource ID of the embedded-template post-configuration Run Command.')
output runCommandResourceId string = resourceId('Microsoft.HybridCompute/machines/runCommands', VmName, RunCommandName)
@description('Resource ID of the Microsoft.Edge context used by the cloud target.')
output contextResourceId string = effectiveContextId
