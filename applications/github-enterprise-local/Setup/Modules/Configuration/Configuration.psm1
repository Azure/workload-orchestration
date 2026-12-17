using module '.\Classes\ResourceConfiguration.psm1'
using module '.\Classes\DirectoryConfiguration.psm1'
using module '.\Classes\GitHubConfiguration.psm1'
using module '.\Classes\LogicalNetworkConfiguration.psm1'
using module '.\ConfigurationUtilities.psm1'
using module '.\ConfigurationDiscovery.psm1'
using module '..\..\Logging.psm1'
using module '..\GitHubProvisioning\ArtifactProvisioning.psm1'

Set-StrictMode -Version Latest

function New-GHESConfiguration {
    <#
    .SYNOPSIS
    Creates a GHES configuration with built-in defaults.
    .DESCRIPTION
    Initializes every nested configuration section and its built-in defaults without reading files or discovering environment settings.
    #>
    [CmdletBinding()]
    [OutputType([Configuration])]
    param()

    return [Configuration]::new()
}

function Read-GHESConfiguration {
    <#
    .SYNOPSIS
    Loads a typed GHES configuration from JSON.
    .DESCRIPTION
    Applies nonblank JSON values over defaults or explicitly requested environment discovery.
    Resolves dependent defaults only for selected stages, without validating stage requirements or saving JSON.
    .PARAMETER PathToConfiguration
    JSON configuration file to read.
    .PARAMETER ResolveConfiguration
    Discovers test-environment resource, network and DVM domain settings before applying JSON, regardless of selected stages.
    .PARAMETER PathToDvmConfiguration
    Optional DVM file used during CI environment discovery.
    .PARAMETER SkipInitialization
    Omits dependent defaults used only by prerequisite initialization.
    .PARAMETER SkipDeployment
    Omits automatic storage selection.
    .PARAMETER SkipApplianceConfiguration
    Omits appliance-only dependent defaults; selected initialization steps still resolve their own values.
    .PARAMETER SkipDnsInitialization
    Omits hostname resolution for DNS initialization; other selected stages may still need the hostname.
    .PARAMETER SkipTlsInitialization
    Omits TLS path normalization unless appliance configuration needs the paths.
    .PARAMETER SkipSshInitialization
    Omits SSH path derivation and normalization unless appliance configuration needs the paths.
    #>
    [CmdletBinding()]
    [OutputType([Configuration])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$PathToConfiguration,

        [switch]$ResolveConfiguration,
        [string]$PathToDvmConfiguration,
        [switch]$SkipInitialization,
        [switch]$SkipDeployment,
        [switch]$SkipApplianceConfiguration,
        [switch]$SkipDnsInitialization,
        [switch]$SkipTlsInitialization,
        [switch]$SkipSshInitialization
    )

    $content = Get-Content -LiteralPath $PathToConfiguration -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($content) -or -not $content.TrimStart().StartsWith('{')) {
        throw 'Configuration JSON must contain an object of configuration sections.'
    }
    $customerConfiguration = $content | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $customerConfiguration -or $customerConfiguration.GetType() -ne [System.Management.Automation.PSCustomObject]) {
        throw 'Configuration JSON must contain an object of configuration sections.'
    }

    $configuration = New-GHESConfiguration
    if ($ResolveConfiguration) {
        $configuration = Resolve-GhesTestEnvironmentConfiguration -Configuration $configuration -PathToDvmConfiguration $PathToDvmConfiguration
    }

    Merge-GHESConfigurationObject -Source $customerConfiguration -Target $configuration -ConfigurationPath 'Configuration'
    $requireDeployment = -not $SkipDeployment
    $requireDns = -not $SkipInitialization -and -not $SkipDnsInitialization
    $requireTls = (-not $SkipInitialization -and -not $SkipTlsInitialization) -or -not $SkipApplianceConfiguration
    $requireSsh = (-not $SkipInitialization -and -not $SkipSshInitialization) -or -not $SkipApplianceConfiguration
    $requireHostName = $requireDns -or $requireTls -or -not $SkipApplianceConfiguration
    $requireLogging = -not $SkipInitialization -or -not $SkipDeployment -or -not $SkipApplianceConfiguration
    $configuration.ResolveDependentDefaults($requireDeployment, $requireTls, $requireSsh, $requireHostName, $requireLogging)
    return $configuration
}

function Out-GHESConfiguration {
    <#
    .SYNOPSIS
    Saves a GHES configuration as JSON.
    .DESCRIPTION
    Serializes the configuration as UTF-8 with a BOM, stages beside the destination, then replaces it.
    .PARAMETER Configuration
    Configuration to serialize.
    .PARAMETER OutFilePath
    Destination JSON file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [Configuration]$Configuration,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$OutFilePath
    )

    $json = $Configuration | ConvertTo-Json -Depth 10 -ErrorAction Stop
    $encoding = [Text.UTF8Encoding]::new($true)
    $provider = $null
    $drive = $null
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFilePath, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw 'Configuration destination must be a filesystem path.' }
    $stagingPath = Join-Path (Split-Path -Path $destination -Parent) ('.ghes-configuration-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $saveError = $null
    try {
        [IO.File]::WriteAllText($stagingPath, $json + [Environment]::NewLine, $encoding)
        if (Test-Path -LiteralPath $destination -ErrorAction Stop) {
            # PS5.1 binds $null as an empty backup filename without NullString.
            [IO.File]::Replace($stagingPath, $destination, [NullString]::Value)
        }
        else {
            [IO.File]::Move($stagingPath, $destination)
        }
    }
    catch {
        $saveError = $_
        throw
    }
    finally {
        try {
            if (Test-Path -LiteralPath $stagingPath -ErrorAction Stop) {
                Remove-Item -LiteralPath $stagingPath -ErrorAction Stop
            }
        }
        catch {
            if ($null -ne $saveError) {
                $saveError.Exception.Data['GhesConfigurationStagingCleanupError'] = $_.Exception
                try { Write-Warning "Configuration staging cleanup failed: $($_.Exception.Message)" }
                finally { throw $saveError }
            }
            throw
        }
    }
}

function Merge-GHESConfigurationObject {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Source,

        [Parameter(Mandatory = $true)]
        [object]$Target,

        [Parameter(Mandatory = $true)]
        [string]$ConfigurationPath
    )

    foreach ($property in $Source.PSObject.Properties) {
        $targetProperty = $Target.PSObject.Properties[$property.Name]
        if ($null -eq $targetProperty) {
            if ($ConfigurationPath -eq 'Configuration') {
                if ($property.Name -eq 'Timing') {
                    throw 'The Timing configuration section is no longer supported. Move ArcDeploymentTimeoutMinutesOverride to Resources, ApplianceApplyTimeoutMinutesOverride to GitHub, and CheckIntervalSecondsOverride to the configuration root.'
                }
                throw "Unknown configuration section '$($property.Name)'. Use the current config_template.json schema."
            }
            throw "Unknown configuration property '$ConfigurationPath.$($property.Name)'. Use the current config_template.json schema."
        }
        $propertyName = $targetProperty.Name
        $propertyPath = "$ConfigurationPath.$propertyName"
        $propertyType = $Target.GetType().GetProperty($propertyName).PropertyType
        $underlyingType = [Nullable]::GetUnderlyingType($propertyType)
        if ($null -ne $underlyingType) {
            $propertyType = $underlyingType
        }
        $value = $property.Value
        if ($propertyType -notin @([string], [bool], [int], [string[]])) {
            if ($null -eq $value -or $value.GetType() -ne [System.Management.Automation.PSCustomObject]) {
                throw "$propertyPath must be an object."
            }
            Merge-GHESConfigurationObject -Source $value -Target $targetProperty.Value -ConfigurationPath $propertyPath
            continue
        }
        if ($null -eq $value -or ($value -is [string] -and [string]::IsNullOrWhiteSpace($value))) {
            continue
        }
        if ($propertyType -eq [string[]] -and $value -is [array] -and $value.Count -eq 0 -and
            $null -ne $targetProperty.Value -and $targetProperty.Value.Count -gt 0) {
            continue
        }
        $validType = switch ($propertyType.Name) {
            'String'  { $value -is [string] }
            'Boolean' { $value -is [bool] }
            'Int32'   { $value -is [int] -or $value -is [long] }
            default  { $value -is [array] -and @($value | Where-Object { $_ -isnot [string] }).Count -eq 0 }
        }
        if (-not $validType) {
            throw "Invalid type for $propertyPath; expected $($propertyType.Name)."
        }
        try {
            $Target.$propertyName = $value
        }
        catch {
            throw "Invalid ${propertyPath}: $($_.Exception.Message)"
        }
    }
}

class Configuration {
    [ResourceConfiguration]$Resources = [ResourceConfiguration]::new()
    [ActiveDirectoryConfiguration]$ActiveDirectory = [ActiveDirectoryConfiguration]::new()
    [DnsConfiguration]$Dns = [DnsConfiguration]::new()
    [GitHubConfiguration]$GitHub = [GitHubConfiguration]::new()
    # PS5.1 serializes initialized properties first; preserve ordering and the null default.
    [string]$LogFilePath = [NullString]::Value
    [Nullable[int]]$CheckIntervalSecondsOverride = 15

    [void] ResolveDependentDefaults([bool]$requireDeployment, [bool]$requireTls,
        [bool]$requireSsh, [bool]$requireHostName, [bool]$requireLogging) {
        if ($requireDeployment) {
            if ($null -eq $this.Resources) { throw 'Configuration.Resources section is required.' }
            $this.Resources.ResolveDependentDefaults()
        }
        if ($requireTls -or $requireSsh -or $requireHostName) {
            if ($null -eq $this.GitHub) { throw 'Configuration.GitHub section is required.' }
            if ($requireTls -and $null -eq $this.GitHub.Tls) { throw 'Configuration.GitHub.Tls section is required.' }
            if ($requireSsh -and $null -eq $this.GitHub.Ssh) { throw 'Configuration.GitHub.Ssh section is required.' }
            $this.GitHub.ResolveDependentDefaults($requireSsh, $requireHostName)
            $this.GitHub.NormalizePaths($requireTls, $requireSsh)
        }
        if ($requireLogging) {
            $this.LogFilePath = Resolve-GhesLogFilePath -LogFilePath $this.LogFilePath
        }
    }

    [void] ValidatePrerequisites([bool]$setupDns, [bool]$setupActiveDirectory, [bool]$setupTls, [bool]$setupSsh) {
        $this.ValidateLogFilePath()
        if ($setupActiveDirectory) {
            if ($null -eq $this.ActiveDirectory) { throw 'Configuration.ActiveDirectory section is required.' }
            $this.ActiveDirectory.Validate($false)
        }
        if ($setupDns -or $setupTls -or $setupSsh) {
            if ($null -eq $this.GitHub) { throw 'Configuration.GitHub section is required.' }
        }
        if ($setupDns -or $setupTls) {
            $this.GitHub.Validate($false)
            if ($null -eq $this.Resources) { throw 'Configuration.Resources section is required.' }
            if ($null -eq $this.Resources.LogicalNetwork) { throw 'Configuration.Resources.LogicalNetwork section is required.' }
            $this.Resources.LogicalNetwork.Validate($false, $true)
        }
        if ($setupDns) {
            if ($null -eq $this.Dns) { throw 'Configuration.Dns section is required.' }
            $this.Dns.Validate()
            if (-not [string]::IsNullOrWhiteSpace($this.Dns.ZoneOverride)) {
                $null = $this.Dns.GetHostLabel($this.GitHub.HostName, $this.Dns.ZoneOverride)
            }
        }
        if ($setupTls) {
            if ($null -eq $this.GitHub.Tls) { throw 'Configuration.GitHub.Tls section is required.' }
            $this.GitHub.Tls.Validate()
        }
        if ($setupSsh) {
            if ($null -eq $this.GitHub.Ssh) { throw 'Configuration.GitHub.Ssh section is required.' }
            $this.GitHub.Ssh.Validate($true)
        }
        $paths = @()
        if ($setupTls) {
            $paths += @($this.GitHub.Tls.CertificatePemPathOverride, $this.GitHub.Tls.PrivateKeyPemPathOverride,
                $this.GitHub.Tls.RootCaPemPathOverride)
        }
        if ($setupSsh) { $paths += @($this.GitHub.Ssh.PrivateKeyPathOverride, $this.GitHub.Ssh.PublicKeyPathOverride) }
        if ($paths.Count -gt 0) { $null = Resolve-GhesArtifactPaths -Paths $paths }
    }

    [void] ValidateDeployment([bool]$useExistingLogicalNetwork, [bool]$useExistingImage) {
        $this.ValidateLogFilePath()
        if ($null -eq $this.Resources) { throw 'Configuration.Resources section is required.' }
        $this.ValidateCheckInterval()
        $this.Resources.Validate($useExistingLogicalNetwork, $useExistingImage)
    }

    [void] ValidateApplianceConfiguration([bool]$skipLdapConfiguration) {
        $this.ValidateLogFilePath()
        foreach ($name in @('Resources', 'GitHub')) {
            if ($null -eq $this.$name) { throw "Configuration.$name section is required." }
        }
        if ($null -eq $this.Resources.LogicalNetwork) { throw 'Configuration.Resources.LogicalNetwork section is required.' }
        $this.Resources.LogicalNetwork.Validate($false, $true)
        $this.ValidateCheckInterval()
        $this.GitHub.Validate($true)
        $null = Resolve-GhesArtifactPaths -Paths @($this.GitHub.Tls.CertificatePemPathOverride,
            $this.GitHub.Tls.PrivateKeyPemPathOverride, $this.GitHub.Tls.RootCaPemPathOverride,
            $this.GitHub.Ssh.PrivateKeyPathOverride, $this.GitHub.Ssh.PublicKeyPathOverride)
        if (-not $skipLdapConfiguration) {
            if ($null -eq $this.ActiveDirectory) { throw 'Configuration.ActiveDirectory section is required.' }
            $this.ActiveDirectory.Validate($true)
        }
    }

    hidden [void] ValidateLogFilePath() {
        if ([string]::IsNullOrWhiteSpace($this.LogFilePath)) {
            throw 'Configuration.LogFilePath is required.'
        }
        try {
            $fullPath = [IO.Path]::GetFullPath($this.LogFilePath)
            $pathRoot = [IO.Path]::GetPathRoot($this.LogFilePath)
            $fileName = [IO.Path]::GetFileName($this.LogFilePath)
            if ([string]::IsNullOrWhiteSpace($fileName) -or $fileName -in @('.', '..') -or
                [string]::IsNullOrWhiteSpace([IO.Path]::GetDirectoryName($fullPath)) -or
                $fileName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
                $this.LogFilePath.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
                throw 'Specify a filesystem file path.'
            }
        }
        catch {
            throw "Invalid Configuration.LogFilePath: $($_.Exception.Message)"
        }
        # Root comparison rejects drive-relative paths on Windows PowerShell 5.1.
        if (-not [IO.Path]::IsPathRooted($this.LogFilePath) -or
            $pathRoot.Replace('\', '/') -ne [IO.Path]::GetPathRoot($fullPath).Replace('\', '/')) {
            throw 'Configuration.LogFilePath must be an absolute file path before initialization, deployment or appliance configuration.'
        }
    }

    hidden [void] ValidateCheckInterval() {
        if ($null -ne $this.CheckIntervalSecondsOverride -and
            ($this.CheckIntervalSecondsOverride -lt 1 -or $this.CheckIntervalSecondsOverride -gt 300)) {
            throw 'Configuration.CheckIntervalSecondsOverride must be between 1 and 300.'
        }
    }

}

Export-ModuleMember -Function New-GHESConfiguration, Read-GHESConfiguration, Out-GHESConfiguration
