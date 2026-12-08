param keyVaultName string
param machineName string
param machineSubscriptionId string
param machineResourceGroupName string
param roleDefinitionId string

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}

resource machine 'Microsoft.HybridCompute/machines@2023-06-20-preview' existing = {
  scope: resourceGroup(machineSubscriptionId, machineResourceGroupName)
  name: machineName
}

// This module runs after WO has created the VM and its system-assigned identity.
resource secretsUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: keyVault
  name: guid(keyVault.id, machine.id, roleDefinitionId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
    principalId: machine.identity.principalId
    principalType: 'ServicePrincipal'
  }
}
