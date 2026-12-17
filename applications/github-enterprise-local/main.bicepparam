using './main.bicep'

// ----- Edge / Workload Orchestration -----
// Leave blank to create the default context, or provide an existing Microsoft.Edge context resource ID.
param existingContextId = ''

// ----- Cluster -----
param clusterName = '<cluster-name>'

// ----- Image -----
// Cluster-local path to the source GHES VHDX.
param LocalSharePath = '<cluster-local-vhdx-path>'

// Resource ID of the Azure Local storage container used by the image and VM configuration.
param StoragePathId = '<storage-container-resource-id>'

// ----- Logical network -----
// The template derives address prefix, DNS, gateway, and virtual switch from cluster deployment settings.
param LogicalNetworkName = '<logical-network-name>'
param StartIp = '<start-ip-address>'
param EndIp = '<end-ip-address>'

// ----- VM -----
param VmName = '<vm-name>'
param AdminUsername = '<admin-username>'
param AdminPassword = readEnvironmentVariable('GHES_ADMIN_PASSWORD', '')

// Supported CPU values: 4, 8, 16, or 32. Memory is specified in MB.
param CPU = 16
param Memory = 32768
param DiskSizeGB = 500

// ----- Key Vault and post-configuration -----
// Existing RBAC-enabled Key Vault in the same Entra tenant; may be in another subscription.
param KeyVaultResourceId = '/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.KeyVault/vaults/<key-vault-name>'
param GithubManagementConsolePassword = readEnvironmentVariable('GHES_MGMT_CONSOLE_PASSWORD', '')

// Base64-encode the original .ghl license file without modifying its contents.
param LicenseBase64 = readEnvironmentVariable('GHES_LICENSE_B64', '')

// ----- Optional LDAP -----
// Supply the complete LDAP connection settings to configure directory authentication.
param DomainController = ''
param LdapBaseDomainName = ''
param GHESAdminUsername = ''
param GHESAdminPassword = readEnvironmentVariable('GHES_LDAP_BIND_PASSWORD', '')
param LdapUserGroups = ''
param LdapAdminGroup = ''
param LdapMethod = 'SSL'

// ----- Optional TLS and SSH -----
// TLS requires both the base64 PEM certificate/chain and unencrypted RSA private key.
param TlsCertificateBase64 = readEnvironmentVariable('GHES_TLS_CERTIFICATE_B64', '')
param TlsPrivateKeyBase64 = readEnvironmentVariable('GHES_TLS_PRIVATE_KEY_B64', '')
param TlsCaBase64 = readEnvironmentVariable('GHES_TLS_CA_B64', '')
param SshPublicKey = ''
