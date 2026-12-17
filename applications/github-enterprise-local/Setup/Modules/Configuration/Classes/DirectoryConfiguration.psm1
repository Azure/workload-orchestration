using module '..\ConfigurationUtilities.psm1'

Set-StrictMode -Version Latest

class ActiveDirectoryConfiguration {
    [string]$UsersGroup = 'ghesUsers'
    [string]$AdminsGroup = 'ghesAdmins'
    [string]$DomainControllerOverride
    [string]$LdapMethodOverride
    [Nullable[int]]$LdapPortOverride

    [void] Validate([bool]$validateLdapSettings) {
        foreach ($name in @('UsersGroup', 'AdminsGroup')) {
            if ([string]::IsNullOrWhiteSpace($this.$name)) {
                throw "Configuration.ActiveDirectory.$name is required."
            }
        }
        if (-not $validateLdapSettings) { return }
        $method = ([string]$this.LdapMethodOverride).Trim()
        if (-not [string]::IsNullOrWhiteSpace($method) -and
            $method.ToUpperInvariant() -notin @('PLAIN', 'SSL')) {
            throw "Configuration.ActiveDirectory.LdapMethodOverride must be 'Plain' or 'SSL'."
        }
        if ($null -ne $this.LdapPortOverride -and
            ($this.LdapPortOverride -lt 1 -or $this.LdapPortOverride -gt 65535)) {
            throw 'Configuration.ActiveDirectory.LdapPortOverride must be between 1 and 65535.'
        }
    }
}

class DnsConfiguration {
    [string]$ServerOverride
    [string]$ZoneOverride

    [void] Validate() {
        $hasServer = -not [string]::IsNullOrWhiteSpace($this.ServerOverride)
        $hasZone = -not [string]::IsNullOrWhiteSpace($this.ZoneOverride)
        if ($hasServer -xor $hasZone) {
            throw 'Configuration.Dns.ServerOverride and ZoneOverride must be supplied together.'
        }
        if ($hasServer -and -not (Test-GhesHostNameOrIPv4Address -Value $this.ServerOverride)) {
            throw 'Configuration.Dns.ServerOverride must be a valid hostname or dotted-decimal IPv4 address.'
        }
        if ($hasZone) {
            [DnsConfiguration]::ValidateDnsName($this.ZoneOverride, 'Configuration.Dns.ZoneOverride')
        }
    }

    hidden static [void] ValidateDnsName([string]$value, [string]$propertyPath) {
        if ([string]::IsNullOrWhiteSpace($value) -or
            [Uri]::CheckHostName($value) -ne [UriHostNameType]::Dns -or
            -not (Test-GhesHostNameOrIPv4Address -Value $value)) {
            throw "$propertyPath must be a DNS name, not an IP address, URL or hostname with a port."
        }
    }

    [string] GetHostLabel([string]$hostName, [string]$zone) {
        $this.Validate()
        if ([string]::IsNullOrWhiteSpace($zone)) {
            throw 'An effective DNS zone is required to derive the DNS record label.'
        }
        [DnsConfiguration]::ValidateDnsName($zone, 'Effective DNS zone')
        if ([string]::IsNullOrWhiteSpace($hostName)) {
            throw "No DNS label could be derived from GitHubHostName '$hostName' in zone '$zone'."
        }
        [DnsConfiguration]::ValidateDnsName($hostName, 'GitHubHostName')
        if ($hostName -eq $zone) {
            throw "GitHubHostName '$hostName' is the zone apex '$zone'. Use a child name (e.g. 'ghes.$zone') or skip DNS setup with -SkipDnsInitialization."
        }
        if ($hostName.EndsWith(".$zone", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $hostName.Substring(0, $hostName.Length - $zone.Length - 1)
        }
        if ($hostName.Contains('.')) {
            throw "GitHubHostName '$hostName' is outside zone '$zone'. Set matching Dns.ServerOverride/ZoneOverride or skip DNS setup with -SkipDnsInitialization."
        }
        return $hostName
    }
}

Export-ModuleMember -Function @()
