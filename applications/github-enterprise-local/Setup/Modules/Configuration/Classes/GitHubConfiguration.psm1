using module '..\ConfigurationUtilities.psm1'
using module '..\..\GitHubProvisioning\ArtifactProvisioning.psm1'

class TlsConfiguration {
    [string]$CertificatePemPathOverride
    [string]$PrivateKeyPemPathOverride
    [string]$RootCaPemPathOverride

    TlsConfiguration() {
        $this.CertificatePemPathOverride, $this.PrivateKeyPemPathOverride, $this.RootCaPemPathOverride = Get-GhesDefaultTlsPaths
    }

    [void] NormalizePaths() {
        foreach ($name in @('CertificatePemPathOverride', 'PrivateKeyPemPathOverride', 'RootCaPemPathOverride')) {
            $this.$name = Resolve-GhesConfigurationFilePath -Path $this.$name
        }
    }

    [void] Validate() {
        $count = 0
        foreach ($name in @('CertificatePemPathOverride', 'PrivateKeyPemPathOverride', 'RootCaPemPathOverride')) {
            if (-not [string]::IsNullOrWhiteSpace($this.$name)) { $count++ }
        }
        if ($count -gt 0 -and $count -lt 3) {
            throw 'Configuration.GitHub.Tls.CertificatePemPathOverride, PrivateKeyPemPathOverride, and RootCaPemPathOverride must all be provided together.'
        }
        if ($count -eq 0) {
            throw 'Configuration.GitHub.Tls artifact paths are required. Resolve prerequisite configuration before initialization or deployment.'
        }
    }
}

class SshConfiguration {
    [string]$KeyName
    [string]$PrivateKeyPathOverride
    [string]$PublicKeyPathOverride
    [string]$KeyTypeOverride

    SshConfiguration() {
        $this.KeyTypeOverride = 'ed25519'
    }

    [void] ResolveDependentDefaults() {
        if ([string]::IsNullOrWhiteSpace($this.PrivateKeyPathOverride) -or
            [string]::IsNullOrWhiteSpace($this.PublicKeyPathOverride)) {
            $paths = @(Get-GhesDefaultSshPaths -KeyName $this.KeyName -KeyType $this.KeyTypeOverride)
            if ([string]::IsNullOrWhiteSpace($this.PrivateKeyPathOverride)) { $this.PrivateKeyPathOverride = $paths[0] }
            if ([string]::IsNullOrWhiteSpace($this.PublicKeyPathOverride)) { $this.PublicKeyPathOverride = $paths[1] }
        }
    }

    [void] NormalizePaths() {
        foreach ($name in @('PrivateKeyPathOverride', 'PublicKeyPathOverride')) {
            $this.$name = Resolve-GhesConfigurationFilePath -Path $this.$name
        }
    }

    [void] Validate([bool]$generate) {
        $hasPrivateKey = -not [string]::IsNullOrWhiteSpace($this.PrivateKeyPathOverride)
        $hasPublicKey = -not [string]::IsNullOrWhiteSpace($this.PublicKeyPathOverride)
        if ($hasPrivateKey -xor $hasPublicKey) {
            throw 'Configuration.GitHub.Ssh.PrivateKeyPathOverride and PublicKeyPathOverride must be supplied together.'
        }
        if (-not $hasPrivateKey) {
            throw 'Configuration.GitHub.Ssh artifact paths are required. Resolve prerequisite configuration before initialization or deployment.'
        }
        if ($hasPrivateKey -and -not $generate) { return }
        if (-not [string]::IsNullOrWhiteSpace($this.KeyTypeOverride) -and $this.KeyTypeOverride -notin @('ed25519', 'rsa')) {
            throw "Configuration.GitHub.Ssh.KeyTypeOverride must be 'ed25519' or 'rsa'."
        }
    }
}

class GitHubConfiguration {
    [string]$DomainFQDN
    [string]$HostName = 'githubenterpriselocal.{DomainFQDN}'
    [string]$LicenseFilePath
    [TlsConfiguration]$Tls = [TlsConfiguration]::new()
    [SshConfiguration]$Ssh = [SshConfiguration]::new()
    [Nullable[bool]]$AllowBootstrapHttpFallbackOverride
    [Nullable[int]]$BootstrapInitializationTimeoutMinutesOverride
    [Nullable[int]]$ApplianceApplyTimeoutMinutesOverride

    GitHubConfiguration() {
        $this.AllowBootstrapHttpFallbackOverride = $false
        $this.BootstrapInitializationTimeoutMinutesOverride = 20
        $this.ApplianceApplyTimeoutMinutesOverride = 120
    }

    [void] ResolveDependentDefaults([bool]$requireSsh, [bool]$requireHostName) {
        if ($requireSsh) { $this.Ssh.ResolveDependentDefaults() }
        if ($requireHostName -and $this.HostName -match '\{DomainFQDN\}') {
            if ([string]::IsNullOrWhiteSpace($this.DomainFQDN)) {
                Import-Module ActiveDirectory -ErrorAction Stop | Out-Null
                $domain = Get-ADDomain -ErrorAction Stop
                if ($null -eq $domain -or [string]::IsNullOrWhiteSpace($domain.DNSRoot)) {
                    throw 'GitHub domain discovery requires a nonempty Active Directory DNSRoot.'
                }
                $this.DomainFQDN = $domain.DNSRoot
            }
            $this.ResolveHostName()
        }
    }

    [void] NormalizePaths([bool]$requireTls, [bool]$requireSsh) {
        if ($requireTls) { $this.Tls.NormalizePaths() }
        if ($requireSsh) { $this.Ssh.NormalizePaths() }
    }

    [void] ResolveHostName() {
        if ($this.HostName -match '\{DomainFQDN\}') {
            if ([string]::IsNullOrWhiteSpace($this.DomainFQDN)) {
                throw 'GitHub.DomainFQDN is required to resolve the GitHub.HostName placeholder.'
            }
            if ([Uri]::CheckHostName($this.DomainFQDN) -ne [UriHostNameType]::Dns -or
                -not $this.DomainFQDN.Contains('.') -or
                -not (Test-GhesHostNameOrIPv4Address -Value $this.DomainFQDN)) {
                throw 'Configuration.GitHub.DomainFQDN must be a fully qualified DNS name when resolving the GitHub.HostName placeholder.'
            }
            $this.HostName = $this.HostName.Replace('{DomainFQDN}', $this.DomainFQDN)
        }
    }

    [void] Validate([bool]$requireApplianceSettings) {
        if ([string]::IsNullOrWhiteSpace($this.HostName)) {
            throw 'Configuration.GitHub.HostName is required.'
        }
        if ($this.HostName -match '\{DomainFQDN\}') {
            throw 'Resolve GitHub.HostName before prerequisite setup.'
        }
        if (-not (Test-GhesHostNameOrIPv4Address -Value $this.HostName)) {
            throw 'Configuration.GitHub.HostName must be a valid hostname or IPv4 address without a scheme, port, path or whitespace.'
        }
        if (-not $requireApplianceSettings) { return }
        if ($null -ne $this.ApplianceApplyTimeoutMinutesOverride -and
            ($this.ApplianceApplyTimeoutMinutesOverride -lt 1 -or $this.ApplianceApplyTimeoutMinutesOverride -gt 1440)) {
            throw 'Configuration.GitHub.ApplianceApplyTimeoutMinutesOverride must be between 1 and 1440.'
        }
        foreach ($name in @('Tls', 'Ssh')) {
            if ($null -eq $this.$name) { throw "Configuration.GitHub.$name section is required." }
        }
        $this.Tls.Validate()
        $this.Ssh.Validate($false)
        if ([string]::IsNullOrWhiteSpace($this.LicenseFilePath)) {
            throw 'Configuration.GitHub.LicenseFilePath is required.'
        }
        if ($null -ne $this.BootstrapInitializationTimeoutMinutesOverride -and
            ($this.BootstrapInitializationTimeoutMinutesOverride -lt 1 -or $this.BootstrapInitializationTimeoutMinutesOverride -gt 1440)) {
            throw 'Configuration.GitHub.BootstrapInitializationTimeoutMinutesOverride must be an integer between 1 and 1440.'
        }
    }
}

Export-ModuleMember -Function @()
