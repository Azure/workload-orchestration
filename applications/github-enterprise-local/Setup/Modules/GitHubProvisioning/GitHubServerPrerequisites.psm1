using module '..\Configuration\Configuration.psm1'
using module '..\..\Logging.psm1'
using module '.\TlsProvisioning.psm1'
using module '.\SshProvisioning.psm1'
using module '.\ArtifactProvisioning.psm1'

Set-StrictMode -Version Latest

function Initialize-GitHubEnterpriseLocalPrerequisites {
    <#
    .SYNOPSIS
        Prepares DNS, AD, TLS and SSH prerequisites.
    .DESCRIPTION
        Validates and executes selected steps without saving configuration.
        Dependent defaults for selected steps must be resolved before validation; validation never performs discovery.
        Unset DNS overrides use a discovered server and zone during DNS setup without modifying configuration.
        Read and resolve configuration before calling. Existing AD passwords are unchanged.
        Read-GHESConfiguration fills defaults and optionally discovers test-environment settings.
    .PARAMETER Configuration
        Prepared configuration; save resolved settings before calling.
    .PARAMETER GHESAdminCredential
        Required whenever AD provisioning is selected.
    .PARAMETER DomainCredential
        AD identity; DNS fallback unless DnsCredential is supplied.
    .PARAMETER DnsCredential
        DNS-only identity; cannot be used with SkipDnsInitialization.
    .PARAMETER SkipDnsInitialization
        Skips DNS provisioning and validation.
    .PARAMETER SkipADInitialization
        Skips AD provisioning and validation.
    .PARAMETER SkipTlsInitialization
        Skips TLS preparation and validation.
    .PARAMETER SkipSshInitialization
        Skips SSH preparation and validation.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNull()]
        [Configuration]$Configuration,

        [pscredential]$GHESAdminCredential,
        [pscredential]$DomainCredential,
        [pscredential]$DnsCredential,

        [switch]$SkipDnsInitialization,
        [switch]$SkipADInitialization,
        [switch]$SkipTlsInitialization,
        [switch]$SkipSshInitialization
    )

    $runDns = -not $SkipDnsInitialization
    $runAd = -not $SkipADInitialization
    $runTls = -not $SkipTlsInitialization
    $runSsh = -not $SkipSshInitialization
    $Configuration.ValidatePrerequisites($runDns, $runAd, $runTls, $runSsh)

    if ($runAd -and $null -eq $GHESAdminCredential) {
        throw '-GHESAdminCredential is required when Active Directory provisioning is selected.'
    }
    if (-not $runDns -and $null -ne $DnsCredential) {
        throw '-DnsCredential cannot be used when DNS is skipped by -SkipDnsInitialization.'
    }

    Initialize-GhesLogging -LogFilePath $Configuration.LogFilePath | Out-Null
    Write-AzLog "Session log file: $(Get-GhesLogFilePath)"
    Write-AzLog "Prerequisite selection: DNS=$runDns, AD=$runAd, TLS=$runTls, SSH=$runSsh."

    $discoverDnsTarget = $runDns -and [string]::IsNullOrWhiteSpace($Configuration.Dns.ServerOverride)
    # Load selected dependencies, including default DNS discovery, before making changes.
    if ($runAd -or $discoverDnsTarget) { Import-Module ActiveDirectory -ErrorAction Stop | Out-Null }
    if ($runDns) { Import-Module DnsServer -ErrorAction Stop | Out-Null }

    if ($runDns) {
        $dnsServer = $Configuration.Dns.ServerOverride
        $dnsZone = $Configuration.Dns.ZoneOverride
        if ($discoverDnsTarget) {
            $dc = Get-ADDomainController -Discover -ErrorAction Stop
            if ($null -eq $dc -or [string]::IsNullOrWhiteSpace($dc.HostName) -or
                [string]::IsNullOrWhiteSpace($dc.Domain)) {
                throw 'DNS discovery requires nonempty domain-controller HostName and Domain.'
            }
            $dnsServer = $dc.HostName
            $dnsZone = $dc.Domain
        }
        $dnsParameters = @{
            GitHubHostName = $Configuration.GitHub.HostName
            StartingIpAddress = $Configuration.Resources.LogicalNetwork.StartingIpAddress
            DnsServer = $dnsServer
            DnsZone = $dnsZone
            DnsCredential = $(if ($null -ne $DnsCredential) { $DnsCredential } else { $DomainCredential })
            GitHubHostLabel = $Configuration.Dns.GetHostLabel($Configuration.GitHub.HostName, $dnsZone)
        }
        Initialize-GhesDnsRecord @dnsParameters
    }
    else { Write-AzLog 'Skipping DNS prerequisite setup.' }

    if ($runAd) {
        $adCommonParams = @{}
        if (-not [string]::IsNullOrWhiteSpace($Configuration.ActiveDirectory.DomainControllerOverride)) {
            $adCommonParams.Server = $Configuration.ActiveDirectory.DomainControllerOverride
        }
        if ($null -ne $DomainCredential) { $adCommonParams.Credential = $DomainCredential }
        $adParameters = @{
            AdCommonParams = $adCommonParams
            UsersGroup = $Configuration.ActiveDirectory.UsersGroup
            AdminsGroup = $Configuration.ActiveDirectory.AdminsGroup
            GHESAdminCredential = $GHESAdminCredential
        }
        Initialize-GhesDirectoryObjects @adParameters
    }
    else { Write-AzLog 'Skipping AD prerequisite setup.' }

    if ($runTls) {
        Write-AzLog 'Preparing TLS prerequisite material; the provider selects generation or reuse.'
        $tls = $Configuration.GitHub.Tls
        $tlsParameters = @{
            LocalCertificatePemPath = $tls.CertificatePemPathOverride
            LocalPrivateKeyPemPath = $tls.PrivateKeyPemPathOverride
            LocalRootCaPemPath = $tls.RootCaPemPathOverride
            RemoteHost = $Configuration.Resources.LogicalNetwork.StartingIpAddress
            CertificateFQDN = $Configuration.GitHub.HostName
        }
        New-GhesTlsMaterial @tlsParameters -ErrorAction Stop
    }
    else { Write-AzLog 'Skipping TLS prerequisite setup.' }

    if ($runSsh) {
        Write-AzLog 'Preparing SSH prerequisite key pair; the provider selects generation or reuse.'
        $ssh = $Configuration.GitHub.Ssh
        $sshKeyOptions = @{}
        if (-not [string]::IsNullOrWhiteSpace($ssh.KeyTypeOverride)) {
            $sshKeyOptions.KeyType = $ssh.KeyTypeOverride
        }
        New-GhesSshKeyPair -KeyName $ssh.KeyName -PrivateKeyPath $ssh.PrivateKeyPathOverride `
            -PublicKeyPath $ssh.PublicKeyPathOverride @sshKeyOptions -ErrorAction Stop
    }
    else { Write-AzLog 'Skipping SSH prerequisite setup.' }

    Write-AzLog 'Selected prerequisite work completed; appliance deployment/readiness was not checked.'
}

function Initialize-GhesDnsRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$GitHubHostName,

        [Parameter(Mandatory = $true)]
        [string]$StartingIpAddress,

        [string]$DnsServer,
        [string]$DnsZone,
        [pscredential]$DnsCredential,
        [string]$GitHubHostLabel
    )

    $dnsSession = $null
    $dnsError = $null
    try {
        $dnsTargetParams = @{}
        if ($null -ne $DnsCredential) {
            $dnsSession = New-CimSession -ComputerName $DnsServer -Credential $DnsCredential -ErrorAction Stop
            $dnsTargetParams.CimSession = $dnsSession
        }
        else {
            $dnsTargetParams.ComputerName = $DnsServer
        }

        Write-AzLog "Verifying DNS zone '$DnsZone' on '$DnsServer'." -Level DEBUG
        $zone = Get-DnsServerZone @dnsTargetParams -Name $DnsZone -ErrorAction Stop
        if (-not $zone) {
            throw "DNS zone '$DnsZone' was not found on '$DnsServer'."
        }

        Write-AzLog "Processing DNS entry for $GitHubHostName with IP $StartingIpAddress." -Level DEBUG
        $hostRecords = @()
        try {
            $hostRecords = @(Get-DnsServerResourceRecord `
                @dnsTargetParams `
                -ZoneName $DnsZone `
                -Name $GitHubHostLabel `
                -Node `
                -ErrorAction Stop)
        }
        catch [Microsoft.Management.Infrastructure.CimException] {
            # DNS_ERROR_NAME_DOES_NOT_EXIST; other lookup failures must not permit creation.
            if ($_.FullyQualifiedErrorId -ne 'WIN32 9714,Get-DnsServerResourceRecord') {
                throw
            }
        }

        if ($hostRecords.Count -eq 0) {
            Write-AzLog "DNS record for $GitHubHostName not found. Creating DNS record."
            Add-DnsServerResourceRecordA `
                @dnsTargetParams `
                -ZoneName $DnsZone `
                -Name $gitHubHostLabel `
                -IPv4Address $StartingIpAddress `
                -ErrorAction Stop
        }
        else {
            $aRecords = @($hostRecords | Where-Object RecordType -eq 'A')
            $cnameRecords = @($hostRecords | Where-Object RecordType -eq 'CNAME')
            if ($aRecords.Count -ne 1 -or $cnameRecords.Count -gt 0 -or
                [string]$aRecords[0].RecordData.IPv4Address -ne $StartingIpAddress) {
                $recordSummary = ($hostRecords | ForEach-Object {
                    if ($_.RecordType -eq 'A') { "A $($_.RecordData.IPv4Address)" }
                    else { [string]$_.RecordType }
                }) -join ', '
                throw "Conflicting DNS records for '$GitHubHostName' on '$DnsServer': $recordSummary. Expected exactly one A record for '$StartingIpAddress' and no CNAME. Existing records were not changed."
            }
            Write-AzLog "DNS record for $GitHubHostName already exists with the desired A address $StartingIpAddress."
        }
    }
    catch {
        $dnsError = $_
        throw
    }
    finally {
        if ($null -ne $dnsSession) {
            try {
                Remove-CimSession -CimSession $dnsSession -ErrorAction Stop
            }
            catch {
                if ($null -ne $dnsError) {
                    $dnsError.Exception.Data['GhesDnsSessionCleanupError'] = $_.Exception
                    throw $dnsError
                }
                throw
            }
        }
    }
}

function Initialize-GhesDirectoryObjects {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [hashtable]$AdCommonParams,

        [Parameter(Mandatory = $true)]
        [string]$UsersGroup,

        [Parameter(Mandatory = $true)]
        [string]$AdminsGroup,

        [Parameter(Mandatory = $true)]
        [pscredential]$GHESAdminCredential
    )

    Write-AzLog "Configuring Active Directory groups and users."

    foreach ($group in @(
        @{ Name = $UsersGroup; Label = 'Users' }
        @{ Name = $AdminsGroup; Label = 'Administrators' }
    )) {
        Write-AzLog "Checking GitHub $($group.Label) group." -Level DEBUG
        $groupName = $group.Name
        $existingGroup = Get-ADGroup -Filter { SamAccountName -eq $groupName } @adCommonParams -ErrorAction Stop
        if (-not $existingGroup) {
            Write-AzLog "Creating GitHub $($group.Label) group $($group.Name)."
            New-ADGroup `
                @adCommonParams `
                -Name $group.Name `
                -SamAccountName $group.Name `
                -GroupScope Global `
                -Description "GitHub Enterprise Local $($group.Label)" `
                -ErrorAction Stop
        }
        else { Write-AzLog "Reusing existing GitHub $($group.Label) group '$($group.Name)'." }
    }

    Write-AzLog 'Checking Administrators-to-Users group membership.' -Level DEBUG
    $existingAdminsMember = Get-ADGroupMember -Identity $UsersGroup @adCommonParams -ErrorAction Stop | Where-Object SamAccountName -eq $AdminsGroup
    if ($null -eq $existingAdminsMember) {
        Write-AzLog "Adding GitHub Enterprise Local Administrators group $AdminsGroup to GitHub Enterprise Local Users group $UsersGroup."
        Add-ADGroupMember `
            @adCommonParams `
            -Identity $UsersGroup `
            -Members $AdminsGroup `
            -ErrorAction Stop
    }

    Write-AzLog 'Checking GitHub admin AD user.' -Level DEBUG
    $githubAdAdmin = $GHESAdminCredential.UserName
    $githubAdAdminPassword = $GHESAdminCredential.Password
    $adminUser = Get-ADUser -Filter { SamAccountName -eq $githubAdAdmin } @adCommonParams -ErrorAction Stop
    if (-not $adminUser) {
        Write-AzLog "Creating GitHub admin user $githubAdAdmin."
        New-ADUser `
            @adCommonParams `
            -Name $githubAdAdmin `
            -SamAccountName $githubAdAdmin `
            -AccountPassword $githubAdAdminPassword `
            -Enabled $true `
            -ErrorAction Stop
    }
    else { Write-AzLog 'Reusing existing GitHub admin AD user; its password was not changed.' }

    Write-AzLog 'Checking admin user group membership.' -Level DEBUG
    $existingAdminUserMember = Get-ADGroupMember -Identity $AdminsGroup @adCommonParams -ErrorAction Stop | Where-Object SamAccountName -eq $githubAdAdmin
    if ($null -eq $existingAdminUserMember) {
        Write-AzLog "Adding GitHub Enterprise Local admin AD user $githubAdAdmin to GitHub Enterprise Local Administrators group $AdminsGroup."
        Add-ADGroupMember `
            @adCommonParams `
            -Identity $AdminsGroup `
            -Members $githubAdAdmin `
            -ErrorAction Stop
    }
}

Export-ModuleMember -Function Initialize-GitHubEnterpriseLocalPrerequisites
