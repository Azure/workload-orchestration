using module '..\Configuration\ConfigurationUtilities.psm1'
using module '..\..\Logging.psm1'

<#
Shared live Azure resource reads, storage selection and placement compatibility.
Configuration finalization selects storage; deployment checks placement before creation.
#>

Set-StrictMode -Version Latest

Function Get-NormalizedArmResourceId {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ResourceId
    )

    if ([string]::IsNullOrWhiteSpace($ResourceId)) {
        return $null
    }

    return $ResourceId.Trim().TrimEnd('/').ToLowerInvariant()
}

Function Get-ResourceCustomLocationIds {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Resource
    )

    if ($null -eq $Resource) {
        return @()
    }

    $resourceProperties = Get-GHESObjectProperty -Object $Resource -PropertyName 'Properties'
    $candidateIds = @(
        [string](Get-GHESObjectProperty -Object $Resource -PropertyName 'ExtendedLocationName')
        foreach ($container in @($Resource, $resourceProperties)) {
            $extendedLocation = Get-GHESObjectProperty -Object $container -PropertyName 'ExtendedLocation'
            if ($extendedLocation -is [string]) {
                $extendedLocation
            }
            else {
                [string](Get-GHESObjectProperty -Object $extendedLocation -PropertyName 'Name')
                if ($extendedLocation -is [System.Collections.IDictionary]) {
                    [string](Get-GHESObjectProperty -Object $extendedLocation -PropertyName 'name')
                }
            }
        }
        foreach ($container in @($resourceProperties, $Resource)) {
            [string](Get-GHESObjectProperty -Object $container -PropertyName 'CustomLocationId')
            if ($container -is [System.Collections.IDictionary]) {
                [string](Get-GHESObjectProperty -Object $container -PropertyName 'customLocationId')
            }
        }
    )

    return @($candidateIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
}

function Test-GhesCustomLocationMatch {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Resource,

        [Parameter()]
        [string]$ExpectedCustomLocationId,

        [Parameter()]
        [bool]$AllowUnknown = $false
    )

    if ([string]::IsNullOrWhiteSpace($ExpectedCustomLocationId)) {
        return $true
    }

    $resourceCustomLocationIds = @(Get-ResourceCustomLocationIds -Resource $Resource)
    if ($resourceCustomLocationIds.Count -eq 0) {
        return $AllowUnknown
    }

    $expectedCustomLocationId = Get-NormalizedArmResourceId -ResourceId $ExpectedCustomLocationId
    foreach ($id in $resourceCustomLocationIds) {
        if ((Get-NormalizedArmResourceId -ResourceId $id) -eq $expectedCustomLocationId) {
            return $true
        }
    }

    return $false
}

function Get-GhesPlacementResource {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ResourceId,

        [bool]$Required = $true,
        [bool]$CheckCustomLocation = $true
    )

    $instanceScope = [regex]::Match($ResourceId,
        '(?i)\A/subscriptions/[^\s/?#]+/resourceGroups/(?<Group>[^\s/?#]+)/providers/Microsoft\.HybridCompute/machines/(?<Machine>[^\s/?#]+)/providers/Microsoft\.AzureStackHCI/virtualMachineInstances/default\z')
    try {
        if ($instanceScope.Success) {
            $resource = Get-GhesExactVmInstanceResource -ResourceId $ResourceId
        }
        else {
            $resource = Get-AzResource -ResourceId $ResourceId -ExpandProperties -ErrorAction Stop
        }
    }
    catch {
        # An instance GET can report its missing Arc machine instead of the extension resource.
        if (-not $Required -and ((Test-GhesResourceNotFound -ErrorRecord $_ -ResourceName $ResourceId.Split('/')[-1] `
            -ResourceType ([regex]::Match($ResourceId, '(?i)/providers/([^/]+/[^/]+)/[^/]+$').Groups[1].Value) `
            -ResourceGroupName ([regex]::Match($ResourceId, '(?i)/resourceGroups/([^/]+)').Groups[1].Value)) -or
            ($instanceScope.Success -and (Test-GhesResourceNotFound -ErrorRecord $_ `
                -ResourceName $instanceScope.Groups['Machine'].Value -ResourceType 'Microsoft.HybridCompute/machines' `
                -ResourceGroupName $instanceScope.Groups['Group'].Value)))) {
            Write-AzLog "Compatibility preflight: '$ResourceId' does not exist; checking the configured placement for creation."
            return $null
        }
        throw
    }
    if ($null -eq $resource -and $Required) {
        throw "Compatibility preflight requires resource '$ResourceId', but it was not found."
    }
    if ($null -ne $resource) {
        $actualId = [string](Get-GHESObjectProperty -Object $resource -PropertyName 'ResourceId')
        if ([string]::IsNullOrWhiteSpace($actualId)) { $actualId = [string](Get-GHESObjectProperty -Object $resource -PropertyName 'Id') }
        if ((Get-NormalizedArmResourceId $actualId) -ne (Get-NormalizedArmResourceId $ResourceId)) {
            throw "Compatibility preflight received unexpected resource '$actualId'; requested '$ResourceId'."
        }
    }
    if ($null -ne $resource -and $CheckCustomLocation -and -not $instanceScope.Success -and
        @(Get-ResourceCustomLocationIds -Resource $resource).Count -eq 0) {
        Write-AzLog "Compatibility preflight: reading raw ARM placement metadata for '$ResourceId'."
        $providerMatch = [regex]::Matches($ResourceId, '(?i)/providers/([^/]+)/') | Select-Object -Last 1
        if ($null -eq $providerMatch) {
            throw "Compatibility preflight cannot determine the resource provider for '$ResourceId'."
        }
        $providerNamespace = $providerMatch.Groups[1].Value
        $segments = $ResourceId.Substring($providerMatch.Index + $providerMatch.Length).TrimEnd('/').Split('/')
        $typeSegments = for ($index = 0; $index -lt $segments.Length; $index += 2) { $segments[$index] }
        $resourceType = $typeSegments -join '/'
        $provider = Get-AzResourceProvider -ProviderNamespace $providerNamespace -ErrorAction Stop
        $apiVersion = $provider.ResourceTypes |
            Where-Object { $_.ResourceTypeName -ieq $resourceType } |
            Select-Object -ExpandProperty ApiVersions |
            Where-Object { $_ -notmatch 'preview' } |
            Sort-Object -Descending |
            Select-Object -First 1
        if ([string]::IsNullOrWhiteSpace($apiVersion)) {
            throw "Compatibility preflight cannot read raw ARM metadata for '$ResourceId': no stable API version is advertised for '$providerNamespace/$resourceType'."
        }
        $response = Invoke-AzRestMethod -Method GET -Path "${ResourceId}?api-version=$apiVersion" -ErrorAction Stop
        if ($response.StatusCode -ne 200) {
            throw "Compatibility preflight could not read raw ARM metadata for '$ResourceId': HTTP $($response.StatusCode). $($response.Content)"
        }
        $content = [string]$response.Content
        if ([string]::IsNullOrWhiteSpace($content) -or -not $content.TrimStart().StartsWith('{')) {
            throw "Compatibility preflight received invalid raw ARM metadata for '$ResourceId': expected a JSON resource object."
        }
        $resource = $content | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $resource -or $resource.GetType() -ne [System.Management.Automation.PSCustomObject]) {
            throw "Compatibility preflight received invalid raw ARM metadata for '$ResourceId': expected a JSON resource object."
        }
        $returnedId = [string](Get-GHESObjectProperty -Object $resource -PropertyName 'id')
        if ((Get-NormalizedArmResourceId -ResourceId $returnedId) -ne
            (Get-NormalizedArmResourceId -ResourceId $ResourceId)) {
            throw "Compatibility preflight received raw ARM metadata for unexpected resource '$returnedId'; requested '$ResourceId'."
        }
    }
    return $resource
}

function Assert-GhesResourcePlacement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Resource,

        [Parameter(Mandatory = $true)]
        [string]$ResourceId,

        [Parameter(Mandatory = $true)]
        [string]$Location,

        [Parameter(Mandatory = $true)]
        [string]$CustomLocationId,

        [bool]$CheckRegion = $true,
        [bool]$CheckCustomLocation = $true
    )

    if ($CheckRegion) {
        $actualLocation = [string](Get-GHESObjectProperty -Object $Resource -PropertyName 'Location')
        if ([string]::IsNullOrWhiteSpace($actualLocation)) {
            throw [System.InvalidOperationException]::new("Compatibility preflight cannot verify the region of '$ResourceId': Location is missing.")
        }
        if (($actualLocation -replace '\s', '') -ine ($Location -replace '\s', '')) {
            throw [System.InvalidOperationException]::new("Incompatible region for '$ResourceId': expected '$Location', found '$actualLocation'.")
        }
    }
    if ($CheckCustomLocation) {
        $customLocationIds = @(Get-ResourceCustomLocationIds -Resource $Resource)
        if ($customLocationIds.Count -eq 0) {
            throw [System.InvalidOperationException]::new("Compatibility preflight cannot verify '$ResourceId': custom location metadata is missing.")
        }
        $expectedCustomLocationId = Get-NormalizedArmResourceId -ResourceId $CustomLocationId
        foreach ($id in $customLocationIds) {
            if ((Get-NormalizedArmResourceId -ResourceId $id) -ne $expectedCustomLocationId) {
                throw [System.InvalidOperationException]::new("Incompatible custom location for '$ResourceId': expected '$CustomLocationId', found '$id'.")
            }
        }
    }
    if ($ResourceId -match '(?i)/providers/Microsoft.AzureStackHCI/storageContainers/') {
        $state = [string](Get-GHESObjectProperty -Object $Resource -PropertyName 'ProvisioningState')
        if ([string]::IsNullOrWhiteSpace($state)) {
            $state = [string](Get-GHESObjectProperty -Object (Get-GHESObjectProperty -Object $Resource -PropertyName 'Properties') -PropertyName 'provisioningState')
        }
        if ($state -ne 'Succeeded') {
            throw [System.InvalidOperationException]::new("Storage container '$ResourceId' readiness cannot be accepted: ProvisioningState='$state'; Succeeded is required.")
        }
    }
}

function Resolve-GhesStorageSelection {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Configuration
    )

    if (-not [string]::IsNullOrWhiteSpace($Configuration.StoragePathIdOverride)) {
        $storageId = $Configuration.StoragePathIdOverride
        Get-GhesResourceGroupNameFromResourceId -ResourceId $storageId `
            -ResourceType 'Microsoft.AzureStackHCI/storageContainers' -SubscriptionId $Configuration.SubscriptionId `
            -PropertyPath 'Compatibility preflight' | Out-Null
        $storage = Get-GhesPlacementResource -ResourceId $storageId
        Assert-GhesResourcePlacement -Resource $storage -ResourceId $storageId `
            -Location $Configuration.Location -CustomLocationId $Configuration.CustomLocationId
        Write-AzLog "Using configured storage container '$storageId'; automatic storage discovery is disabled."
        return [pscustomobject]@{ ResourceId = $storageId; Resource = $storage }
    }

    $containers = @(Get-AzResource -ResourceGroupName $Configuration.ResourceGroupName `
        -ResourceType 'Microsoft.AzureStackHCI/storageContainers' -ExpandProperties -ErrorAction Stop |
            Where-Object { $null -ne $_ })
    if ($containers.Count -eq 0) {
        throw "No Microsoft.AzureStackHCI/storageContainers found in resource group '$($Configuration.ResourceGroupName)'. Set Resources.StoragePathIdOverride to select a container explicitly."
    }
    $containers = @(
        $containers | Where-Object {
            if (Test-GhesCustomLocationMatch -Resource $_ -ExpectedCustomLocationId $Configuration.CustomLocationId -AllowUnknown:$true) {
                return $true
            }
            $containerId = [string](Get-GHESObjectProperty -Object $_ -PropertyName 'ResourceId')
            if ([string]::IsNullOrWhiteSpace($containerId)) {
                $containerId = [string](Get-GHESObjectProperty -Object $_ -PropertyName 'Id')
            }
            Write-AzLog "Skipping discovered storage container '$containerId' because query metadata custom location does not match '$($Configuration.CustomLocationId)'."
            return $false
        }
    )
    if ($containers.Count -eq 0) {
        throw "No storage containers in '$($Configuration.ResourceGroupName)' matched custom location '$($Configuration.CustomLocationId)'. Verify metadata, Location, and CustomLocationId, or set Resources.StoragePathIdOverride explicitly."
    }
    $candidates = foreach ($container in $containers) {
        $id = [string](Get-GHESObjectProperty -Object $container -PropertyName 'ResourceId')
        if ([string]::IsNullOrWhiteSpace($id)) {
            Write-AzLog 'Skipping a discovered storage container with no ResourceId.' -Level Warning
            continue
        }
        Get-GhesResourceGroupNameFromResourceId -ResourceId $id `
            -ResourceType 'Microsoft.AzureStackHCI/storageContainers' -SubscriptionId $Configuration.SubscriptionId `
            -PropertyPath 'Compatibility preflight' | Out-Null
        $storage = Get-GhesPlacementResource -ResourceId $id
        try {
            Assert-GhesResourcePlacement -Resource $storage -ResourceId $id `
                -Location $Configuration.Location -CustomLocationId $Configuration.CustomLocationId
        }
        catch [System.InvalidOperationException] {
            Write-AzLog "Skipping storage container '$id': $($_.Exception.Message)" -Level Warning
            continue
        }
        $properties = Get-GHESObjectProperty -Object $storage -PropertyName 'Properties'
        $status = Get-GHESObjectProperty -Object $properties -PropertyName 'status'
        $availableValue = Get-GHESObjectProperty -Object $status -PropertyName 'availableSizeMB'
        [long]$availableSizeMB = 0
        if (-not [long]::TryParse([string]$availableValue, [ref]$availableSizeMB) -or $availableSizeMB -le 0) {
            Write-AzLog "Skipping storage container '$id': positive availableSizeMB metadata is required for automatic selection." -Level Warning
            continue
        }
        [pscustomobject]@{ ResourceId = $id; AvailableSizeMB = $availableSizeMB; StorageResource = $storage }
    }
    $selected = $candidates |
        Where-Object { $null -ne $_ } |
        Sort-Object @{ Expression = { $_.AvailableSizeMB }; Descending = $true }, ResourceId |
        Select-Object -First 1
    if ($null -eq $selected) {
        throw "No compatible storage container with verifiable free capacity was found in '$($Configuration.ResourceGroupName)'. Verify Location, CustomLocationId and storage health, or set Resources.StoragePathIdOverride explicitly."
    }
    Write-AzLog "Selected storage container '$($selected.ResourceId)' with $($selected.AvailableSizeMB) MB available."
    return [pscustomobject]@{ ResourceId = $selected.ResourceId; Resource = $selected.StorageResource }
}

function Get-GhesDefaultStoragePathId {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][object]$Configuration)

    $context = Get-AzContext -ErrorAction Stop
    if ($null -eq $context -or $null -eq $context.Subscription -or
        [string]::IsNullOrWhiteSpace($context.Subscription.Id)) {
        throw 'Storage default selection requires an authenticated Azure context with a subscription.'
    }
    $switchContext = $context.Subscription.Id -ine $Configuration.SubscriptionId
    $selectionError = $null
    try {
        if ($switchContext) {
            Set-AzContext -SubscriptionId $Configuration.SubscriptionId -Scope Process -ErrorAction Stop | Out-Null
        }
        return (Resolve-GhesStorageSelection -Configuration $Configuration).ResourceId
    }
    catch {
        $selectionError = $_
        throw
    }
    finally {
        if ($switchContext) {
            try { Set-AzContext -Context $context -Scope Process -ErrorAction Stop | Out-Null }
            catch {
                if ($null -ne $selectionError) {
                    $selectionError.Exception.Data['GhesAzureContextRestoreError'] = $_.Exception
                    try { Write-Warning "Azure context restoration failed: $($_.Exception.Message)" }
                    finally { throw $selectionError }
                }
                throw
            }
        }
    }
}

function Get-GhesExactVmInstanceResource {
    <#
    .SYNOPSIS
        Reads one exact default Arc VM instance using the template's pinned API.
    .DESCRIPTION
        Returns one resource object; callers own absence, placement and live association policy.
    .PARAMETER ResourceId
        Full ARM ID of the default virtual machine instance.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('(?i)\A/subscriptions/[^\s/?#]+/resourceGroups/[^\s/?#]+/providers/Microsoft\.HybridCompute/machines/[^\s/?#]+/providers/Microsoft\.AzureStackHCI/virtualMachineInstances/default\z')]
        [string]$ResourceId
    )

    # Some providers emit an error despite returning success output and ErrorAction Stop.
    $responses = @(Invoke-AzRestMethod -Method GET -Path "${ResourceId}?api-version=2025-04-01-preview" -ErrorAction Stop 2>&1)
    foreach ($item in $responses) {
        if ($item -is [System.Management.Automation.ErrorRecord]) { throw $item }
    }
    if ($responses.Count -ne 1 -or $null -eq $responses[0]) {
        throw "Instance read '$ResourceId' did not return exactly one REST response."
    }
    $response = $responses[0]
    $status = $response.PSObject.Properties['StatusCode']
    if ($null -eq $status -or [string]$status.Value -ne '200') {
        $statusValue = if ($null -eq $status) { 'Unknown' } else { [string]$status.Value }
        $readError = [System.InvalidOperationException]::new("Instance read '$ResourceId' failed: HTTP $statusValue.")
        $readError | Add-Member -NotePropertyName Response -NotePropertyValue $response
        throw $readError
    }
    $contentProperty = $response.PSObject.Properties['Content']
    $content = if ($null -ne $contentProperty) { [string]$contentProperty.Value } else { '' }
    if ([string]::IsNullOrWhiteSpace($content) -or -not $content.TrimStart().StartsWith('{')) {
        throw "Instance read '$ResourceId' returned invalid JSON: expected a resource object."
    }
    $resource = ConvertFrom-Json -InputObject $content -ErrorAction Stop
    if ($null -eq $resource -or $resource.GetType() -ne [System.Management.Automation.PSCustomObject]) {
        throw "Instance read '$ResourceId' returned invalid JSON: expected a resource object."
    }
    if ($null -ne $resource.PSObject.Properties['error']) {
        throw "Instance read '$ResourceId' returned an error object instead of a resource."
    }
    $idProperty = $resource.PSObject.Properties['id']
    $actualId = if ($null -ne $idProperty) { [string]$idProperty.Value } else { '' }
    if ((Get-NormalizedArmResourceId -ResourceId $actualId.TrimEnd('/')) -ne (Get-NormalizedArmResourceId -ResourceId $ResourceId)) {
        throw "Instance read received unexpected resource '$actualId'; requested '$ResourceId'."
    }
    return $resource
}

Function Get-GhesOptionalArcResource {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$ScriptBlock,
        [string]$ResourceName,
        [string]$ResourceType,
        [string]$ResourceGroupName
    )

    try {
        $previousErrorActionPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Stop'
        try {
            # Provider modules can retain Continue despite the caller's scoped preference.
            $result = @(& $ScriptBlock 2>&1)
            foreach ($item in $result) {
                if ($item -is [System.Management.Automation.ErrorRecord]) {
                    throw $item
                }
            }
            return $result
        }
        finally { $ErrorActionPreference = $previousErrorActionPreference }
    }
    catch {
        if (Test-GhesResourceNotFound -ErrorRecord $_ -ResourceName $ResourceName `
            -ResourceType $ResourceType -ResourceGroupName $ResourceGroupName) {
            return
        }
        throw
    }
}

Function Test-GhesResourceNotFound {
    <#
    .SYNOPSIS
        Classifies an Arc resource read failure using response status and exact provider evidence.
    .PARAMETER ErrorRecord
        Original provider error; response status takes precedence over textual evidence.
    .PARAMETER ResourceName
        Expected resource name for matching provider not-found messages.
    .PARAMETER ResourceType
        Expected provider and resource type for matching provider not-found messages.
    .PARAMETER ResourceGroupName
        Expected resource group for matching provider not-found messages.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,
        [string]$ResourceName,
        [string]$ResourceType,
        [string]$ResourceGroupName
    )

    $response = $ErrorRecord.Exception.PSObject.Properties['Response']
    if ($null -ne $response -and $null -ne $response.Value) {
        $status = $response.Value.PSObject.Properties['StatusCode']
        if ($null -ne $status -and $null -ne $status.Value) {
            return [string]$status.Value -in @('404', 'NotFound')
        }
    }

    $notFoundCodes = @('ResourceNotFound', 'ParentResourceNotFound', 'NotFound')
    if ($ResourceType -ieq 'Microsoft.Resources/deployments') { $notFoundCodes += 'DeploymentNotFound' }

    if ($null -ne $ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message.TrimStart().StartsWith('{')) {
        try {
            $details = ConvertFrom-Json -InputObject $ErrorRecord.ErrorDetails.Message -ErrorAction Stop
        }
        catch [System.ArgumentException] {
            return $false
        }
        $errorProperty = $details.PSObject.Properties['error']
        if ($null -ne $errorProperty -and $null -ne $errorProperty.Value) {
            $code = $errorProperty.Value.PSObject.Properties['code']
            if ($null -ne $code) {
                return [string]$code.Value -in $notFoundCodes
            }
        }
    }

    if (([string]$ErrorRecord.FullyQualifiedErrorId).Split(',')[0] -in $notFoundCodes) {
        return $true
    }

    if ([string]::IsNullOrWhiteSpace($ResourceName) -or [string]::IsNullOrWhiteSpace($ResourceType) -or
        [string]::IsNullOrWhiteSpace($ResourceGroupName)) {
        return $false
    }
    $messages = @($ErrorRecord.Exception.Message)
    if ($null -ne $ErrorRecord.ErrorDetails) { $messages += $ErrorRecord.ErrorDetails.Message }
    $armNotFoundMessage = "^The Resource '(?<Name>[^'\r\n]+)' under resource group '(?<Group>[^'\r\n]+)' was not found\.?" +
        '(?: For more details please go to https://aka\.ms/ARMResourceNotFoundFix)?' +
        '(?:\r?\nStatusCode:\s*404\r?\nReasonPhrase:\s*Not Found(?:\r?\nOperationID\s*:\s*[0-9a-f-]+)?)?\s*$'
    foreach ($message in $messages) {
        if ($message -match '^An Image with name:\s*(?<Name>[^\r\n]+?)\s+does not exist in Resource Group:\s*(?<Group>[^\r\n]+)$') {
            return ($ResourceType -ieq 'Microsoft.AzureStackHCI/galleryImages' -and
                $Matches.Name -ieq $ResourceName -and $Matches.Group -ieq $ResourceGroupName)
        }
        if ($message -match $armNotFoundMessage) {
            return ($Matches.Name -ieq "$ResourceType/$ResourceName" -and $Matches.Group -ieq $ResourceGroupName)
        }
    }
    return $false
}

Export-ModuleMember -Function Get-NormalizedArmResourceId, Get-ResourceCustomLocationIds, Get-GhesPlacementResource, Resolve-GhesStorageSelection, Assert-GhesResourcePlacement, Get-GhesDefaultStoragePathId, Get-GhesExactVmInstanceResource, Get-GhesOptionalArcResource, Test-GhesResourceNotFound
