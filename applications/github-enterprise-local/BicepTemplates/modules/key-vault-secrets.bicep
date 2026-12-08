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

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}

var licenseHalf = length(licenseBase64) / 2

resource adminSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: adminPasswordSecretName
  properties: {
    value: adminPassword
    contentType: 'GHES VM administrator password'
  }
}

resource managementSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: managementConsolePasswordSecretName
  properties: {
    value: managementConsolePassword
    contentType: 'GHES management-console password'
  }
}

resource licensePart1 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: licensePart1SecretName
  properties: {
    value: substring(licenseBase64, 0, licenseHalf)
    contentType: 'GHES license base64 (part 1 of 2)'
  }
}

resource licensePart2 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: licensePart2SecretName
  properties: {
    value: substring(licenseBase64, licenseHalf, length(licenseBase64) - licenseHalf)
    contentType: 'GHES license base64 (part 2 of 2)'
  }
}

resource ldapSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(ldapBindPassword)) {
  parent: keyVault
  name: ldapBindPasswordSecretName
  properties: {
    value: ldapBindPassword
    contentType: 'GHES LDAP bind password'
  }
}

resource tlsCertificate 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsCertificateBase64)) {
  parent: keyVault
  name: tlsCertificateSecretName
  properties: {
    value: tlsCertificateBase64
    contentType: 'GHES TLS certificate base64'
  }
}

resource tlsPrivateKey 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsPrivateKeyBase64)) {
  parent: keyVault
  name: tlsPrivateKeySecretName
  properties: {
    value: tlsPrivateKeyBase64
    contentType: 'GHES TLS private key base64'
  }
}

resource tlsCa 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (!empty(tlsCaBase64)) {
  parent: keyVault
  name: tlsCaSecretName
  properties: {
    value: tlsCaBase64
    contentType: 'GHES TLS CA certificate base64'
  }
}
