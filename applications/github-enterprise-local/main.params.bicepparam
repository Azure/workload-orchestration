using './main.bicep'

// Deploy into the resource group containing the Azure Local cluster and custom location.
param Location = 'eastus'
param clusterName = '<azure-local-cluster-name>'

// Blank creates defaultContext. Supply a full context resource ID to reuse a tenant context.
param existingContextId = ''

param LocalSharePath = 'C:\\ClusterStorage\\<share>\\<github-enterprise-image>.vhdx'
param StoragePathId = '/subscriptions/<subscription-id>/resourceGroups/<cluster-registration-rg>/providers/Microsoft.AzureStackHCI/storageContainers/<storage-container-name>'
param LogicalNetworkName = 'ghes-lnet'
param StartIp = '10.0.0.52'
param EndIp = '10.0.0.60'
param VmName = 'ghes-1'
param AdminUsername = 'ghesadmin'
param CPU = 16
param Memory = 32768
param DiskSizeGB = 500

// Existing RBAC-enabled vault in the same Entra tenant; it is not created by this deployment.
param KeyVaultResourceId = '/subscriptions/<vault-subscription-id>/resourceGroups/<vault-resource-group>/providers/Microsoft.KeyVault/vaults/<vault-name>'
param AdminPassword = readEnvironmentVariable('GHES_ADMIN_PASSWORD')
param GithubManagementConsolePassword = readEnvironmentVariable('GHES_MGMT_CONSOLE_PASSWORD')
param LicenseBase64 = readEnvironmentVariable('GHES_LICENSE_B64')

// Optional LDAP: supply the complete set to enable it. Accounts/groups must already exist.
param DomainController = ''
param LdapBaseDomainName = ''
param GHESAdminUsername = ''
param GHESAdminPassword = readEnvironmentVariable('GHES_LDAP_BIND_PASSWORD', '')
param LdapUserGroups = ''
param LdapAdminGroup = ''
param LdapMethod = 'SSL'

// Optional TLS: certificate/full chain and unencrypted RSA private key must be supplied together.
param TlsCertificateBase64 = readEnvironmentVariable('GHES_TLS_CERTIFICATE_B64', '')
param TlsPrivateKeyBase64 = readEnvironmentVariable('GHES_TLS_PRIVATE_KEY_B64', '')
param TlsCaBase64 = readEnvironmentVariable('GHES_TLS_CA_B64', '')
param SshPublicKey = ''

// Both template specs are published automatically in the deployment resource group.
// For configuration changes on a redeploy, increment both solution-template versions.
param ghesSpecVersion = '1.0.0'
param ghesPostConfigSpecVersion = '1.0.0'
param ghesSolutionTemplateVersionName = '1.0.0'
param ghesPostConfigSolutionTemplateVersionName = '1.0.0'

// Networking/custom location/hostname default to values derived from deploymentSettings.
// Set CreateImage=false on redeploys to reference the existing VmImageName.
param CreateImage = true
param SubdomainIsolation = false
param ApplyTimeoutMinutes = 180
param ReadyTimeoutMinutes = 30
param AsyncExecution = false
