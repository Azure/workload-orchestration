using module '..\..\Logging.psm1'

Set-StrictMode -Version Latest

function Get-GhesDefaultTlsPaths {
    [CmdletBinding()]
    param()

    $directory = Join-Path $HOME '.ghes-certs'
    @(
        (Join-Path $directory 'ghes-tls-certificate.crt'),
        (Join-Path $directory 'ghes-tls-private.key'),
        (Join-Path $directory 'ghes-tls-root-ca.crt')
    )
}

function Get-GhesDefaultSshPaths {
    [CmdletBinding()]
    param([string]$KeyType = 'ed25519', [string]$KeyName)

    if (-not $KeyName) {
        $KeyName = "ghes_admin_$KeyType"
    }
    elseif ($KeyName -notmatch '(?i)ghe') {
        $KeyName = "ghe_$KeyName"
    }
    $privateKeyPath = Join-Path (Join-Path $HOME '.ssh') $KeyName
    @($privateKeyPath, "$privateKeyPath.pub")
}

function Resolve-GhesArtifactPaths {
    <#
    .SYNOPSIS
        Resolves artifact destinations.
    .DESCRIPTION
        Expands and validates distinct filesystem paths.
    .PARAMETER Paths
        Complete set of artifact paths.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string[]]$Paths)

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $Paths) {
        if ([string]::IsNullOrWhiteSpace($path)) { throw 'Artifact paths must not be blank.' }
        $provider = $null
        $drive = $null
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            [Environment]::ExpandEnvironmentVariables($path), [ref]$provider, [ref]$drive)
        if ($provider.Name -ne 'FileSystem') { throw "Artifact paths must use the FileSystem provider: '$path'." }
        if (-not $seen.Add($resolved)) { throw "Artifact paths must be distinct: '$resolved'." }
        if (Test-Path -LiteralPath $resolved -PathType Container) {
            throw "Artifact target is a directory: '$resolved'."
        }
        $resolved
    }
}

function Confirm-GhesArtifactGeneration {
    <#
    .SYNOPSIS
        Confirms generation for an artifact set.
    .DESCRIPTION
        Prompts before overwrite or reuse; returns whether to generate.
    .PARAMETER Paths
        Resolved target paths.
    .PARAMETER Kind
        Set label shown in prompts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Paths,
        [Parameter(Mandatory = $true)][string]$Kind
    )

    $existing = @($Paths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($existing.Count -eq 0) { return $true }
    $ui = (Get-Host).UI
    $choices = [System.Management.Automation.Host.ChoiceDescription[]]@('&Yes', '&No')
    $targets = $Paths -join [Environment]::NewLine
    $overwriteQuestion = "$Kind already exists at one or more targets. Overwrite the complete set?`n$targets"
    if ($ui.PromptForChoice('GHES artifact generation', $overwriteQuestion, $choices, 1) -eq 0) {
        Write-AzLog "Overwrite confirmed for $Kind."
        return $true
    }
    $reuseQuestion = "Use the existing $Kind instead?`n$targets"
    if ($ui.PromptForChoice('GHES artifact generation', $reuseQuestion, $choices, 1) -ne 0) {
        throw "$Kind generation canceled; existing files were not changed."
    }
    $missing = @($Paths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -gt 0) {
        throw "Cannot reuse incomplete $Kind. Missing files: $($missing -join ', ')."
    }
    Write-AzLog "Reusing existing $Kind."
    return $false
}

function Assert-GhesRsaPrivateKeyPem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Pem,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $requiredFormat = "TLS private key '$Path' must contain one unencrypted RSA PKCS#1 PEM key (BEGIN RSA PRIVATE KEY / END RSA PRIVATE KEY) with valid Base64 content. PKCS#8, encrypted and EC keys are not supported; provide a compatible key. No conversion was performed."
    $key = [regex]::Match($Pem, '\A[ \t\r\n]*-----BEGIN RSA PRIVATE KEY-----[ \t]*\r?\n(?<Body>[A-Za-z0-9+/= \t\r\n]+)\r?\n-----END RSA PRIVATE KEY-----[ \t\r\n]*\z')
    if (-not $key.Success) { throw $requiredFormat }
    try {
        $bytes = [Convert]::FromBase64String($key.Groups['Body'].Value)
    }
    catch [FormatException] { throw $requiredFormat }
    if ($bytes.Length -eq 0) { throw $requiredFormat }
}

function Assert-GhesTlsMaterial {
    [CmdletBinding()]
    param(
        [string]$CertificatePemPath,
        [string]$PrivateKeyPemPath,
        [string]$RootCaPemPath
    )

    foreach ($entry in @(
        @{ Name = 'CertificatePemPathOverride'; Path = $CertificatePemPath }
        @{ Name = 'PrivateKeyPemPathOverride'; Path = $PrivateKeyPemPath }
        @{ Name = 'RootCaPemPathOverride'; Path = $RootCaPemPath }
    )) {
        if ([string]::IsNullOrWhiteSpace($entry.Path) -or
            -not (Test-Path -LiteralPath $entry.Path -PathType Leaf -ErrorAction Stop)) {
            throw "Configuration.GitHub.Tls.$($entry.Name) '$($entry.Path)' is not an accessible file on this configuration host."
        }
    }
    Assert-GhesRsaPrivateKeyPem -Pem ([IO.File]::ReadAllText($PrivateKeyPemPath)) -Path $PrivateKeyPemPath
    foreach ($path in @($CertificatePemPath, $RootCaPemPath)) {
        if ([IO.File]::ReadAllText($path) -notmatch 'BEGIN CERTIFICATE') {
            throw "TLS certificate file '$path' is not valid PEM."
        }
    }
}

function Read-GhesSshPublicKey {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $line = ([string](Get-Content -LiteralPath $Path -Raw -ErrorAction Stop)).Trim()
    if ([string]::IsNullOrWhiteSpace($line)) { throw "SSH public key file is empty: $Path" }
    $parts = $line -split '\s+', 3
    if ($parts.Count -lt 2 -or $line.StartsWith('-----BEGIN ') -or $line -match '[\r\n]') {
        throw "SSH public key file '$Path' must contain one OpenSSH public-key line, not a private key."
    }
    return [pscustomobject]@{ Line = $line; Algorithm = $parts[0]; Data = $parts[1] }
}

function Save-GhesArtifactSet {
    <#
    .SYNOPSIS
        Saves a generated artifact set.
    .DESCRIPTION
        Copies staged files, restoring targets if any copy fails.
    .PARAMETER Sources
        Staged files, in target order.
    .PARAMETER Targets
        Approved destination paths.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Sources,
        [Parameter(Mandatory = $true)][string[]]$Targets
    )

    if ($Sources.Count -ne $Targets.Count) { throw 'Artifact source and target counts must match.' }
    $originals = @{}
    foreach ($target in $Targets) {
        $parent = Split-Path -Path $target -Parent
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -Path $parent -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $originals[$target] = if (Test-Path -LiteralPath $target -PathType Leaf) {
            ,([IO.File]::ReadAllBytes($target))
        } else { $null }
    }
    $attempted = [System.Collections.Generic.List[string]]::new()
    try {
        for ($i = 0; $i -lt $Sources.Count; $i++) {
            $attempted.Add($Targets[$i])
            Copy-Item -LiteralPath $Sources[$i] -Destination $Targets[$i] -Force -ErrorAction Stop
        }
    }
    catch {
        $copyError = $_
        $restoreErrors = [System.Collections.Generic.List[System.Exception]]::new()
        $restoreErrors.Add($copyError.Exception)
        foreach ($target in $attempted) {
            try {
                if ($null -ne $originals[$target]) {
                    [IO.File]::WriteAllBytes($target, $originals[$target])
                }
                elseif (Test-Path -LiteralPath $target -PathType Leaf) {
                    Remove-Item -LiteralPath $target -ErrorAction Stop
                }
            }
            catch { $restoreErrors.Add($_.Exception) }
        }
        if ($restoreErrors.Count -gt 1) {
            throw [AggregateException]::new('Artifact installation and restoration failed.', $restoreErrors.ToArray())
        }
        throw $copyError
    }
}

Export-ModuleMember -Function @('Get-GhesDefaultTlsPaths', 'Get-GhesDefaultSshPaths', 'Resolve-GhesArtifactPaths', 'Confirm-GhesArtifactGeneration', 'Assert-GhesRsaPrivateKeyPem', 'Assert-GhesTlsMaterial', 'Read-GhesSshPublicKey', 'Save-GhesArtifactSet')
