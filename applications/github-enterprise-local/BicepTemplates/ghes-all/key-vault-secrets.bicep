targetScope = 'resourceGroup'

@secure()
param adminPassword string

@secure()
param managementConsolePassword string

@secure()
param licenseBase64 string

param adminPasswordSecretName string
param managementConsolePasswordSecretName string
param licensePart1SecretName string
param licensePart2SecretName string
param keyVaultName string

@secure()
@maxLength(4096)
param ldapBindPassword string = ''

@secure()
@maxLength(24000)
param tlsCertificateBase64 string = ''

@secure()
@maxLength(24000)
param tlsPrivateKeyBase64 string = ''

@secure()
@maxLength(24000)
param tlsCaBase64 string = ''

param ldapBindPasswordSecretName string
param tlsCertificateSecretName string
param tlsPrivateKeySecretName string
param tlsCaSecretName string

var licenseLength = length(licenseBase64)
var licenseHalf = licenseLength / 2

resource adminPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  name: '${keyVaultName}/${adminPasswordSecretName}'
  properties: {
    value: adminPassword
    contentType: 'GHES VM administrator password'
  }
}

resource managementConsolePasswordSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  name: '${keyVaultName}/${managementConsolePasswordSecretName}'
  properties: {
    value: managementConsolePassword
    contentType: 'GHES management-console password'
  }
}

resource licensePart1Secret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  name: '${keyVaultName}/${licensePart1SecretName}'
  properties: {
    value: substring(licenseBase64, 0, licenseHalf)
    contentType: 'GHES license base64 (part 1 of 2)'
  }
}

resource licensePart2Secret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  name: '${keyVaultName}/${licensePart2SecretName}'
  properties: {
    value: substring(licenseBase64, licenseHalf, licenseLength - licenseHalf)
    contentType: 'GHES license base64 (part 2 of 2)'
  }
}

resource ldapBindPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(ldapBindPassword)) {
  name: '${keyVaultName}/${ldapBindPasswordSecretName}'
  properties: {
    value: ldapBindPassword
    contentType: 'GHES LDAP bind password'
  }
}

resource tlsCertificateSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsCertificateBase64)) {
  name: '${keyVaultName}/${tlsCertificateSecretName}'
  properties: {
    value: tlsCertificateBase64
    contentType: 'GHES TLS certificate base64'
  }
}

resource tlsPrivateKeySecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsPrivateKeyBase64)) {
  name: '${keyVaultName}/${tlsPrivateKeySecretName}'
  properties: {
    value: tlsPrivateKeyBase64
    contentType: 'GHES TLS private key base64'
  }
}

resource tlsCaSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsCaBase64)) {
  name: '${keyVaultName}/${tlsCaSecretName}'
  properties: {
    value: tlsCaBase64
    contentType: 'GHES TLS CA certificate base64'
  }
}
