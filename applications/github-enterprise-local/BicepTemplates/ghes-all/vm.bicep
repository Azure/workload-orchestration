param VmName string
param CustomLocationId string
param ImageId string
param StoragePathId string
param AdminUsername string

@secure()
param AdminPassword string
param CPU int
param Memory int

resource machine 'Microsoft.HybridCompute/machines@2023-06-20-preview' existing = {
  name: VmName
}

resource virtualMachineInstance 'Microsoft.AzureStackHCI/virtualMachineInstances@2025-04-01-preview' = {
  scope: machine
  name: 'default'
  extendedLocation: {
    type: 'CustomLocation'
    name: CustomLocationId
  }
  properties: {
    osProfile: {
      adminUsername: AdminUsername
      adminPassword: AdminPassword
      computerName: VmName
      linuxConfiguration: {
        provisionVMAgent: true
        provisionVMConfigAgent: true
      }
    }
    hardwareProfile: {
      vmSize: 'Default'
      processors: CPU
      memoryMB: Memory
    }
    securityProfile: {
      uefiSettings: {
        secureBootEnabled: false
      }
    }
    storageProfile: {
      dataDisks: [
        for j in range(0, 1): {
          id: resourceId('Microsoft.AzureStackHCI/virtualHardDisks', '${VmName}-datadisk${j}')
        }
      ]
      imageReference: {
        id: ImageId
      }
      vmConfigStoragePathId: StoragePathId
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: resourceId('Microsoft.AzureStackHCI/networkInterfaces', VmName)
        }
      ]
    }
    httpProxyConfig: {}
  }
}
