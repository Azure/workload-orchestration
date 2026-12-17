using module '.\Classes\ResourceConfiguration.psm1'
using module '.\Classes\LogicalNetworkConfiguration.psm1'
using module '.\ConfigurationUtilities.psm1'
using module '..\..\Logging.psm1'

function Resolve-GhesTestEnvironmentConfiguration {
    [CmdletBinding()]
    [OutputType('Configuration')]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNull()]
        [object]$Configuration,
        [string]$PathToDvmConfiguration
    )

    if (-not [string]::IsNullOrWhiteSpace($PathToDvmConfiguration)) {
        Write-AzLog "Resolve-GhesTestEnvironmentConfiguration: starting discovery using DVM configuration '$PathToDvmConfiguration'."
    } else {
        Write-AzLog 'Resolve-GhesTestEnvironmentConfiguration: starting discovery.'
    }

    $deploymentData = Get-GhesDvmDeploymentData -PathToDvmConfiguration $PathToDvmConfiguration
    $nodes = @(Get-GHESObjectProperty -Object $deploymentData -PropertyName 'PhysicalNodes' |
        Where-Object { $null -ne $_ })
    $primaryNode = if ($nodes.Count -gt 0) {
        [string](Get-GHESObjectProperty -Object $nodes[0] -PropertyName 'Name')
    } else { '' }

    $domain = [string](Get-GHESObjectProperty -Object $deploymentData -PropertyName 'DomainFQDN')
    if ([Uri]::CheckHostName($domain) -eq [UriHostNameType]::Dns -and $domain.Contains('.')) {
        $configuration.GitHub.DomainFQDN = $domain
    }

    Resolve-GhesResourceConfiguration -Configuration $configuration.Resources -PrimaryNode $primaryNode
    Resolve-GhesLogicalNetworkConfiguration -Configuration $configuration.Resources.LogicalNetwork `
        -DeploymentData $deploymentData -PrimaryNode $primaryNode

    return $configuration
}

function Get-GhesDvmDeploymentData {
    <#
    .SYNOPSIS
    Loads optional DVM deployment data for environment discovery.
    .DESCRIPTION
    Reads the first scale unit from the supplied file or an unambiguous discovered file.
    .PARAMETER PathToDvmConfiguration
    Optional literal DVM file; otherwise a single C:\*-Full.json file is used.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$PathToDvmConfiguration
    )
    if (-not [string]::IsNullOrWhiteSpace($PathToDvmConfiguration)) {
        if (-not (Test-Path -LiteralPath $PathToDvmConfiguration -PathType Leaf -ErrorAction Stop)) {
            throw "Explicit DVM configuration file was not found: '$PathToDvmConfiguration'."
        }
        $dvmPath = $PathToDvmConfiguration
    }
    else {
        $autoDvmFiles = @(Get-ChildItem -LiteralPath 'C:\' -Filter '*-Full.json' -File -ErrorAction Stop)
        if ($autoDvmFiles.Count -eq 0) { return }
        if ($autoDvmFiles.Count -gt 1) {
            throw "Multiple DVM configuration files were found. Specify -PathToDvmConfiguration explicitly: $($autoDvmFiles.FullName -join ', ')"
        }
        $dvmPath = $autoDvmFiles[0].FullName
    }

    $dvmContent = Get-Content -LiteralPath $dvmPath -Raw -ErrorAction Stop
    $dvmObject = $dvmContent | ConvertFrom-Json -ErrorAction Stop
    $scaleUnits = @(Get-GHESObjectProperty -Object $dvmObject -PropertyName 'ScaleUnits' |
        Where-Object { $null -ne $_ })
    if ($scaleUnits.Count -gt 0) {
        return Get-GHESObjectProperty -Object $scaleUnits[0] -PropertyName 'DeploymentData'
    }
}

function Resolve-GhesIpAddressRange {
    <#
    .SYNOPSIS
    Resolves the pool ending address and derives the starting address.
    .DESCRIPTION
    Full discovery prefers the DVM pool end and updates both addresses.
    .PARAMETER Configuration
    Logical-network configuration whose IP addresses are updated.
    .PARAMETER DeploymentData
    Optional DVM data containing the first infrastructure network and IP pool.
    .PARAMETER PreserveExistingAddresses
    Skips discovery when a starting address is already configured. Otherwise,
    prefers the configured pool end and records both resolved addresses.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [LogicalNetworkConfiguration]$Configuration,
        [object]$DeploymentData,
        [switch]$PreserveExistingAddresses
    )

    if ($PreserveExistingAddresses -and -not [string]::IsNullOrWhiteSpace($Configuration.StartingIpAddress)) { return }
    $endingAddress = $Configuration.EndingIpAddress
    if (-not $PreserveExistingAddresses -or [string]::IsNullOrWhiteSpace($endingAddress)) {
        $networks = @(Get-GHESObjectProperty -Object $DeploymentData -PropertyName 'InfrastructureNetwork' |
            Where-Object { $null -ne $_ })
        if ($networks.Count -gt 0) {
            $pools = @(Get-GHESObjectProperty -Object $networks[0] -PropertyName 'IpPools' |
                Where-Object { $null -ne $_ })
            if ($pools.Count -gt 0) {
                foreach ($name in @('EndingAddress', 'EndingIpAddress', 'EndIpAddress')) {
                    $discoveredEndingAddress = Get-GHESObjectProperty -Object $pools[0] -PropertyName $name
                    if (-not [string]::IsNullOrWhiteSpace($discoveredEndingAddress)) {
                        $endingAddress = $discoveredEndingAddress
                        $Configuration.EndingIpAddress = $endingAddress
                        break
                    }
                }
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($endingAddress)) { return }

    $null = Test-GHESIPv4Address -Value $endingAddress -PropertyPath 'Configuration.Resources.LogicalNetwork.EndingIpAddress'
    $Configuration.StartingIpAddress = [LogicalNetworkConfiguration]::GetOffsetIPv4Address($endingAddress, -8).ToString()
    Write-AzLog "Derived StartingIpAddress '$($Configuration.StartingIpAddress)' from EndingIpAddress '$endingAddress' using offset -8." -Level Debug
}

function Resolve-GhesResourceConfiguration {
    [CmdletBinding()]
    param(
        [ResourceConfiguration]$Configuration,
        [string]$primaryNode
    )

    $context = $null
    if (Get-Command Get-AzContext -ErrorAction SilentlyContinue) {
        $context = Get-AzContext -ErrorAction Stop
        if ($context -and $context.Subscription -and $context.Subscription.Id) {
            $Configuration.SubscriptionId = $context.Subscription.Id
            Write-AzLog "Discovered SubscriptionId from Az context: $($Configuration.SubscriptionId)"
        }
        else {
            Write-AzLog 'Get-AzContext returned no subscription; SubscriptionId remains unset.' -Level Warning
        }
    }
    else {
        Write-AzLog 'Get-AzContext command not available; cannot resolve SubscriptionId from Az session.' -Level Warning
    }

    try {
        $hciInfo = Invoke-Command -ComputerName $primaryNode -ScriptBlock { Get-AzureStackHCI } | Select-Object -First 1
        if ($null -ne $hciInfo) {
            if ($hciInfo.AzureResourceUri) {
                $segments = $hciInfo.AzureResourceUri -split '/'
                if ($segments.Length -gt 2) {
                    $Configuration.SubscriptionId = $segments[2]
                }
                if ($segments.Length -gt 4) {
                    $Configuration.ResourceGroupName = $segments[4]
                }
            }

            if ($hciInfo.Region) {
                $Configuration.Location = $hciInfo.Region
            }
        }
    }
    catch {
        Write-AzLog "Resource node discovery fallback failed: $($_.Exception.Message)" -Level Warning
    }

    $restoreContext = $false
    $discoveryError = $null
    try {
        Write-AzLog 'Azure resource discovery: starting.'
        Write-AzLog ("Azure resource discovery state: SubscriptionId='{0}', ResourceGroupName='{1}', Location='{2}', ExtendedLocation='{3}'" -f `
            $Configuration.SubscriptionId, `
            $Configuration.ResourceGroupName, `
            $Configuration.Location, `
            $Configuration.CustomLocationId)

        if ($context -and $context.Subscription) {
            Write-AzLog ("Current Az context subscription: {0} ({1})" -f $context.Subscription.Id, $context.Subscription.Name)
        }
        else {
            Write-AzLog 'No active Az context detected (Get-AzContext returned null).' -Level Warning
        }

        $canQueryGroup = -not [string]::IsNullOrWhiteSpace($Configuration.ResourceGroupName) -and
            (Get-Command Get-AzResourceGroup -ErrorAction SilentlyContinue)
        $canQueryLocations = -not [string]::IsNullOrWhiteSpace($Configuration.ResourceGroupName) -and
            (Get-Command Get-AzResource -ErrorAction SilentlyContinue)
        if ($canQueryGroup -or $canQueryLocations) {
            if (-not $context -or -not $context.Subscription -or [string]::IsNullOrWhiteSpace($context.Subscription.Id)) {
                throw 'Azure resource discovery requires a known caller Az context with a subscription; no resource lookup was attempted.'
            }
            if ($context.Subscription.Id -ne $Configuration.SubscriptionId) {
                $setContextCommand = Get-Command Set-AzContext -ErrorAction SilentlyContinue
                if (-not $setContextCommand -or -not $setContextCommand.Parameters.ContainsKey('Context') -or
                    -not $setContextCommand.Parameters.ContainsKey('Scope')) {
                    throw 'Azure discovery requires Set-AzContext with Context and Scope support to switch and restore the caller context.'
                }
                Write-AzLog ("Az context subscription '{0}' differs from discovered SubscriptionId '{1}'; switching for resource discovery." -f `
                    $context.Subscription.Id, $Configuration.SubscriptionId)
                $restoreContext = $true
                Set-AzContext -Subscription $Configuration.SubscriptionId -Scope Process -ErrorAction Stop | Out-Null
            }
        }

        if ($canQueryGroup) {
            Write-AzLog "Resolving Location from resource group '$($Configuration.ResourceGroupName)'."
            $resourceGroup = Get-AzResourceGroup -Name $Configuration.ResourceGroupName -ErrorAction Stop
            if ($resourceGroup -and $resourceGroup.Location) {
                $Configuration.Location = $resourceGroup.Location
                Write-AzLog "Discovered Location: $($Configuration.Location)"
            }
            else {
                Write-AzLog "Get-AzResourceGroup returned no result for '$($Configuration.ResourceGroupName)'." -Level Warning
            }
        }

        if ([string]::IsNullOrWhiteSpace($Configuration.ResourceGroupName)) {
            Write-AzLog 'Cannot resolve ExtendedLocation: ResourceGroupName is empty.' -Level Warning
        }
        elseif (-not $canQueryLocations) {
            Write-AzLog 'Cannot resolve ExtendedLocation: Get-AzResource command is not available (Az.Resources not loaded).' -Level Warning
        }
        else {
            Write-AzLog ("Querying custom locations: Get-AzResource -ResourceType 'Microsoft.ExtendedLocation/customLocations' -ResourceGroupName '{0}'" -f `
                $Configuration.ResourceGroupName) -Level Debug

            $customLocations = @(Get-AzResource `
                -ResourceType 'Microsoft.ExtendedLocation/customLocations' `
                -ResourceGroupName $Configuration.ResourceGroupName `
                -ErrorAction Stop)

            Write-AzLog ("Get-AzResource returned {0} custom location(s) in resource group '{1}'." -f `
                $customLocations.Count, $Configuration.ResourceGroupName)

            foreach ($cl in $customLocations) {
                Write-AzLog ("  candidate custom location: Name='{0}', ResourceId='{1}'" -f $cl.Name, $cl.ResourceId) -Level Debug
            }

            $customLocation = $customLocations | Select-Object -First 1
            if ($customLocation) {
                $Configuration.CustomLocationId = $customLocation.ResourceId
                Write-AzLog "Discovered ExtendedLocation: $($Configuration.CustomLocationId)"
            }
            else {
                Write-AzLog "No custom locations found in resource group '$($Configuration.ResourceGroupName)'. Verify the current Az context subscription matches the cluster's subscription, or set Resources.CustomLocationId explicitly in config.json." -Level Warning
            }
        }
    }
    catch {
        $discoveryError = $_
        throw
    }
    finally {
        if ($restoreContext) {
            try {
                Set-AzContext -Context $context -Scope Process -ErrorAction Stop | Out-Null
            }
            catch {
                $restoreError = $_
                $message = "Failed restoring caller Az context for subscription '$($context.Subscription.Id)': $($restoreError.Exception.Message)"
                if ($null -ne $discoveryError) {
                    $discoveryError.Exception.Data['GhesAzContextRestoreError'] = $restoreError.Exception
                    try { Write-Warning $message }
                    finally { throw $discoveryError }
                }
                throw [InvalidOperationException]::new($message, $restoreError.Exception)
            }
        }
    }
}

function Resolve-GhesLogicalNetworkConfiguration {
    [CmdletBinding()]
    param(
        [LogicalNetworkConfiguration]$Configuration,
        [object]$deploymentData,
        [string]$primaryNode
    )

    $networks = @(Get-GHESObjectProperty -Object $deploymentData -PropertyName 'InfrastructureNetwork' |
        Where-Object { $null -ne $_ })
    if ($networks.Count -gt 0) {
        $networkInfo = $networks[0]
        $discoveredGateway = Get-GHESObjectProperty -Object $networkInfo -PropertyName 'Gateway'
        if ($discoveredGateway) { $Configuration.Gateway = $discoveredGateway }
        $subnets = @(Get-GHESObjectProperty -Object $networkInfo -PropertyName 'Subnet' |
            Where-Object { $null -ne $_ })
        if ($subnets.Count -gt 0) { $Configuration.IpAddressPrefix = $subnets[0] }
        $dns = @(Get-GHESObjectProperty -Object $networkInfo -PropertyName 'DNSServers' |
            Where-Object { $null -ne $_ })
        if ($dns.Count -gt 0) { $Configuration.DnsServers = $dns }
    }

    try {
        Resolve-GhesIpAddressRange -Configuration $Configuration -DeploymentData $deploymentData
    }
    catch {
        Write-AzLog "StartingIpAddress calculation failed: $($_.Exception.Message)" -Level Warning
    }

    try {
        $vmSwitches = @(Invoke-Command -ComputerName $primaryNode -ScriptBlock {
            Get-VMSwitch -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        })
        $preferredSwitch = $vmSwitches | Where-Object { $_ -match 'compute' } | Select-Object -First 1
        if (-not $preferredSwitch) {
            $preferredSwitch = $vmSwitches | Select-Object -First 1
        }
        if ($preferredSwitch) {
            $Configuration.VMSwitchName = $preferredSwitch
        }

        $discoveredSwitchName = $Configuration.VMSwitchName
        if (-not [string]::IsNullOrWhiteSpace($discoveredSwitchName)) {
            $hostVnics = Invoke-Command -ComputerName $primaryNode -ScriptBlock {
                Get-VMNetworkAdapter -ManagementOS | Where-Object SwitchName -eq $using:discoveredSwitchName | Select-Object -ExpandProperty Name
            }
            $interfaceAliases = @($hostVnics | ForEach-Object { $_; "vEthernet ($_)" })
            $dnsInfo = Invoke-Command -ComputerName $primaryNode -ScriptBlock {
                Get-DnsClientServerAddress -AddressFamily IPv4
            }
            $discoveredDnsServers = @(
                $dnsInfo |
                    Where-Object { $_.InterfaceAlias -in $interfaceAliases -and $_.ServerAddresses.Count -gt 0 } |
                    Select-Object -ExpandProperty ServerAddresses -Unique
            )
            if ($discoveredDnsServers.Count -gt 0) {
                $Configuration.DnsServers = $discoveredDnsServers
            }
        }

        $mgmtVnic = Invoke-Command -ComputerName $primaryNode -ScriptBlock {
            Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1
        }
        if ($mgmtVnic) {
            $ipv4 = $mgmtVnic.IPv4Address | Where-Object { $_.PrefixLength -gt 0 } | Select-Object -First 1
            if ($ipv4) {
                $Configuration.IpAddressPrefix = "$($ipv4.IPAddress)/$($ipv4.PrefixLength)"
            }
            if ($mgmtVnic.IPv4DefaultGateway) {
                $Configuration.Gateway = $mgmtVnic.IPv4DefaultGateway.NextHop
            }
        }
    }
    catch {
        Write-AzLog "Logical-network node discovery fallback failed: $($_.Exception.Message)" -Level Warning
    }

}

Export-ModuleMember -Function Resolve-GhesTestEnvironmentConfiguration, Get-GhesDvmDeploymentData, Resolve-GhesIpAddressRange, Resolve-GhesResourceConfiguration, Resolve-GhesLogicalNetworkConfiguration
