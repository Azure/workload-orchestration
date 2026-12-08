// Stage 1 template spec: gallery image, logical network, disks, Arc identity and VM.

// ===================== Cluster / auto-resolution =====================
// The single value that unlocks agentless auto-resolution of networking/infra from the
// cluster's Microsoft.AzureStackHCI/clusters/<cluster>/deploymentSettings/default resource.
@description('Azure Local cluster name; its deploymentSettings/default supplies domain/gateway/DNS/subnet/switch, and its custom location is derived by convention.')
param clusterName string

// ===================== Image (create-image) =====================
@description('Name for the VM image.')
param ImageName string = 'ghes-image'

@description('OVERRIDE: Resource ID of the custom location for Azure Local. Blank => derived by convention <clusterName>-customlocation.')
param CustomLocationId string = ''

@description('Local file share path for the source image (VHDX). Required only when CreateImage=true.')
param LocalSharePath string = ''

@description('Resource ID of the storage path (container) where the image is stored.')
param StoragePathId string

@description('Create the gallery image (true) or reference an existing one (false). Set false on redeploys against an existing image.')
param CreateImage bool = true

@description('When CreateImage=false: Resource ID of an existing gallery image. Blank => the image named <ImageName> in this resource group.')
param ExistingImageResourceId string = ''

// ===================== Logical network (create-lnet) =====================
@description('Name of the logical network resource.')
param LogicalNetworkName string = 'ghes-lnet'

@description('IP allocation method for the subnet (e.g. Static).')
param IpAllocationMethod string = 'Static'

@description('OVERRIDE: CIDR address prefix for the subnet (e.g. 10.0.0.0/24). Blank => derived from deploymentSettings subnetMask + gateway (octet-aligned masks /8,/16,/24). REQUIRED for non-octet-aligned masks.')
param AddressPrefix string = ''

@description('VLAN ID for the subnet (0-4094). Use 0 for untagged.')
@minValue(0)
@maxValue(4094)
param Vlan int = 0

@description('Azure region/location for the deployment metadata.')
param Location string = resourceGroup().location

@description('OVERRIDE: Name of the Hyper-V virtual switch. Blank => derived from deploymentSettings host-network intent (ConvergedSwitch(<intent>)).')
param VmSwitchName string = ''

@description('Static IP for the GHES VM; also the start of the workload IP pool (NOT in deploymentSettings).')
param StartIp string

@description('End of the workload IP pool (NOT in deploymentSettings).')
param EndIp string

@description('OVERRIDE: One or more DNS server IP addresses. Empty array => from deploymentSettings.')
param DnsServers array = []

@description('OVERRIDE: Default gateway IP address for the subnet. Blank => from deploymentSettings.')
param DefaultGateway string = ''

// ===================== VM (create-vm) =====================
@description('OVERRIDE: Name of the virtual machine / Arc machine to create. Blank => <VmNamePrefix>-1.')
param VmName string = ''

@description('Hostname prefix used when VmName is blank.')
param VmNamePrefix string = 'ghes'

@description('Administrator username for the VM.')
param AdminUsername string

@description('Resource ID of the existing Key Vault containing the VM administrator password.')
param KeyVaultId string

@description('Name of the VM administrator password secret, not the password value.')
#disable-next-line secure-secrets-in-params
param AdminPasswordKeyName string

@description('Number of virtual processors to assign to the VM.')
@allowed([
  4
  8
  16
  32
])
param CPU int = 16

@description('Memory to assign to the VM, in MB.')
@minValue(32768)
@maxValue(131072)
param Memory int = 32768

var NumberDataDisks = 1

@description('Size of each data disk in GB.')
@minValue(500)
param DiskSizeGB int = 500

// ============================================================
// Agentless auto-resolution from the cluster deploymentSettings
// (no node Invoke-Command / blueprint file). Any explicit param wins.
// ============================================================
resource ds 'Microsoft.AzureStackHCI/clusters/deploymentSettings@2024-04-01' existing = {
  name: '${clusterName}/default'
}

var dd = ds.properties.deploymentConfiguration.scaleUnits[0].deploymentData
var infra = dd.infrastructureNetwork[0]

// Custom location: derived by the standard Azure Local convention (<clusterName>-customlocation).
// .id only builds the resource-id string (no runtime GET), so this is safe even when overridden.
resource customLocation 'Microsoft.ExtendedLocation/customLocations@2021-08-31-preview' existing = {
  name: '${clusterName}-customlocation'
}
var effectiveCustomLocationId = empty(CustomLocationId) ? customLocation.id : CustomLocationId

// subnet mask -> prefix length (octet-aligned only; other masks require AddressPrefix override).
var maskToPrefix = {
  '255.0.0.0': 8
  '255.255.0.0': 16
  '255.255.255.0': 24
}

var effectiveGateway = empty(DefaultGateway) ? infra.gateway : DefaultGateway
var gwOctets = split(effectiveGateway, '.')
var prefixLen = int(maskToPrefix[?infra.subnetMask] ?? 0)
var derivedNetwork = prefixLen == 24
  ? '${gwOctets[0]}.${gwOctets[1]}.${gwOctets[2]}.0'
  : (prefixLen == 16 ? '${gwOctets[0]}.${gwOctets[1]}.0.0' : (prefixLen == 8 ? '${gwOctets[0]}.0.0.0' : ''))
var derivedCidr = empty(derivedNetwork) ? '' : '${derivedNetwork}/${prefixLen}'

var effectiveAddressPrefix = !empty(AddressPrefix) ? AddressPrefix : derivedCidr
var effectiveDnsServers = empty(DnsServers) ? infra.dnsServers : DnsServers
var effectiveVmSwitchName = !empty(VmSwitchName)
  ? VmSwitchName
  : 'ConvergedSwitch(${toLower(dd.hostNetwork.intents[0].name)})'
var effectiveDomainFqdn = dd.domainFqdn
var effectiveVmName = empty(VmName) ? '${VmNamePrefix}-1' : VmName
var effectiveImageId = CreateImage
  ? galleryImage.id
  : (empty(ExistingImageResourceId)
      ? resourceId('Microsoft.AzureStackHCI/galleryImages', ImageName)
      : ExistingImageResourceId)

// ============================================================
// 1) Gallery image
// ============================================================
resource galleryImage 'Microsoft.AzureStackHCI/galleryImages@2025-04-01-preview' = if (CreateImage) {
  name: ImageName
  location: Location
  extendedLocation: {
    name: effectiveCustomLocationId
    type: 'CustomLocation'
  }
  tags: {}
  properties: {
    osType: 'Linux'
    hyperVGeneration: 'V2'
    containerId: StoragePathId
    imagePath: LocalSharePath
  }
}

// ============================================================
// 2) Logical network
// ============================================================
resource logicalNetwork 'Microsoft.AzureStackHCI/logicalNetworks@2025-04-01-preview' = {
  name: LogicalNetworkName
  location: Location
  extendedLocation: {
    type: 'CustomLocation'
    name: effectiveCustomLocationId
  }
  tags: {}
  properties: {
    subnets: [
      {
        name: LogicalNetworkName
        properties: {
          ipAllocationMethod: IpAllocationMethod
          addressPrefix: effectiveAddressPrefix
          vlan: Vlan
          ipPools: [
            {
              name: '${LogicalNetworkName}_ippool'
              start: StartIp
              end: EndIp
            }
          ]
          routeTable: {
            properties: {
              routes: [
                {
                  name: LogicalNetworkName
                  properties: {
                    addressPrefix: '0.0.0.0/0'
                    nextHopIpAddress: effectiveGateway
                  }
                }
              ]
            }
          }
        }
      }
    ]
    vmSwitchName: effectiveVmSwitchName
    dhcpOptions: {
      dnsServers: effectiveDnsServers
    }
  }
}

// ============================================================
// 3) VM (data disks + Arc machine + NIC + VM instance)
// ============================================================
resource dataDisks 'Microsoft.AzureStackHCI/virtualHardDisks@2025-04-01-preview' = [
  for i in range(0, NumberDataDisks): {
    name: '${effectiveVmName}-datadisk${i}'
    location: Location
    extendedLocation: {
      type: 'CustomLocation'
      name: effectiveCustomLocationId
    }
    properties: {
      diskSizeGB: DiskSizeGB
      dynamic: true
    }
  }
]

resource arcMachine 'Microsoft.HybridCompute/machines@2023-06-20-preview' = {
  name: effectiveVmName
  location: Location
  kind: 'HCI'
  identity: {
    type: 'SystemAssigned'
  }
}

resource networkInterface 'Microsoft.AzureStackHCI/networkInterfaces@2025-04-01-preview' = {
  name: effectiveVmName
  location: Location
  extendedLocation: {
    type: 'CustomLocation'
    name: effectiveCustomLocationId
  }
  properties: {
    ipConfigurations: [
      {
        name: effectiveVmName
        properties: {
          gateway: effectiveGateway
          privateIPAddress: StartIp
          subnet: {
            id: logicalNetwork.id
          }
        }
      }
    ]
  }
}

var keyVaultIdSegments = split(KeyVaultId, '/')
resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  scope: resourceGroup(keyVaultIdSegments[2], keyVaultIdSegments[4])
  name: keyVaultIdSegments[8]
}

module virtualMachineInstance './vm.bicep' = {
  name: 'ghes-vm'
  params: {
    VmName: effectiveVmName
    CustomLocationId: effectiveCustomLocationId
    ImageId: effectiveImageId
    StoragePathId: StoragePathId
    AdminUsername: AdminUsername
    AdminPassword: keyVault.getSecret(AdminPasswordKeyName)
    CPU: CPU
    Memory: Memory
  }
  dependsOn: [
    arcMachine
    dataDisks
    networkInterface
  ]
}

// ===================== Outputs =====================
@description('Resource ID of the gallery image used by the VM (created or existing).')
output imageId string = effectiveImageId

@description('Resource ID of the created logical network.')
output logicalNetworkId string = logicalNetwork.id

@description('Resource ID of the Arc HybridCompute machine.')
output machineId string = arcMachine.id

// ---- Resolved (auto-sourced) values, surfaced for debugging what the spec picked ----
@description('Resolved custom location resource ID.')
output resolvedCustomLocationId string = effectiveCustomLocationId

@description('Resolved default gateway.')
output resolvedGateway string = effectiveGateway

@description('Resolved subnet CIDR (address prefix).')
output resolvedAddressPrefix string = effectiveAddressPrefix

@description('Resolved DNS servers.')
output resolvedDnsServers array = effectiveDnsServers

@description('Resolved VM switch name.')
output resolvedVmSwitchName string = effectiveVmSwitchName

@description('Resolved AD domain FQDN.')
output resolvedDomainFqdn string = effectiveDomainFqdn

@description('Resolved VM name.')
output resolvedVmName string = effectiveVmName
