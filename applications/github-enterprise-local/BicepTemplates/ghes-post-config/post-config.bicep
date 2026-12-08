param Location string
param VmName string
param KeyVaultUri string
param LicenseBase64Part1KeyName string
param LicenseBase64Part2KeyName string
param GithubHostName string
param SubdomainIsolation bool = false
param SignupEnabled bool = false
param PublicPages bool = false
param ManagePort int = 8443
param ApplyTimeoutMinutes int = 180
param ReadyTimeoutMinutes int = 30

@allowed([
  false
])
param SkipApply bool = false
param AsyncExecution bool = false
param RunCommandName string = 'ghes-postconfig'
param internalBaseTimestamp string = utcNow()
param ManagementConsolePasswordSecretName string
param LdapHost string = ''
param LdapPort string = ''
param LdapBaseDn string = ''
param LdapBindDn string = ''
param LdapBindPasswordSecretName string = ''
param LdapUserGroups string = ''
param LdapAdminGroup string = ''

@minLength(1)
@maxLength(64)
param LdapUid string = 'sAMAccountName'

@allowed([
  'Plain'
  'SSL'
])
param LdapMethod string = 'SSL'
param TlsCertificateSecretName string = ''
param TlsPrivateKeySecretName string = ''
param TlsCaSecretName string = ''
param InstallTlsCa bool = false
param Verify bool = true
param VerifyStrict bool = false
param ConfigureLdap bool = false
param ConfigureTls bool = false
param SshPublicKey string = ''

var postConfigScript = loadTextContent('../ghes-all/post-config.sh')
var uploadScript = loadTextContent('./upload-script.sh')
var scriptStorageAccountName = toLower('ghes${take(uniqueString(subscription().id,resourceGroup().id,VmName),20)}')
var scriptContainerName = 'scripts'
var scriptBlobName = 'post-config.sh'
var scriptSasRequest = {
  canonicalizedResource: '/blob/${scriptStorageAccountName}/${scriptContainerName}/${scriptBlobName}'
  signedResource: 'b'
  signedPermission: 'r'
  signedProtocol: 'https'
  signedStart: dateTimeAdd(internalBaseTimestamp, '-PT5M')
  signedExpiry: dateTimeAdd(internalBaseTimestamp, 'P1DT15M')
}

resource scriptStorageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: scriptStorageAccountName
  location: Location
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    allowBlobPublicAccess: false
    allowSharedKeyAccess: true
    minimumTlsVersion: 'TLS1_2'
    publicNetworkAccess: 'Enabled'
    supportsHttpsTrafficOnly: true
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: scriptStorageAccount
  name: 'default'
}

resource scriptContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: scriptContainerName
  properties: {
    publicAccess: 'None'
  }
}

resource uploadPostConfig 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'upload-ghes-post-config'
  location: Location
  kind: 'AzureCLI'
  properties: {
    azCliVersion: '2.89.1'
    environmentVariables: [
      {
        name: 'AZURE_STORAGE_KEY'
        secureValue: scriptStorageAccount.listKeys().keys[0].value
      }
      {
        name: 'STORAGE_ACCOUNT_NAME'
        value: scriptStorageAccountName
      }
      {
        name: 'ASSET_CONTAINER_NAME'
        value: scriptContainerName
      }
      {
        name: 'SCRIPT_BLOB_NAME'
        value: scriptBlobName
      }
      {
        name: 'POST_CONFIG_SCRIPT'
        value: postConfigScript
      }
    ]
    scriptContent: uploadScript
    timeout: 'PT15M'
    cleanupPreference: 'Always'
    retentionInterval: 'P1D'
    forceUpdateTag: internalBaseTimestamp
  }
  dependsOn: [
    scriptContainer
  ]
}

resource postConfig 'Microsoft.HybridCompute/machines/runCommands@2024-07-10' = {
  name: '${VmName}/${RunCommandName}'
  location: Location
  properties: {
    asyncExecution: AsyncExecution
    timeoutInSeconds: (((ReadyTimeoutMinutes + (ApplyTimeoutMinutes * 2)) + 50) * 60)
    source: {
      scriptUri: '${scriptStorageAccount.properties.primaryEndpoints.blob}${scriptContainerName}/${scriptBlobName}?${scriptStorageAccount.listServiceSas('2023-05-01', scriptSasRequest).serviceSasToken}'
    }
    parameters: [
      {
        name: 'GHES_HOSTNAME'
        value: GithubHostName
      }
      {
        name: 'GHES_SUBDOMAIN_ISOLATION'
        value: string(SubdomainIsolation)
      }
      {
        name: 'GHES_SIGNUP_ENABLED'
        value: string(SignupEnabled)
      }
      {
        name: 'GHES_PUBLIC_PAGES'
        value: string(PublicPages)
      }
      {
        name: 'GHES_MANAGE_PORT'
        value: string(ManagePort)
      }
      {
        name: 'GHES_APPLY_TIMEOUT_MIN'
        value: string(ApplyTimeoutMinutes)
      }
      {
        name: 'GHES_READY_TIMEOUT_MIN'
        value: string(ReadyTimeoutMinutes)
      }
      {
        name: 'GHES_SKIP_APPLY'
        value: string(SkipApply)
      }
      {
        name: 'GHES_VERIFY'
        value: string(Verify)
      }
      {
        name: 'GHES_VERIFY_STRICT'
        value: string(VerifyStrict)
      }
      {
        name: 'GHES_KEYVAULT_URI'
        value: KeyVaultUri
      }
      {
        name: 'GHES_LICENSE_PART1_SECRET_NAME'
        value: LicenseBase64Part1KeyName
      }
      {
        name: 'GHES_LICENSE_PART2_SECRET_NAME'
        value: LicenseBase64Part2KeyName
      }
      {
        name: 'GHES_MGMT_PASSWORD_SECRET_NAME'
        value: ManagementConsolePasswordSecretName
      }
      {
        name: 'GHES_LDAP_HOST'
        value: LdapHost
      }
      {
        name: 'GHES_LDAP_PORT'
        value: string(LdapPort)
      }
      {
        name: 'GHES_LDAP_BASE'
        value: LdapBaseDn
      }
      {
        name: 'GHES_LDAP_BIND_DN'
        value: LdapBindDn
      }
      {
        name: 'GHES_LDAP_BIND_PASSWORD_SECRET_NAME'
        value: LdapBindPasswordSecretName
      }
      {
        name: 'GHES_LDAP_USER_GROUPS'
        value: LdapUserGroups
      }
      {
        name: 'GHES_LDAP_ADMIN_GROUP'
        value: LdapAdminGroup
      }
      {
        name: 'GHES_LDAP_UID'
        value: LdapUid
      }
      {
        name: 'GHES_LDAP_METHOD'
        value: LdapMethod
      }
      {
        name: 'GHES_TLS_CERT_SECRET_NAME'
        value: TlsCertificateSecretName
      }
      {
        name: 'GHES_TLS_KEY_SECRET_NAME'
        value: TlsPrivateKeySecretName
      }
      {
        name: 'GHES_TLS_CA_SECRET_NAME'
        value: TlsCaSecretName
      }
      {
        name: 'GHES_INSTALL_TLS_CA'
        value: string(InstallTlsCa)
      }
      {
        name: 'GHES_CONFIGURE_LDAP'
        value: string(ConfigureLdap)
      }
      {
        name: 'GHES_CONFIGURE_TLS'
        value: string(ConfigureTls)
      }
      {
        name: 'GHES_SSH_PUBLIC_KEY'
        value: SshPublicKey
      }
      {
        name: 'GHES_APPLY_POLL_SEC'
        value: '15'
      }
      {
        name: 'GHES_APPLY_IDLE_TIMEOUT_SEC'
        value: '600'
      }
    ]
  }
  dependsOn: [
    scriptContainer

    uploadPostConfig
  ]
}
