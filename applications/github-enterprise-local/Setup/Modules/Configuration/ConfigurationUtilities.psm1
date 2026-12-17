function Get-GHESObjectProperty {
    <#
    .SYNOPSIS
    Reads a property from a dictionary or object.
    .DESCRIPTION
    Returns the property value, or null when the object or property is absent.
    .PARAMETER Object
    Dictionary or object to inspect.
    .PARAMETER PropertyName
    Name of the property to read.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $Object,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$PropertyName
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($PropertyName)) {
            return $Object[$PropertyName]
        }

        return $null
    }

    $property = $Object.PSObject.Properties[$PropertyName]
    if ($null -eq $property) {
        return $null
    }

    return $property.Value
}

function Test-GHESIPv4Address {
    <#
    .SYNOPSIS
    Tests canonical dotted-decimal IPv4 syntax.
    .DESCRIPTION
    Rejects abbreviated, padded, out-of-range and non-IPv4 values.
    .PARAMETER Value
    Address text to validate.
    .PARAMETER PropertyPath
    Optional property named in a terminating error when the address is invalid.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value,

        [ValidateNotNullOrEmpty()]
        [string]$PropertyPath
    )

    $valid = $Value -cmatch '\A(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}\z'
    if (-not $valid -and $PSBoundParameters.ContainsKey('PropertyPath')) {
        throw "$PropertyPath must be a valid dotted-decimal IPv4 address."
    }
    return $valid
}

function Test-GhesHostNameOrIPv4Address {
    <#
    .SYNOPSIS
    Tests a hostname or canonical IPv4 address.
    .DESCRIPTION
    Validates hostname labels and IPv4 syntax without performing DNS resolution.
    .PARAMETER Value
    Hostname or address to validate.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    if ($Value -match '\A[0-9.]+\z') {
        return Test-GHESIPv4Address -Value $Value
    }
    return $Value -match '\A(?=.{1,253}\z)(?:(?!-)[A-Za-z0-9-]{1,63}(?<!-)\.)*(?!-)[A-Za-z0-9-]{1,63}(?<!-)\z'
}

function Get-GhesResourceGroupNameFromResourceId {
    <#
    .SYNOPSIS
    Extracts the resource group from a validated Azure resource ID.
    .DESCRIPTION
    Requires a full resource ID matching the expected resource type and subscription.
    .PARAMETER ResourceId
    Azure resource ID to validate.
    .PARAMETER ResourceType
    Expected provider and resource type.
    .PARAMETER SubscriptionId
    Subscription that must own the resource.
    .PARAMETER PropertyPath
    Configuration property or operation named in validation errors.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ResourceId,

        [Parameter(Mandatory = $true)]
        [string]$ResourceType,

        [Parameter(Mandatory = $true)]
        [string]$SubscriptionId,

        [Parameter(Mandatory = $true)]
        [string]$PropertyPath
    )

    $pattern = '\A/subscriptions/([^/\s]+)/resourceGroups/([^/\s]+)/providers/' +
        [regex]::Escape($ResourceType) + '/[^/\s]+/?\z'
    $resourceMatch = [regex]::Match($ResourceId, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $resourceMatch.Success -or $resourceMatch.Groups[1].Value -ine $SubscriptionId) {
        throw "$PropertyPath requires a full $ResourceType ID in subscription '$SubscriptionId', found '$ResourceId'."
    }
    return $resourceMatch.Groups[2].Value
}

function Resolve-GhesConfigurationFilePath {
    param([string]$Path)

    $provider = $null
    $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        [Environment]::ExpandEnvironmentVariables($Path), [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw "Configuration paths must use the FileSystem provider: '$Path'." }
    return $resolved
}

Export-ModuleMember -Function Get-GHESObjectProperty, Test-GHESIPv4Address, Test-GhesHostNameOrIPv4Address, Get-GhesResourceGroupNameFromResourceId, Resolve-GhesConfigurationFilePath
