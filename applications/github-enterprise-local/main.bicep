// Deploy GHES infrastructure and post-configuration through Workload Orchestration.
// Passwords, license, and optional LDAP/TLS material are stored in an existing Key Vault.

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
param VmName string

@description('Administrator username for the GHES VM.')
param AdminUsername string

@description('Administrator password.')
@secure()
param AdminPassword string

@description('Number of virtual processors assigned to the VM. Input values: 4, 8, 16 or 32 vCPUs.')
@allowed([4, 8, 16, 32])
@minValue(4)
@maxValue(32)
param CPU int

@description('Memory assigned to the VM in MB. Supported range: 32768-131072 MB.')
@minValue(32768)
@maxValue(131072)
param Memory int

@description('Size of each data disk in GB. Minimum value is 500')
@minValue(500)
param DiskSizeGB int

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
@secure()
@maxLength(4096)
param GHESAdminPassword string = ''

@description('Optional comma-separated LDAP groups.')
param LdapUserGroups string = ''

@description('Optional LDAP site-admin group.')
param LdapAdminGroup string = ''

@description('LDAP connection method. SSL uses port 636; Plain uses port 389. The port is set automatically.')
@allowed(['Plain', 'SSL'])
param LdapMethod string = 'SSL'

@description('Optional base64 PEM TLS certificate/full chain; written to Key Vault only when supplied.')
@secure()
@maxLength(24000)
param TlsCertificateBase64 string = ''

@description('Optional base64 unencrypted RSA private key; written to Key Vault only when supplied.')
@secure()
@maxLength(24000)
param TlsPrivateKeyBase64 string = ''

@description('Optional base64 PEM CA, processed only with TLS.')
@secure()
@maxLength(24000)
param TlsCaBase64 string = ''

@description('Optional single OpenSSH public key.')
param SshPublicKey string = ''

var Location = 'eastus'
var cloudTargetName = 'cloud-target'
var contextName = 'defaultContext'
var contextHierarchyName = 'line'
var infraCapabilityName = 'ghes-infrastructure'
var ghesSolutionTemplateName = 'ghes-solution-template'
var ghesPostConfigSolutionTemplateName = 'ghes-postconfig-template'
var ghesSolutionTemplateVersionName = '1.0.0'
var ghesSpecName = 'ghesspec'
var ghesPostConfigSpecName = 'ghes-postconfig-spec'
var ghesSpecVersion = '1.0.0'
var CustomLocationId = ''
var VmImageName = 'ghes-image'
var CreateImage = true
var ExistingImageResourceId = ''
var IpAllocationMethod = 'Static'
var AddressPrefix = ''
var Vlan = 0
var VmSwitchName = ''
var DnsServers = []
var DefaultGateway = ''
var VmNamePrefix = 'ghes'
var ManagementConsolePasswordSecretName = 'ghes-mgmt-console-password'
var AdminPasswordSecretName = 'ghes-admin-password'
var GithubHostName = ''
var GithubHostLabel = 'githubenterpriselocal'
var LicensePart1SecretName = 'ghl-license-part1'
var LicensePart2SecretName = 'ghl-license-part2'
var SubdomainIsolation = false
var SignupEnabled = false
var PublicPages = false
var ManagePort = 8443
var ApplyTimeoutMinutes = 180
var ReadyTimeoutMinutes = 30
var SkipApply = false
var Verify = true
var VerifyStrict = false
var AsyncExecution = false
var RunCommandName = 'ghes-postconfig'
var keyVaultSecretsUserRoleDefinitionId = '4633458b-17de-408a-b874-0445c86b69e6'
var ghesPostConfigSolutionTemplateVersionName = '1.0.0'
var ghesPostConfigSpecVersion = '1.0.0'
var LdapBindPasswordSecretName = 'ghes-ldap-bind-password'
var LdapUid = 'sAMAccountName'
var TlsCertificateSecretName = 'ghes-tls-certificate'
var TlsPrivateKeySecretName = 'ghes-tls-private-key'
var TlsCaSecretName = 'ghes-tls-ca'

var ghesTemplate = {
  '$schema': 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
  contentVersion: '1.0.0.0'
  parameters: {
    clusterName: {
      type: 'string'
      metadata: {
        description: 'Azure Local cluster name; its deploymentSettings/default supplies domain/gateway/DNS/subnet/switch, and its custom location is derived by convention.'
      }
    }
    ImageName: {
      type: 'string'
      defaultValue: 'ghes-image'
      metadata: {
        description: 'Name for the VM image.'
      }
    }
    CustomLocationId: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'OVERRIDE: Resource ID of the custom location for Azure Local. Blank => derived by convention <clusterName>-customlocation.'
      }
    }
    LocalSharePath: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'Local file share path for the source image (VHDX). Required only when CreateImage=true.'
      }
    }
    StoragePathId: {
      type: 'string'
      metadata: {
        description: 'Resource ID of the storage path (container) where the image is stored.'
      }
    }
    CreateImage: {
      type: 'bool'
      defaultValue: true
      metadata: {
        description: 'Create the gallery image (true) or reference an existing one (false). Set false on redeploys against an existing image.'
      }
    }
    ExistingImageResourceId: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'When CreateImage=false: Resource ID of an existing gallery image. Blank => the image named <ImageName> in this resource group.'
      }
    }
    LogicalNetworkName: {
      type: 'string'
      defaultValue: 'ghes-lnet'
      metadata: {
        description: 'Name of the logical network resource.'
      }
    }
    IpAllocationMethod: {
      type: 'string'
      defaultValue: 'Static'
      metadata: {
        description: 'IP allocation method for the subnet (e.g. Static).'
      }
    }
    AddressPrefix: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'OVERRIDE: CIDR address prefix for the subnet (e.g. 10.0.0.0/24). Blank => derived from deploymentSettings subnetMask + gateway (octet-aligned masks /8,/16,/24). REQUIRED for non-octet-aligned masks.'
      }
    }
    Vlan: {
      type: 'int'
      defaultValue: 0
      minValue: 0
      maxValue: 4094
      metadata: {
        description: 'VLAN ID for the subnet (0-4094). Use 0 for untagged.'
      }
    }
    Location: {
      type: 'string'
      defaultValue: '[resourceGroup().location]'
      metadata: {
        description: 'Azure region/location for the deployment metadata.'
      }
    }
    VmSwitchName: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'OVERRIDE: Name of the Hyper-V virtual switch. Blank => derived from deploymentSettings host-network intent (ConvergedSwitch(<intent>)).'
      }
    }
    StartIp: {
      type: 'string'
      metadata: {
        description: 'Static IP for the GHES VM; also the start of the workload IP pool (NOT in deploymentSettings).'
      }
    }
    EndIp: {
      type: 'string'
      metadata: {
        description: 'End of the workload IP pool (NOT in deploymentSettings).'
      }
    }
    DnsServers: {
      type: 'array'
      defaultValue: []
      metadata: {
        description: 'OVERRIDE: One or more DNS server IP addresses. Empty array => from deploymentSettings.'
      }
    }
    DefaultGateway: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'OVERRIDE: Default gateway IP address for the subnet. Blank => from deploymentSettings.'
      }
    }
    VmName: {
      type: 'string'
      defaultValue: ''
      metadata: {
        description: 'OVERRIDE: Name of the virtual machine / Arc machine to create. Blank => <VmNamePrefix>-1.'
      }
    }
    VmNamePrefix: {
      type: 'string'
      defaultValue: 'ghes'
      metadata: {
        description: 'Hostname prefix used when VmName is blank.'
      }
    }
    KeyVaultId: {
      type: 'string'
      metadata: {
        description: 'Resource ID of the Key Vault containing the GHES secrets.'
      }
    }
    AdminUsername: {
      type: 'string'
      metadata: {
        description: 'Administrator username for the VM.'
      }
    }
    AdminPasswordKeyName: {
      type: 'string'
      metadata: {
        description: 'Name of the secret in the Key Vault containing the administrator password for the VM.'
      }
    }
    CPU: {
      type: 'int'
      defaultValue: 16
      minValue: 4
      maxValue: 32
      metadata: {
        description: 'Number of virtual processors to assign to the VM.'
      }
    }
    Memory: {
      type: 'int'
      defaultValue: 32768
      minValue: 32768
      maxValue: 131072
      metadata: {
        description: 'Memory to assign to the VM, in MB.'
      }
    }
    DiskSizeGB: {
      type: 'int'
      defaultValue: 500
      metadata: {
        description: 'Size of each data disk in GB.'
      }
    }
  }
  variables: {
    effectiveCustomLocationId: '[if(empty(parameters(\'CustomLocationId\')), resourceId(\'Microsoft.ExtendedLocation/customLocations\', format(\'{0}-customlocation\', parameters(\'clusterName\'))), parameters(\'CustomLocationId\'))]'
    maskToPrefix: {
      '255.0.0.0': 8
      '255.255.0.0': 16
      '255.255.255.0': 24
    }
    effectiveVmName: '[if(empty(parameters(\'VmName\')), format(\'{0}-1\', parameters(\'VmNamePrefix\')), parameters(\'VmName\'))]'
    effectiveImageId: '[if(parameters(\'CreateImage\'), resourceId(\'Microsoft.AzureStackHCI/galleryImages\', parameters(\'ImageName\')), if(empty(parameters(\'ExistingImageResourceId\')), resourceId(\'Microsoft.AzureStackHCI/galleryImages\', parameters(\'ImageName\')), parameters(\'ExistingImageResourceId\')))]'
  }
  resources: [
    {
      condition: '[parameters(\'CreateImage\')]'
      type: 'Microsoft.AzureStackHCI/galleryImages'
      apiVersion: '2025-04-01-preview'
      name: '[parameters(\'ImageName\')]'
      location: '[parameters(\'Location\')]'
      extendedLocation: {
        name: '[variables(\'effectiveCustomLocationId\')]'
        type: 'CustomLocation'
      }
      tags: {}
      properties: {
        osType: 'Linux'
        hyperVGeneration: 'V2'
        containerId: '[parameters(\'StoragePathId\')]'
        imagePath: '[parameters(\'LocalSharePath\')]'
      }
    }
    {
      type: 'Microsoft.AzureStackHCI/logicalNetworks'
      apiVersion: '2025-04-01-preview'
      name: '[parameters(\'LogicalNetworkName\')]'
      location: '[parameters(\'Location\')]'
      extendedLocation: {
        type: 'CustomLocation'
        name: '[variables(\'effectiveCustomLocationId\')]'
      }
      tags: {}
      properties: {
        subnets: [
          {
            name: '[parameters(\'LogicalNetworkName\')]'
            properties: {
              ipAllocationMethod: '[parameters(\'IpAllocationMethod\')]'
              addressPrefix: '[if(not(empty(parameters(\'AddressPrefix\'))), parameters(\'AddressPrefix\'), if(empty(if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 24), format(\'{0}.{1}.{2}.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[2]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 16), format(\'{0}.{1}.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 8), format(\'{0}.0.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0]), \'\')))), \'\', format(\'{0}/{1}\', if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 24), format(\'{0}.{1}.{2}.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[2]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 16), format(\'{0}.{1}.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 8), format(\'{0}.0.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0]), \'\'))), int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)))))]'
              vlan: '[parameters(\'Vlan\')]'
              ipPools: [
                {
                  name: '[format(\'{0}_ippool\', parameters(\'LogicalNetworkName\'))]'
                  start: '[parameters(\'StartIp\')]'
                  end: '[parameters(\'EndIp\')]'
                }
              ]
              routeTable: {
                properties: {
                  routes: [
                    {
                      name: '[parameters(\'LogicalNetworkName\')]'
                      properties: {
                        addressPrefix: '0.0.0.0/0'
                        nextHopIpAddress: '[if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\'))]'
                      }
                    }
                  ]
                }
              }
            }
          }
        ]
        vmSwitchName: '[if(not(empty(parameters(\'VmSwitchName\'))), parameters(\'VmSwitchName\'), format(\'ConvergedSwitch({0})\', toLower(reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.hostNetwork.intents[0].name)))]'
        dhcpOptions: {
          dnsServers: '[if(empty(parameters(\'DnsServers\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].dnsServers, parameters(\'DnsServers\'))]'
        }
      }
    }
    {
      copy: {
        name: 'dataDisks'
        count: 1
      }
      type: 'Microsoft.AzureStackHCI/virtualHardDisks'
      apiVersion: '2025-04-01-preview'
      name: '[format(\'{0}-datadisk{1}\', variables(\'effectiveVmName\'), copyIndex())]'
      location: '[parameters(\'Location\')]'
      extendedLocation: {
        type: 'CustomLocation'
        name: '[variables(\'effectiveCustomLocationId\')]'
      }
      properties: {
        diskSizeGB: '[parameters(\'DiskSizeGB\')]'
        dynamic: true
      }
    }
    {
      type: 'Microsoft.HybridCompute/machines'
      apiVersion: '2023-06-20-preview'
      name: '[variables(\'effectiveVmName\')]'
      location: '[parameters(\'Location\')]'
      kind: 'HCI'
      identity: {
        type: 'SystemAssigned'
      }
    }
    {
      type: 'Microsoft.AzureStackHCI/networkInterfaces'
      apiVersion: '2025-04-01-preview'
      name: '[variables(\'effectiveVmName\')]'
      location: '[parameters(\'Location\')]'
      extendedLocation: {
        type: 'CustomLocation'
        name: '[variables(\'effectiveCustomLocationId\')]'
      }
      properties: {
        ipConfigurations: [
          {
            name: '[variables(\'effectiveVmName\')]'
            properties: {
              gateway: '[if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\'))]'
              privateIPAddress: '[parameters(\'StartIp\')]'
              subnet: {
                id: '[resourceId(\'Microsoft.AzureStackHCI/logicalNetworks\', parameters(\'LogicalNetworkName\'))]'
              }
            }
          }
        ]
      }
      dependsOn: [
        '[resourceId(\'Microsoft.AzureStackHCI/logicalNetworks\', parameters(\'LogicalNetworkName\'))]'
      ]
    }
    {
      type: 'Microsoft.Resources/deployments'
      apiVersion: '2022-09-01'
      name: 'ghes-secrets'
      properties: {
        mode: 'Incremental'
        expressionEvaluationOptions: {
          scope: 'inner'
        }
        parameters: {
          Location: {
            value: '[parameters(\'Location\')]'
          }
          VmName: {
            value: '[variables(\'effectiveVmName\')]'
          }
          CustomLocationId: {
            value: '[variables(\'effectiveCustomLocationId\')]'
          }
          ImageId: {
            value: '[variables(\'effectiveImageId\')]'
          }
          StoragePathId: {
            value: '[parameters(\'StoragePathId\')]'
          }
          AdminUsername: {
            value: '[parameters(\'AdminUsername\')]'
          }
          CPU: {
            value: '[parameters(\'CPU\')]'
          }
          Memory: {
            value: '[parameters(\'Memory\')]'
          }
          DiskSizeGB: {
            value: '[parameters(\'DiskSizeGB\')]'
          }
          AdminPassword: {
            reference: {
              keyVault: {
                id: '[parameters(\'KeyVaultId\')]'
              }
              secretName: '[parameters(\'AdminPasswordKeyName\')]'
            }
          }
        }
        template: {
          '$schema': 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
          contentVersion: '1.0.0.0'
          parameters: {
            Location: {
              type: 'string'
            }
            VmName: {
              type: 'string'
            }
            CustomLocationId: {
              type: 'string'
            }
            ImageId: {
              type: 'string'
            }
            StoragePathId: {
              type: 'string'
            }
            AdminUsername: {
              type: 'string'
            }
            AdminPassword: {
              type: 'securestring'
            }
            CPU: {
              type: 'int'
            }
            Memory: {
              type: 'int'
            }
            DiskSizeGB: {
              type: 'int'
            }
          }
          resources: [
            {
              type: 'Microsoft.AzureStackHCI/virtualMachineInstances'
              apiVersion: '2025-04-01-preview'
              scope: '[resourceId(\'Microsoft.HybridCompute/machines\', parameters(\'VmName\'))]'
              name: 'default'
              extendedLocation: {
                type: 'CustomLocation'
                name: '[parameters(\'CustomLocationId\')]'
              }
              properties: {
                osProfile: {
                  adminUsername: '[parameters(\'AdminUsername\')]'
                  adminPassword: '[parameters(\'AdminPassword\')]'
                  computerName: '[parameters(\'VmName\')]'
                  linuxConfiguration: {
                    provisionVMAgent: true
                    provisionVMConfigAgent: true
                  }
                }
                hardwareProfile: {
                  vmSize: 'Default'
                  processors: '[parameters(\'CPU\')]'
                  memoryMB: '[parameters(\'Memory\')]'
                }
                securityProfile: {
                  uefiSettings: {
                    secureBootEnabled: false
                  }
                }
                storageProfile: {
                  copy: [
                    {
                      name: 'dataDisks'
                      count: 1
                      input: {
                        id: '[resourceId(\'Microsoft.AzureStackHCI/virtualHardDisks\', format(\'{0}-datadisk{1}\', parameters(\'VmName\'), copyIndex(\'dataDisks\')))]'
                      }
                    }
                  ]
                  imageReference: {
                    id: '[parameters(\'ImageId\')]'
                  }
                  vmConfigStoragePathId: '[parameters(\'StoragePathId\')]'
                }
                networkProfile: {
                  networkInterfaces: [
                    {
                      id: '[resourceId(\'Microsoft.AzureStackHCI/networkInterfaces\', parameters(\'VmName\'))]'
                    }
                  ]
                }
                httpProxyConfig: {}
              }
            }
          ]
        }
      }
      dependsOn: [
        '[resourceId(\'Microsoft.HybridCompute/machines\', variables(\'effectiveVmName\'))]'
        'dataDisks'
        '[resourceId(\'Microsoft.AzureStackHCI/galleryImages\', parameters(\'ImageName\'))]'
        '[resourceId(\'Microsoft.AzureStackHCI/networkInterfaces\', variables(\'effectiveVmName\'))]'
      ]
    }
  ]
  outputs: {
    imageId: {
      type: 'string'
      metadata: {
        description: 'Resource ID of the gallery image used by the VM (created or existing).'
      }
      value: '[variables(\'effectiveImageId\')]'
    }
    logicalNetworkId: {
      type: 'string'
      metadata: {
        description: 'Resource ID of the created logical network.'
      }
      value: '[resourceId(\'Microsoft.AzureStackHCI/logicalNetworks\', parameters(\'LogicalNetworkName\'))]'
    }
    machineId: {
      type: 'string'
      metadata: {
        description: 'Resource ID of the Arc HybridCompute machine.'
      }
      value: '[resourceId(\'Microsoft.HybridCompute/machines\', variables(\'effectiveVmName\'))]'
    }
    resolvedCustomLocationId: {
      type: 'string'
      metadata: {
        description: 'Resolved custom location resource ID.'
      }
      value: '[variables(\'effectiveCustomLocationId\')]'
    }
    resolvedGateway: {
      type: 'string'
      metadata: {
        description: 'Resolved default gateway.'
      }
      value: '[if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\'))]'
    }
    resolvedAddressPrefix: {
      type: 'string'
      metadata: {
        description: 'Resolved subnet CIDR (address prefix).'
      }
      value: '[if(not(empty(parameters(\'AddressPrefix\'))), parameters(\'AddressPrefix\'), if(empty(if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 24), format(\'{0}.{1}.{2}.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[2]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 16), format(\'{0}.{1}.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 8), format(\'{0}.0.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0]), \'\')))), \'\', format(\'{0}/{1}\', if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 24), format(\'{0}.{1}.{2}.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[2]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 16), format(\'{0}.{1}.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0], split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[1]), if(equals(int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)), 8), format(\'{0}.0.0.0\', split(if(empty(parameters(\'DefaultGateway\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].gateway, parameters(\'DefaultGateway\')), \'.\')[0]), \'\'))), int(coalesce(tryGet(variables(\'maskToPrefix\'), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].subnetMask), 0)))))]'
    }
    resolvedDnsServers: {
      type: 'array'
      metadata: {
        description: 'Resolved DNS servers.'
      }
      value: '[if(empty(parameters(\'DnsServers\')), reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.infrastructureNetwork[0].dnsServers, parameters(\'DnsServers\'))]'
    }
    resolvedVmSwitchName: {
      type: 'string'
      metadata: {
        description: 'Resolved VM switch name.'
      }
      value: '[if(not(empty(parameters(\'VmSwitchName\'))), parameters(\'VmSwitchName\'), format(\'ConvergedSwitch({0})\', toLower(reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.hostNetwork.intents[0].name)))]'
    }
    resolvedDomainFqdn: {
      type: 'string'
      metadata: {
        description: 'Resolved AD domain FQDN.'
      }
      value: '[reference(resourceId(\'Microsoft.AzureStackHCI/clusters/deploymentSettings\', split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[0], split(format(\'{0}/default\', parameters(\'clusterName\')), \'/\')[1]), \'2024-04-01\').deploymentConfiguration.scaleUnits[0].deploymentData.domainFqdn]'
    }
    resolvedVmName: {
      type: 'string'
      metadata: {
        description: 'Resolved VM name.'
      }
      value: '[variables(\'effectiveVmName\')]'
    }
  }
}
var ghesPostConfigTemplate = {
  '$schema': 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
  contentVersion: '1.0.0.0'
  metadata: {
    _generator: {
      name: 'bicep'
      version: '0.48.1.52935'
      templateHash: '13898011410630063581'
    }
  }
  parameters: {
    Location: {
      type: 'string'
    }
    VmName: {
      type: 'string'
    }
    KeyVaultUri: {
      type: 'string'
    }
    LicenseBase64Part1KeyName: {
      type: 'string'
    }
    LicenseBase64Part2KeyName: {
      type: 'string'
    }
    GithubHostName: {
      type: 'string'
    }
    SubdomainIsolation: {
      type: 'bool'
      defaultValue: false
    }
    SignupEnabled: {
      type: 'bool'
      defaultValue: false
    }
    PublicPages: {
      type: 'bool'
      defaultValue: false
    }
    ManagePort: {
      type: 'int'
      defaultValue: 8443
    }
    ApplyTimeoutMinutes: {
      type: 'int'
      defaultValue: 180
    }
    ReadyTimeoutMinutes: {
      type: 'int'
      defaultValue: 30
    }
    SkipApply: {
      type: 'bool'
      defaultValue: false
      allowedValues: [
        false
      ]
    }
    AsyncExecution: {
      type: 'bool'
      defaultValue: false
    }
    RunCommandName: {
      type: 'string'
      defaultValue: 'ghes-postconfig'
    }
    internalBaseTimestamp: {
      type: 'string'
      defaultValue: '[utcNow()]'
    }
    ManagementConsolePasswordSecretName: {
      type: 'string'
    }
    LdapHost: {
      type: 'string'
      defaultValue: ''
    }
    LdapPort: {
      type: 'string'
      defaultValue: ''
    }
    LdapBaseDn: {
      type: 'string'
      defaultValue: ''
    }
    LdapBindDn: {
      type: 'string'
      defaultValue: ''
    }
    LdapBindPasswordSecretName: {
      type: 'string'
      defaultValue: ''
    }
    LdapUserGroups: {
      type: 'string'
      defaultValue: ''
    }
    LdapAdminGroup: {
      type: 'string'
      defaultValue: ''
    }
    LdapUid: {
      type: 'string'
      defaultValue: 'sAMAccountName'
      minLength: 1
      maxLength: 64
    }
    LdapMethod: {
      type: 'string'
      defaultValue: 'SSL'
      allowedValues: [
        'Plain'
        'SSL'
      ]
    }
    TlsCertificateSecretName: {
      type: 'string'
      defaultValue: ''
    }
    TlsPrivateKeySecretName: {
      type: 'string'
      defaultValue: ''
    }
    TlsCaSecretName: {
      type: 'string'
      defaultValue: ''
    }
    InstallTlsCa: {
      type: 'bool'
      defaultValue: false
    }
    Verify: {
      type: 'bool'
      defaultValue: true
    }
    VerifyStrict: {
      type: 'bool'
      defaultValue: false
    }
    ConfigureLdap: {
      type: 'bool'
      defaultValue: false
    }
    ConfigureTls: {
      type: 'bool'
      defaultValue: false
    }
    SshPublicKey: {
      type: 'string'
      defaultValue: ''
    }
  }
  variables: {
    '$fxv#0': loadTextContent('./BicepTemplates/ghes-all/post-config.sh')
    '$fxv#1': loadTextContent('./BicepTemplates/ghes-all/upload-post-config.sh')
    scriptStorageAccountName: '[toLower(format(\'ghes{0}\', take(uniqueString(subscription().id, resourceGroup().id, parameters(\'VmName\')), 20)))]'
    scriptContainerName: 'scripts'
    scriptBlobName: 'post-config.sh'
    scriptSasRequest: {
      canonicalizedResource: '[format(\'/blob/{0}/{1}/{2}\', variables(\'scriptStorageAccountName\'), variables(\'scriptContainerName\'), variables(\'scriptBlobName\'))]'
      signedResource: 'b'
      signedPermission: 'r'
      signedProtocol: 'https'
      signedStart: '[dateTimeAdd(parameters(\'internalBaseTimestamp\'), \'-PT5M\')]'
      signedExpiry: '[dateTimeAdd(parameters(\'internalBaseTimestamp\'), \'P1DT15M\')]'
    }
  }
  resources: [
    {
      type: 'Microsoft.Storage/storageAccounts'
      apiVersion: '2023-05-01'
      name: '[variables(\'scriptStorageAccountName\')]'
      location: '[parameters(\'Location\')]'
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
    {
      type: 'Microsoft.Storage/storageAccounts/blobServices'
      apiVersion: '2023-05-01'
      name: '[format(\'{0}/{1}\', variables(\'scriptStorageAccountName\'), \'default\')]'
      dependsOn: [
        '[resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\'))]'
      ]
    }
    {
      type: 'Microsoft.Storage/storageAccounts/blobServices/containers'
      apiVersion: '2023-05-01'
      name: '[format(\'{0}/{1}/{2}\', variables(\'scriptStorageAccountName\'), \'default\', variables(\'scriptContainerName\'))]'
      properties: {
        publicAccess: 'None'
      }
      dependsOn: [
        '[resourceId(\'Microsoft.Storage/storageAccounts/blobServices\', variables(\'scriptStorageAccountName\'), \'default\')]'
      ]
    }
    {
      type: 'Microsoft.Resources/deploymentScripts'
      apiVersion: '2023-08-01'
      name: 'upload-ghes-post-config'
      location: '[parameters(\'Location\')]'
      kind: 'AzureCLI'
      properties: {
        azCliVersion: '2.89.1'
        environmentVariables: [
          {
            name: 'AZURE_STORAGE_KEY'
            secureValue: '[listKeys(resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\')), \'2023-05-01\').keys[0].value]'
          }
          {
            name: 'STORAGE_ACCOUNT_NAME'
            value: '[variables(\'scriptStorageAccountName\')]'
          }
          {
            name: 'ASSET_CONTAINER_NAME'
            value: '[variables(\'scriptContainerName\')]'
          }
          {
            name: 'SCRIPT_BLOB_NAME'
            value: '[variables(\'scriptBlobName\')]'
          }
          {
            name: 'POST_CONFIG_SCRIPT'
            value: '[variables(\'$fxv#0\')]'
          }
        ]
        scriptContent: '[variables(\'$fxv#1\')]'
        timeout: 'PT15M'
        cleanupPreference: 'Always'
        retentionInterval: 'P1D'
        forceUpdateTag: '[parameters(\'internalBaseTimestamp\')]'
      }
      dependsOn: [
        '[resourceId(\'Microsoft.Storage/storageAccounts/blobServices/containers\', variables(\'scriptStorageAccountName\'), \'default\', variables(\'scriptContainerName\'))]'
        '[resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\'))]'
      ]
    }
    {
      type: 'Microsoft.HybridCompute/machines/runCommands'
      apiVersion: '2024-07-10'
      name: '[format(\'{0}/{1}\', parameters(\'VmName\'), parameters(\'RunCommandName\'))]'
      location: '[parameters(\'Location\')]'
      properties: {
        asyncExecution: '[parameters(\'AsyncExecution\')]'
        timeoutInSeconds: '[mul(add(add(parameters(\'ReadyTimeoutMinutes\'), mul(parameters(\'ApplyTimeoutMinutes\'), 2)), 50), 60)]'
        source: {
          scriptUri: '[format(\'{0}{1}/{2}?{3}\', reference(resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\')), \'2023-05-01\').primaryEndpoints.blob, variables(\'scriptContainerName\'), variables(\'scriptBlobName\'), listServiceSas(resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\')), \'2023-05-01\', variables(\'scriptSasRequest\')).serviceSasToken)]'
        }
        parameters: [
          {
            name: 'GHES_HOSTNAME'
            value: '[parameters(\'GithubHostName\')]'
          }
          {
            name: 'GHES_SUBDOMAIN_ISOLATION'
            value: '[string(parameters(\'SubdomainIsolation\'))]'
          }
          {
            name: 'GHES_SIGNUP_ENABLED'
            value: '[string(parameters(\'SignupEnabled\'))]'
          }
          {
            name: 'GHES_PUBLIC_PAGES'
            value: '[string(parameters(\'PublicPages\'))]'
          }
          {
            name: 'GHES_MANAGE_PORT'
            value: '[string(parameters(\'ManagePort\'))]'
          }
          {
            name: 'GHES_APPLY_TIMEOUT_MIN'
            value: '[string(parameters(\'ApplyTimeoutMinutes\'))]'
          }
          {
            name: 'GHES_READY_TIMEOUT_MIN'
            value: '[string(parameters(\'ReadyTimeoutMinutes\'))]'
          }
          {
            name: 'GHES_SKIP_APPLY'
            value: '[string(parameters(\'SkipApply\'))]'
          }
          {
            name: 'GHES_VERIFY'
            value: '[string(parameters(\'Verify\'))]'
          }
          {
            name: 'GHES_VERIFY_STRICT'
            value: '[string(parameters(\'VerifyStrict\'))]'
          }
          {
            name: 'GHES_KEYVAULT_URI'
            value: '[parameters(\'KeyVaultUri\')]'
          }
          {
            name: 'GHES_LICENSE_PART1_SECRET_NAME'
            value: '[parameters(\'LicenseBase64Part1KeyName\')]'
          }
          {
            name: 'GHES_LICENSE_PART2_SECRET_NAME'
            value: '[parameters(\'LicenseBase64Part2KeyName\')]'
          }
          {
            name: 'GHES_MGMT_PASSWORD_SECRET_NAME'
            value: '[parameters(\'ManagementConsolePasswordSecretName\')]'
          }
          {
            name: 'GHES_LDAP_HOST'
            value: '[parameters(\'LdapHost\')]'
          }
          {
            name: 'GHES_LDAP_PORT'
            value: '[string(parameters(\'LdapPort\'))]'
          }
          {
            name: 'GHES_LDAP_BASE'
            value: '[parameters(\'LdapBaseDn\')]'
          }
          {
            name: 'GHES_LDAP_BIND_DN'
            value: '[parameters(\'LdapBindDn\')]'
          }
          {
            name: 'GHES_LDAP_BIND_PASSWORD_SECRET_NAME'
            value: '[parameters(\'LdapBindPasswordSecretName\')]'
          }
          {
            name: 'GHES_LDAP_USER_GROUPS'
            value: '[parameters(\'LdapUserGroups\')]'
          }
          {
            name: 'GHES_LDAP_ADMIN_GROUP'
            value: '[parameters(\'LdapAdminGroup\')]'
          }
          {
            name: 'GHES_LDAP_UID'
            value: '[parameters(\'LdapUid\')]'
          }
          {
            name: 'GHES_LDAP_METHOD'
            value: '[parameters(\'LdapMethod\')]'
          }
          {
            name: 'GHES_TLS_CERT_SECRET_NAME'
            value: '[parameters(\'TlsCertificateSecretName\')]'
          }
          {
            name: 'GHES_TLS_KEY_SECRET_NAME'
            value: '[parameters(\'TlsPrivateKeySecretName\')]'
          }
          {
            name: 'GHES_TLS_CA_SECRET_NAME'
            value: '[parameters(\'TlsCaSecretName\')]'
          }
          {
            name: 'GHES_INSTALL_TLS_CA'
            value: '[string(parameters(\'InstallTlsCa\'))]'
          }
          {
            name: 'GHES_CONFIGURE_LDAP'
            value: '[string(parameters(\'ConfigureLdap\'))]'
          }
          {
            name: 'GHES_CONFIGURE_TLS'
            value: '[string(parameters(\'ConfigureTls\'))]'
          }
          {
            name: 'GHES_SSH_PUBLIC_KEY'
            value: '[parameters(\'SshPublicKey\')]'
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
        '[resourceId(\'Microsoft.Storage/storageAccounts/blobServices/containers\', variables(\'scriptStorageAccountName\'), \'default\', variables(\'scriptContainerName\'))]'
        '[resourceId(\'Microsoft.Storage/storageAccounts\', variables(\'scriptStorageAccountName\'))]'
        '[resourceId(\'Microsoft.Resources/deploymentScripts\', \'upload-ghes-post-config\')]'
      ]
    }
  ]
}

var keyVaultIdSegments = split(KeyVaultResourceId, '/')
var keyVaultSubscriptionId = keyVaultIdSegments[2]
var keyVaultResourceGroupName = keyVaultIdSegments[4]
var keyVaultName = keyVaultIdSegments[8]
var canonicalKeyVaultResourceId = '/subscriptions/${keyVaultSubscriptionId}/resourceGroups/${keyVaultResourceGroupName}/providers/Microsoft.KeyVault/vaults/${keyVaultName}'

var createContext = empty(existingContextId)
var contextIdParts = split(createContext ? resourceId('Microsoft.Edge/contexts', contextName) : existingContextId, '/')
var existingContextSubscriptionId = contextIdParts[2]
var existingContextResourceGroup = contextIdParts[4]
var existingContextName = contextIdParts[8]
var effectiveContextId = createContext ? resourceId('Microsoft.Edge/contexts', contextName) : existingContextId

var LdapPort = LdapMethod == 'SSL' ? '636' : '389'

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  name: keyVaultName
}

resource clusterDeploymentSettings 'Microsoft.AzureStackHCI/clusters/deploymentSettings@2024-04-01' existing = {
  name: '${clusterName}/default'
}

resource ghesTemplateSpec 'Microsoft.Resources/templateSpecs@2022-02-01' = {
  name: ghesSpecName
  location: Location
  properties: {
    displayName: 'GitHub Enterprise Server infrastructure on Azure Local'
    description: 'Stage 1 GHES infrastructure through Arc machine and VM instance creation.'
  }
}

resource ghesTemplateSpecVersion 'Microsoft.Resources/templateSpecs/versions@2022-02-01' = {
  parent: ghesTemplateSpec
  name: ghesSpecVersion
  location: Location
  properties: {
    description: 'Stage 1 GHES infrastructure through Arc machine and VM instance creation.'
    mainTemplate: ghesTemplate
  }
}

resource ghesPostConfigTemplateSpec 'Microsoft.Resources/templateSpecs@2022-02-01' = {
  name: ghesPostConfigSpecName
  location: Location
  properties: {
    displayName: 'GitHub Enterprise Server post-configuration on Azure Local'
    description: 'Stage 2 private script delivery and Arc Run Command template.'
  }
}

resource ghesPostConfigTemplateSpecVersion 'Microsoft.Resources/templateSpecs/versions@2022-02-01' = {
  parent: ghesPostConfigTemplateSpec
  name: ghesPostConfigSpecVersion
  location: Location
  properties: {
    description: 'Stage 2 private script storage, upload, SAS, and Arc Run Command resources.'
    mainTemplate: ghesPostConfigTemplate
  }
}

resource newContext 'Microsoft.Edge/contexts@2026-03-01' = if (createContext) {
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

resource existingContext 'Microsoft.Edge/contexts@2026-03-01' existing = if (!createContext) {
  scope: resourceGroup(existingContextSubscriptionId, existingContextResourceGroup)
  name: existingContextName
}

var existingCapabilities = createContext ? [] : existingContext!.properties.capabilities
var existingCapabilityNames = map(existingCapabilities, capability => capability.name)
var mergedCapabilities = contains(existingCapabilityNames, infraCapabilityName)
  ? existingCapabilities
  : concat(existingCapabilities, [
      {
        name: infraCapabilityName
        description: 'Capability used by the GHES deployment.'
        state: 'active'
      }
    ])
var existingHierarchies = createContext ? [] : existingContext!.properties.hierarchies
var effectiveHierarchies = empty(existingHierarchies)
  ? [
      {
        name: contextHierarchyName
        description: 'Hierarchy used by the GHES cloud target.'
      }
    ]
  : existingHierarchies
var effectiveHierarchyName = last(effectiveHierarchies).name

module updateExistingContext './BicepTemplates/ghes-all/update-context.bicep' = if (!createContext) {
  scope: resourceGroup(existingContextSubscriptionId, existingContextResourceGroup)
  name: 'updateExistingContext-${uniqueString('updateExistingContext', deployment().name)}'
  params: {
    contextName: existingContextName
    location: createContext ? Location : existingContext!.location
    tags: createContext ? {} : (existingContext!.tags ?? {})
    capabilities: mergedCapabilities
    hierarchies: effectiveHierarchies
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
    hierarchyLevel: effectiveHierarchyName
  }
  dependsOn: [
    newContext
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

  @onlyIfNotExists()
  resource solutionVersion 'versions@2026-05-01-preview' = {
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
          KeyVaultId: keyVault.id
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
                name: ghesTemplateSpec.name
                version: ghesSpecVersion
              }
            }
          }
        ]
      }
    }
    dependsOn: [
      ghesTemplateSpecVersion
    ]
  }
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
    ghesSolutionTemplate::solutionVersion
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

  @onlyIfNotExists()
  resource solutionVersion 'versions@2026-05-01-preview' = {
    name: ghesPostConfigSolutionTemplateVersionName
    properties: {
      configurations: {
        configs: {
          Location: Location
          VmName: VmName
          KeyVaultUri: keyVault.properties.vaultUri
          LicenseBase64Part1KeyName: LicensePart1SecretName
          LicenseBase64Part2KeyName: LicensePart2SecretName
          GithubHostName: !empty(GithubHostName)
            ? GithubHostName
            : '${GithubHostLabel}.${clusterDeploymentSettings.properties.deploymentConfiguration.scaleUnits[0].deploymentData.domainFqdn}'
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
          LdapBindPasswordSecretName: empty(GHESAdminPassword) ? '' : LdapBindPasswordSecretName
          LdapUserGroups: LdapUserGroups
          LdapAdminGroup: LdapAdminGroup
          LdapUid: LdapUid
          LdapMethod: LdapMethod
          TlsCertificateSecretName: empty(TlsCertificateBase64) ? '' : TlsCertificateSecretName
          TlsPrivateKeySecretName: empty(TlsPrivateKeyBase64) ? '' : TlsPrivateKeySecretName
          TlsCaSecretName: empty(TlsCaBase64) ? '' : TlsCaSecretName
          InstallTlsCa: (!empty(TlsCertificateBase64) || !empty(TlsPrivateKeyBase64)) && !empty(TlsCaBase64)
          Verify: Verify
          VerifyStrict: VerifyStrict
          SshPublicKey: SshPublicKey
          ConfigureLdap: !empty(DomainController) || !empty(LdapBaseDomainName) || !empty(GHESAdminUsername) || !empty(GHESAdminPassword) || !empty(LdapUserGroups)
          ConfigureTls: !empty(TlsCertificateBase64) || !empty(TlsPrivateKeyBase64)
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
                name: ghesPostConfigTemplateSpec.name
                version: ghesPostConfigSpecVersion
              }
            }
          }
        ]
      }
    }
    dependsOn: [
      ghesPostConfigTemplateSpecVersion
    ]
  }
}

module keyVaultSecrets './BicepTemplates/ghes-all/key-vault-secrets.bicep' = {
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  name: 'ghes-secrets'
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

// The Arc machine identity is available only after the infrastructure deployment.
module deferredKeyVaultRbac './BicepTemplates/ghes-all/key-vault-rbac.bicep' = {
  scope: resourceGroup(keyVaultSubscriptionId, keyVaultResourceGroupName)
  name: 'ghes-deferred-key-vault-rbac'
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
    ghesPostConfigSolutionTemplate::solutionVersion
  ]
}

@description('Resource ID of the Key Vault containing the GHES passwords.')
output keyVaultResourceId string = canonicalKeyVaultResourceId

@description('URI of the Key Vault containing the GHES passwords.')
output keyVaultUri string = keyVault.properties.vaultUri

@description('Resource ID of the stage 1 infrastructure Template Spec version.')
output infrastructureTemplateSpecVersionId string = ghesTemplateSpecVersion.id

@description('Resource ID of the stage 2 post-configuration Template Spec version.')
output postConfigTemplateSpecVersionId string = resourceId(
  'Microsoft.Resources/templateSpecs/versions',
  ghesPostConfigSpecName,
  ghesSpecVersion
)

@description('Resource ID of the stage 1 infrastructure Solution Deployment.')
output infrastructureSolutionDeploymentId string = ghesDeployment.id

@description('Resource ID of the stage 2 post-configuration Solution Deployment.')
output postConfigSolutionDeploymentId string = ghesPostConfigDeployment.id

@description('Resource ID of the embedded-template post-configuration Run Command.')
output runCommandResourceId string = resourceId('Microsoft.HybridCompute/machines/runCommands', VmName, RunCommandName)

@description('Resource ID of the Microsoft.Edge context used by the cloud target.')
output contextResourceId string = effectiveContextId
