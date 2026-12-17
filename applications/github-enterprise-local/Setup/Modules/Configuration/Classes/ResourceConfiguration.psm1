using module '.\LogicalNetworkConfiguration.psm1'
using module '..\ConfigurationUtilities.psm1'
using module '..\..\ArcVmDeployment\ResourcePlacement.psm1'

class VmImageConfiguration {
    [string]$Name = 'ghes-image'
    [string]$LocalImageSourcePath
    [string]$ImageResourceGroupNameOverride

    VmImageConfiguration() {}

    [void] Validate([bool]$useExistingImage) {
        if ([string]::IsNullOrWhiteSpace($this.Name)) {
            throw 'Configuration.Resources.Image.Name is required.'
        }
        if (-not $useExistingImage -and [string]::IsNullOrWhiteSpace($this.LocalImageSourcePath)) {
            throw 'Configuration.Resources.Image.LocalImageSourcePath is required.'
        }
    }
}

class VirtualMachineConfiguration {
    [string]$Name = 'ghes-vm'
    [int]$Cpu = 16
    [int]$MemoryMB = 32768
    [int]$DataDiskSizeGB = 500

    [void] Validate() {
        if ([string]::IsNullOrWhiteSpace($this.Name)) {
            throw 'Configuration.Resources.VirtualMachine.Name is required.'
        }
        if ($this.Cpu -lt 4 -or $this.Cpu -gt 64) {
            throw 'Configuration.Resources.VirtualMachine.Cpu must be between 4 and 64.'
        }
        if ($this.MemoryMB -lt 32768 -or $this.MemoryMB -gt 524288) {
            throw 'Configuration.Resources.VirtualMachine.MemoryMB must be between 32768 and 524288.'
        }
        if ($this.DataDiskSizeGB -lt 500 -or $this.DataDiskSizeGB -gt 5000) {
            throw 'Configuration.Resources.VirtualMachine.DataDiskSizeGB must be between 500 and 5000.'
        }
    }
}

class ResourceConfiguration {
    [string]$SubscriptionId
    [string]$ResourceGroupName
    [string]$Location
    [string]$CustomLocationId
    [VmImageConfiguration]$Image = [VmImageConfiguration]::new()
    [LogicalNetworkConfiguration]$LogicalNetwork = [LogicalNetworkConfiguration]::new()
    [VirtualMachineConfiguration]$VirtualMachine = [VirtualMachineConfiguration]::new()
    [string]$StoragePathIdOverride
    [Nullable[int]]$ArmDeploymentPollIntervalSecondsOverride
    [Nullable[int]]$ArcDeploymentTimeoutMinutesOverride

    ResourceConfiguration() {
        $this.ArmDeploymentPollIntervalSecondsOverride = 30
        $this.ArcDeploymentTimeoutMinutesOverride = 5
    }

    [void] ResolveDependentDefaults() {
        if ([string]::IsNullOrWhiteSpace($this.StoragePathIdOverride) -and
            -not [string]::IsNullOrWhiteSpace($this.SubscriptionId) -and
            -not [string]::IsNullOrWhiteSpace($this.ResourceGroupName) -and
            -not [string]::IsNullOrWhiteSpace($this.Location) -and
            -not [string]::IsNullOrWhiteSpace($this.CustomLocationId)) {
            $this.StoragePathIdOverride = Get-GhesDefaultStoragePathId -Configuration $this
        }
    }

    [void] Validate([bool]$useExistingLogicalNetwork, [bool]$useExistingImage) {
        if ($null -ne $this.ArcDeploymentTimeoutMinutesOverride -and
            ($this.ArcDeploymentTimeoutMinutesOverride -lt 1 -or $this.ArcDeploymentTimeoutMinutesOverride -gt 1440)) {
            throw 'Configuration.Resources.ArcDeploymentTimeoutMinutesOverride must be between 1 and 1440.'
        }
        if ($null -ne $this.ArmDeploymentPollIntervalSecondsOverride -and
            ($this.ArmDeploymentPollIntervalSecondsOverride -lt 1 -or $this.ArmDeploymentPollIntervalSecondsOverride -gt 3600)) {
            throw 'Configuration.Resources.ArmDeploymentPollIntervalSecondsOverride must be between 1 and 3600.'
        }
        foreach ($name in @('SubscriptionId', 'ResourceGroupName', 'Location', 'CustomLocationId')) {
            if ([string]::IsNullOrWhiteSpace($this.$name)) {
                throw "Configuration.Resources.$name is required."
            }
        }
        foreach ($name in @('Image', 'LogicalNetwork', 'VirtualMachine')) {
            if ($null -eq $this.$name) {
                throw "Configuration.Resources.$name section is required."
            }
        }
        # Validate the custom-location ID's format, type and subscription.
        Get-GhesResourceGroupNameFromResourceId -ResourceId $this.CustomLocationId `
            -ResourceType 'Microsoft.ExtendedLocation/customLocations' `
            -SubscriptionId $this.SubscriptionId -PropertyPath 'Configuration.Resources.CustomLocationId' | Out-Null
        # Validate the optional storage-container ID's format, type and subscription.
        if (-not [string]::IsNullOrWhiteSpace($this.StoragePathIdOverride)) {
            Get-GhesResourceGroupNameFromResourceId -ResourceId $this.StoragePathIdOverride `
                -ResourceType 'Microsoft.AzureStackHCI/storageContainers' `
                -SubscriptionId $this.SubscriptionId -PropertyPath 'Configuration.Resources.StoragePathIdOverride' | Out-Null
        }
        
        $this.Image.Validate($useExistingImage)
        $this.LogicalNetwork.Validate($true, $useExistingLogicalNetwork)
        $this.VirtualMachine.Validate()
    }
}

Export-ModuleMember -Function @()
