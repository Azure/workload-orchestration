using module '..\..\Logging.psm1'
using module '.\ArtifactProvisioning.psm1'

Set-StrictMode -Version Latest

function New-GhesTlsMaterial {
    <#
    .SYNOPSIS
        Generates local TLS material at the selected destinations.
    .DESCRIPTION
        Generates or reuses a confirmed existing set, cleans temporary resources and returns no output.
    .PARAMETER RemoteHost
        IPv4 address or resolvable hostname for generation.
    .PARAMETER CertificateFQDN
        Certificate DNS identity; defaults to RemoteHost when it is a hostname.
    .PARAMETER LocalCertificatePemPath
        Certificate destination.
    .PARAMETER LocalPrivateKeyPemPath
        Private-key destination.
    .PARAMETER LocalRootCaPemPath
        Root CA destination.
    #>
    [CmdletBinding()]
    param(
        [string]$RemoteHost,

        [string]$CertificateFQDN,

        [string]$LocalCertificatePemPath,

        [string]$LocalPrivateKeyPemPath,

        [string]$LocalRootCaPemPath
    )

    $tmp = [IO.Path]::GetTempPath()
    $tempCertificateThumbprints = [System.Collections.Generic.List[string]]::new()
    $useCustomTlsMaterial = (-not [string]::IsNullOrWhiteSpace($LocalCertificatePemPath)) -or (-not [string]::IsNullOrWhiteSpace($LocalPrivateKeyPemPath)) -or (-not [string]::IsNullOrWhiteSpace($LocalRootCaPemPath))
    if ($useCustomTlsMaterial) {
        if ([string]::IsNullOrWhiteSpace($LocalCertificatePemPath) -or [string]::IsNullOrWhiteSpace($LocalPrivateKeyPemPath) -or [string]::IsNullOrWhiteSpace($LocalRootCaPemPath)) {
            throw 'LocalCertificatePemPath, LocalPrivateKeyPemPath, and LocalRootCaPemPath must all be provided together when using custom TLS material.'
        }
    }
    $paths = if ($useCustomTlsMaterial) {
        @($LocalCertificatePemPath, $LocalPrivateKeyPemPath, $LocalRootCaPemPath)
    } else {
        Get-GhesDefaultTlsPaths
    }
    $targetPaths = @(Resolve-GhesArtifactPaths -Paths $paths)
    if (-not (Confirm-GhesArtifactGeneration -Paths $targetPaths -Kind 'TLS material')) {
        Assert-GhesTlsMaterial -CertificatePemPath $targetPaths[0] -PrivateKeyPemPath $targetPaths[1] -RootCaPemPath $targetPaths[2]
        return
    }

    $tempPaths = @(
        (Join-Path $tmp ([IO.Path]::GetRandomFileName() + '.crt')),
        (Join-Path $tmp ([IO.Path]::GetRandomFileName() + '.key')),
        (Join-Path $tmp ([IO.Path]::GetRandomFileName() + '.crt'))
    )
    $generationError = $null
    try {
        $rootCert = New-GhesGeneratedTlsFiles -RemoteHost $RemoteHost -CertificateFQDN $CertificateFQDN `
            -CertificateOutputPath $tempPaths[0] -PrivateKeyOutputPath $tempPaths[1] `
            -RootCaOutputPath $tempPaths[2] -CertificateThumbprints $tempCertificateThumbprints
        Install-RootCertificateLocally -Certificate $rootCert
        try {
            Save-GhesArtifactSet -Sources $tempPaths -Targets $targetPaths
        }
        catch {
            $commitError = $_
            $commitError.Exception.Data['GhesRetainedRootThumbprint'] = $rootCert.Thumbprint
            try {
                Write-Warning "TLS file installation failed after generated root CA '$($rootCert.Thumbprint)' was trusted. That root remains trusted; file restoration is handled separately."
            }
            finally { throw $commitError }
        }
    }
    catch {
        $generationError = $_
        throw
    }
    finally {
        Remove-GhesTlsMaterial -PrimaryError $generationError -Material ([pscustomobject]@{
            TemporaryPaths = $tempPaths
            TemporaryCertificateThumbprints = $tempCertificateThumbprints.ToArray()
        })
    }
}

function New-GhesGeneratedTlsFiles {
    [CmdletBinding()]
    param(
        [string]$RemoteHost,
        [string]$CertificateFQDN,
        [Parameter(Mandatory = $true)][string]$CertificateOutputPath,
        [Parameter(Mandatory = $true)][string]$PrivateKeyOutputPath,
        [Parameter(Mandatory = $true)][string]$RootCaOutputPath,
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$CertificateThumbprints
    )

    if ([string]::IsNullOrWhiteSpace($RemoteHost)) {
        throw 'RemoteHost is required when generating TLS material.'
    }
    $resolvedCertificateFqdn = $CertificateFQDN
    if (-not [string]::IsNullOrWhiteSpace($resolvedCertificateFqdn)) {
        $resolvedCertificateFqdn = $resolvedCertificateFqdn.Trim()
        if ($resolvedCertificateFqdn.StartsWith('*.')) {
            $resolvedCertificateFqdn = $resolvedCertificateFqdn.Substring(2)
        }
    }

    $remoteHostIpForCertificate = Resolve-HostToIPv4 -Value $RemoteHost
    if ([string]::IsNullOrWhiteSpace($resolvedCertificateFqdn)) {
        $parsedRemoteHostIp = $null
        $remoteHostIsIp = [System.Net.IPAddress]::TryParse($RemoteHost, [ref]$parsedRemoteHostIp)
        if (-not $remoteHostIsIp) { $resolvedCertificateFqdn = $RemoteHost }
    }

    if ([string]::IsNullOrWhiteSpace($resolvedCertificateFqdn)) {
        Write-AzLog "Generating self-signed certificate using RemoteHost IPv4: $remoteHostIpForCertificate" -ForegroundColor Yellow
    }
    else {
        Write-AzLog "Generating self-signed certificate using DNS name '$resolvedCertificateFqdn' and IPv4 SAN '$remoteHostIpForCertificate'." -ForegroundColor Yellow
    }

    $rootCert = New-SelfSignedCertificate `
        -Subject 'CN=GithubRoot, O=Github, C=US' `
        -KeyExportPolicy Exportable `
        -KeyAlgorithm RSA `
        -HashAlgorithm SHA256 `
        -KeyUsage CertSign, CRLSign, DigitalSignature `
        -Type Custom `
        -KeyLength 4096 `
        -NotAfter (Get-Date).AddYears(10) `
        -CertStoreLocation 'Cert:\CurrentUser\My' `
        -TextExtension @('2.5.29.19={critical}{text}ca=true&pathlength=1')
    $CertificateThumbprints.Add($rootCert.Thumbprint)

    $leafCertificateSubject = if ([string]::IsNullOrWhiteSpace($resolvedCertificateFqdn)) {
        $remoteHostIpForCertificate
    } else { $resolvedCertificateFqdn }
    $leafCertParams = @{
        Subject           = "CN=$leafCertificateSubject, O=Github, C=US"
        KeyExportPolicy   = 'Exportable'
        KeyAlgorithm      = 'RSA'
        HashAlgorithm     = 'SHA256'
        KeyUsage          = @('DigitalSignature', 'KeyEncipherment')
        Type              = 'SSLServerAuthentication'
        KeyLength         = 4096
        NotAfter          = (Get-Date).AddYears(5)
        Signer            = $rootCert
        CertStoreLocation = 'Cert:\CurrentUser\My'
    }

    $subjectAlternativeNames = New-Object System.Collections.Generic.List[string]
    $subjectAlternativeNames.Add("ipaddress=$remoteHostIpForCertificate")
    if (-not [string]::IsNullOrWhiteSpace($resolvedCertificateFqdn)) {
        $subjectAlternativeNames.Add("dns=$resolvedCertificateFqdn")
    }
    $leafCertParams.TextExtension = @("2.5.29.17={text}$(@($subjectAlternativeNames) -join '&')")
    $leafCert = New-SelfSignedCertificate @leafCertParams
    $CertificateThumbprints.Add($leafCert.Thumbprint)

    if (-not $leafCert.HasPrivateKey) {
        throw 'Generated leaf certificate does not include a private key.'
    }
    $privateKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($leafCert)
    if ($null -eq $privateKey) {
        throw 'Unable to access generated RSA private key.'
    }
    try {
        $privateParameters = $privateKey.ExportParameters($true)
    }
    finally {
        $privateKey.Dispose()
    }

    $leafCertPem = ConvertTo-Pem -Label 'CERTIFICATE' -Bytes $leafCert.RawData
    $leafKeyDer = Convert-RsaPrivateKeyToPkcs1Der -RsaParameters $privateParameters
    $leafKeyPem = ConvertTo-Pem -Label 'RSA PRIVATE KEY' -Bytes $leafKeyDer
    $rootCaPem = ConvertTo-Pem -Label 'CERTIFICATE' -Bytes $rootCert.RawData
    [System.IO.File]::WriteAllText($CertificateOutputPath, $leafCertPem, [System.Text.Encoding]::ASCII)
    [System.IO.File]::WriteAllText($PrivateKeyOutputPath, $leafKeyPem, [System.Text.Encoding]::ASCII)
    [System.IO.File]::WriteAllText($RootCaOutputPath, $rootCaPem, [System.Text.Encoding]::ASCII)
    Write-AzLog "Saved root CA locally at: $RootCaOutputPath" -ForegroundColor Green
    return $rootCert
}

function Remove-GhesTlsMaterial {
    <#
    .SYNOPSIS
        Removes transient TLS resources.
    .DESCRIPTION
        Deletes only tracked temporary files and certificate-store entries.
    .PARAMETER Material
        Tracked temporary generation files and certificate-store thumbprints.
    .PARAMETER PrimaryError
        Existing operation error to preserve if cleanup also fails.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNull()]
        [psobject]$Material,

        [System.Management.Automation.ErrorRecord]$PrimaryError
    )

    $cleanupErrors = [System.Collections.Generic.List[System.Exception]]::new()
    $paths = @($Material.TemporaryPaths) + @(
        foreach ($thumbprint in $Material.TemporaryCertificateThumbprints) {
            "Cert:\CurrentUser\My\$thumbprint"
        }
    )
    foreach ($path in $paths) {
        try {
            if (Test-Path -LiteralPath $path -ErrorAction Stop) {
                Remove-Item -LiteralPath $path -ErrorAction Stop
            }
        }
        catch { $cleanupErrors.Add($_.Exception) }
    }
    if ($cleanupErrors.Count -gt 0) {
        if ($null -ne $PrimaryError) {
            if ($PrimaryError.Exception.Data.Contains('GhesTlsCleanupErrors')) {
                $cleanupErrors.Insert(0, $PrimaryError.Exception.Data['GhesTlsCleanupErrors'])
            }
            $cleanupMessage = 'TLS material cleanup failed: ' + (($cleanupErrors | ForEach-Object { $_.Message }) -join '; ')
            $cleanupError = [AggregateException]::new($cleanupMessage, $cleanupErrors.ToArray())
            $PrimaryError.Exception.Data['GhesTlsCleanupErrors'] = $cleanupError
            try { Write-Warning $cleanupError.Message }
            finally { throw $PrimaryError }
        }
        $cleanupMessage = 'TLS material cleanup failed: ' + (($cleanupErrors | ForEach-Object { $_.Message }) -join '; ')
        throw [AggregateException]::new($cleanupMessage, $cleanupErrors.ToArray())
    }
}

function Resolve-HostToIPv4 {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $parsedIp = $null
    if ([System.Net.IPAddress]::TryParse($Value, [ref]$parsedIp)) {
        if ($parsedIp.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
            Write-AzLog `
                -Message "Provided RemoteHost '$Value' is an IP address but not IPv4." `
                -Level ERROR
        }
        return $parsedIp.IPAddressToString
    }

    try {
        $addresses = [System.Net.Dns]::GetHostAddresses($Value)
    }
    catch {
        Write-AzLog `
            -Message "Unable to resolve RemoteHost hostname '$Value' to an IPv4 address." `
            -Level ERROR
    }

    foreach ($address in $addresses) {
        if ($address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            return $address.IPAddressToString
        }
    }

    Write-AzLog `
        -Message "RemoteHost hostname '$Value' did not resolve to any IPv4 address." `
        -Level ERROR
}

function ConvertTo-Pem {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Label,

        [Parameter(Mandatory = $true)]
        [byte[]]$Bytes
    )

    $base64 = [Convert]::ToBase64String($Bytes, [Base64FormattingOptions]::InsertLineBreaks)
    return @(
        "-----BEGIN $Label-----"
        $base64
        "-----END $Label-----"
        ''
    ) -join [Environment]::NewLine
}

function Convert-RsaPrivateKeyToPkcs1Der {
    param(
        [Parameter(Mandatory = $true)]
        [System.Security.Cryptography.RSAParameters]$RsaParameters
    )

    $payload = New-Object System.Collections.Generic.List[byte]
    $payload.AddRange([byte[]](ConvertTo-DerInteger -Value ([byte[]]@(0))))
    foreach ($name in @('Modulus', 'Exponent', 'D', 'P', 'Q', 'DP', 'DQ', 'InverseQ')) {
        $payload.AddRange([byte[]](ConvertTo-DerInteger -Value $RsaParameters.$name))
    }

    $result = New-Object System.Collections.Generic.List[byte]
    $result.Add(0x30)
    $result.AddRange([byte[]](ConvertTo-DerLength -Length $payload.Count))
    $result.AddRange($payload)
    return $result.ToArray()
}

function ConvertTo-DerInteger {
    param(
        [Parameter(Mandatory = $true)]
        [byte[]]$Value
    )

    $start = 0
    while ($start -lt ($Value.Length - 1) -and $Value[$start] -eq 0) {
        $start += 1
    }

    $normalized = $Value[$start..($Value.Length - 1)]
    $normalized = [byte[]]$normalized

    if ($normalized.Length -eq 0) {
        $normalized = [byte[]]@(0)
    }

    if ($normalized[0] -ge 0x80) {
        $prefixed = New-Object System.Collections.Generic.List[byte]
        $prefixed.Add(0)
        $prefixed.AddRange($normalized)
        $normalized = $prefixed.ToArray()
    }

    $result = New-Object System.Collections.Generic.List[byte]
    $result.Add(0x02)
    $lengthBytes = [byte[]](ConvertTo-DerLength -Length $normalized.Length)
    $result.AddRange($lengthBytes)
    $result.AddRange($normalized)
    return $result.ToArray()
}

function ConvertTo-DerLength {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Length
    )

    if ($Length -lt 128) {
        return , ([byte[]]@([byte]$Length))
    }

    $lengthBytes = New-Object System.Collections.Generic.List[byte]
    $remaining = $Length
    while ($remaining -gt 0) {
        $lengthBytes.Insert(0, [byte]($remaining -band 0xFF))
        $remaining = [math]::Floor($remaining / 256)
    }

    $prefix = [byte](0x80 -bor $lengthBytes.Count)
    $result = New-Object System.Collections.Generic.List[byte]
    $result.Add($prefix)
    $result.AddRange($lengthBytes)
    return , ($result.ToArray())
}

function Install-RootCertificateLocally {
    param(
        [Parameter(Mandatory = $true)]
        [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
    )

    $storeTargets = @(
        @{ Name = 'Root'; Location = 'LocalMachine'; Label = 'LocalMachine\\Root' },
        @{ Name = 'Root'; Location = 'CurrentUser'; Label = 'CurrentUser\\Root' }
    )

    foreach ($target in $storeTargets) {
        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($target.Name, $target.Location)
        try {
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)

            $store.Add($Certificate)
            Write-AzLog "Installed generated root CA into $($target.Label)." -ForegroundColor Green

            return
        }
        catch {
            if ($target.Location -eq 'LocalMachine') {
                Write-Warning "Could not install root CA into $($target.Label) (likely requires elevation). Falling back to CurrentUser\\Root."
                continue
            }

            Write-AzLog `
                -Message "Failed to install root CA into $($target.Label): $($_.Exception.Message)" `
                -Level Warning
        }
        finally {
            $store.Close()
        }
    }

    throw 'Failed to install generated root CA into any local trusted root store.'
}

Export-ModuleMember -Function @('New-GhesTlsMaterial')
