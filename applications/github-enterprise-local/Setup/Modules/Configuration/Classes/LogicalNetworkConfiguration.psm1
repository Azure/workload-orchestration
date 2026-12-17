using module '..\ConfigurationUtilities.psm1'

class LogicalNetworkConfiguration {

    [string]$Name = 'ghes-lnet'
    [string]$StartingIpAddress
    [string]$Gateway
    [string]$EndingIpAddress
    [string]$IpAddressPrefix
    [string[]]$DnsServers
    [string]$VMSwitchName
    [int]$Vlan = -1
    [string]$LNetResourceGroupNameOverride
    [string]$IpAllocationMethodOverride

    LogicalNetworkConfiguration() {
        $this.IpAllocationMethodOverride = 'Static'
    }

    [void] Validate([bool]$requireNetworkSettings, [bool]$useExistingLogicalNetwork) {
        if ($requireNetworkSettings -and -not [string]::IsNullOrWhiteSpace($this.IpAllocationMethodOverride) -and $this.IpAllocationMethodOverride -notin @('Static', 'Dynamic')) {
            throw "Configuration.Resources.LogicalNetwork.IpAllocationMethodOverride must be 'Static' or 'Dynamic'."
        }
        if ([string]::IsNullOrWhiteSpace($this.StartingIpAddress)) {
            throw 'Configuration.Resources.LogicalNetwork.StartingIpAddress is required.'
        }
        $start = [LogicalNetworkConfiguration]::ConvertIPv4AddressToNumber($this.StartingIpAddress, 'Configuration.Resources.LogicalNetwork.StartingIpAddress')

        if (-not $requireNetworkSettings) { return }

        foreach ($name in @('Gateway', 'Name')) {
            if ([string]::IsNullOrWhiteSpace($this.$name)) {
                throw "Configuration.Resources.LogicalNetwork.$name is required."
            }
        }
        $gatewayValue = [LogicalNetworkConfiguration]::ConvertIPv4AddressToNumber($this.Gateway, 'Configuration.Resources.LogicalNetwork.Gateway')

        if ($useExistingLogicalNetwork) { return }

        foreach ($name in @('EndingIpAddress', 'IpAddressPrefix', 'VMSwitchName')) {
            if ([string]::IsNullOrWhiteSpace($this.$name)) {
                throw "Configuration.Resources.LogicalNetwork.$name is required."
            }
        }

        if (-not $this.DnsServers -or $this.DnsServers.Count -eq 0) {
            throw 'Configuration.Resources.LogicalNetwork.DnsServers must contain at least one DNS server.'
        }

        foreach ($server in $this.DnsServers) {
            $null = Test-GHESIPv4Address -Value $server -PropertyPath 'Configuration.Resources.LogicalNetwork.DnsServers'
        }
        $end = [LogicalNetworkConfiguration]::ConvertIPv4AddressToNumber($this.EndingIpAddress, 'Configuration.Resources.LogicalNetwork.EndingIpAddress')
        if ($start -gt $end) {
            throw 'Configuration.Resources.LogicalNetwork.EndingIpAddress must not precede StartingIpAddress.'
        }

        $prefixParts = $this.IpAddressPrefix.Split('/')
        [int]$prefixLength = 0
        if ($prefixParts.Count -ne 2 -or
            -not [int]::TryParse($prefixParts[1], [Globalization.NumberStyles]::None,
                [Globalization.CultureInfo]::InvariantCulture, [ref]$prefixLength) -or
            $prefixLength -gt 32 -or [string]$prefixLength -cne $prefixParts[1]) {
            throw 'Configuration.Resources.LogicalNetwork.IpAddressPrefix must be a valid IPv4 CIDR prefix (0-32).'
        }
        $prefixAddress = [LogicalNetworkConfiguration]::ConvertIPv4AddressToNumber($prefixParts[0], 'Configuration.Resources.LogicalNetwork.IpAddressPrefix')
        
        [uint64]$subnetSize = [math]::Pow(2, 32 - $prefixLength)
        [uint64]$subnetStart = $prefixAddress - ($prefixAddress % $subnetSize)
        [uint64]$subnetEnd = $subnetStart + $subnetSize - 1
        foreach ($entry in @(
            @{ Name = 'StartingIpAddress'; Value = $start }
            @{ Name = 'EndingIpAddress'; Value = $end }
            @{ Name = 'Gateway'; Value = $gatewayValue }
        )) {
            if ($entry.Value -lt $subnetStart -or $entry.Value -gt $subnetEnd) {
                throw "Configuration.Resources.LogicalNetwork.$($entry.Name) must be within IpAddressPrefix '$($this.IpAddressPrefix)'."
            }
        }
        
        if ($this.Vlan -lt 0 -or $this.Vlan -gt 4094) {
            throw 'Configuration.Resources.LogicalNetwork.Vlan must be between 0 and 4094.'
        }
    }

    hidden static [ipaddress] GetOffsetIPv4Address([ipaddress]$ipAddress, [int]$offset) {
        if ($ipAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
            throw "GetOffsetIPv4Address currently supports IPv4 only. Provided address: $ipAddress"
        }

        $bytes = $ipAddress.GetAddressBytes()
        [Array]::Reverse($bytes)
        $currentValue = [BitConverter]::ToUInt32($bytes, 0)
        $nextValueSigned = [int64]$currentValue + [int64]$offset
        if ($nextValueSigned -lt 0 -or $nextValueSigned -gt [uint32]::MaxValue) {
            throw "IP arithmetic overflow: start '$ipAddress' with offset '$offset' is outside IPv4 range."
        }

        $newBytes = [BitConverter]::GetBytes([uint32]$nextValueSigned)
        [Array]::Reverse($newBytes)
        $result = [ipaddress]::new($newBytes)
        return $result
    }

    hidden static [uint64] ConvertIPv4AddressToNumber([string]$value, [string]$propertyPath) {
        $null = Test-GHESIPv4Address -Value $value -PropertyPath $propertyPath
        [uint64]$number = 0
        foreach ($octet in $value.Split('.')) {
            $number = $number * 256 + [uint64]$octet
        }
        return $number
    }

}

Export-ModuleMember -Function @()
