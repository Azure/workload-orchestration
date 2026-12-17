using module '..\..\Logging.psm1'
using module '.\ArtifactProvisioning.psm1'

Set-StrictMode -Version Latest

function New-GhesSshKeyPair {
    <#
    .SYNOPSIS
        Creates a local SSH key pair.
    .DESCRIPTION
        Generates at selected destinations or reuses a confirmed existing pair; returns no output.
    .PARAMETER KeyType
        Key algorithm; defaults to ed25519.
    .PARAMETER KeyName
        Basename when destination paths are unset.
    .PARAMETER PrivateKeyPath
        Private-key destination; supply with PublicKeyPath.
    .PARAMETER PublicKeyPath
        Public-key destination; supply with PrivateKeyPath.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('ed25519', 'rsa')]
        [string]$KeyType = 'ed25519',

        [string]$KeyName,
        [string]$PrivateKeyPath,
        [string]$PublicKeyPath
    )

    $hasPrivate = -not [string]::IsNullOrWhiteSpace($PrivateKeyPath)
    $hasPublic = -not [string]::IsNullOrWhiteSpace($PublicKeyPath)
    if ($hasPrivate -xor $hasPublic) {
        throw 'SSH PrivateKeyPath and PublicKeyPath must be supplied together.'
    }
    if (-not $hasPrivate) {
        $PrivateKeyPath, $PublicKeyPath = Get-GhesDefaultSshPaths -KeyType $KeyType -KeyName $KeyName
    }
    $paths = @(Resolve-GhesArtifactPaths -Paths @($PrivateKeyPath, $PublicKeyPath))
    if (-not (Confirm-GhesArtifactGeneration -Paths $paths -Kind 'SSH key pair')) {
        $null = Resolve-GhesSshKeyPair -PrivateKeyPath $paths[0] -PublicKeyPath $paths[1]
        return
    }
    if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        throw 'ssh-keygen was not found in PATH. Install OpenSSH Client first.'
    }

    $stagingDirectory = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    New-Item -Path $stagingDirectory -ItemType Directory -ErrorAction Stop | Out-Null
    $stagedPrivate = Join-Path $stagingDirectory 'key'
    $generationError = $null
    try {
        Write-AzLog "Generating new $KeyType key for '$($paths[0])'."
        $algorithmArgs = if ($KeyType -eq 'rsa') { '-t rsa -b 4096' } else { '-t ed25519' }
        $keygenArgs = "$algorithmArgs -N `"`" -C `"admin@github`" -f `"$stagedPrivate`""

        $keygenProcess = Start-Process -FilePath 'ssh-keygen' -ArgumentList $keygenArgs -NoNewWindow -Wait -PassThru
        if ($keygenProcess.ExitCode -ne 0) {
            throw "ssh-keygen failed with exit code $($keygenProcess.ExitCode)."
        }

        $sources = @($stagedPrivate, "$stagedPrivate.pub")
        foreach ($path in $sources) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw "Expected SSH key file does not exist: $path"
            }
        }
        Save-GhesArtifactSet -Sources $sources -Targets $paths
    }
    catch {
        $generationError = $_
        throw
    }
    finally {
        try {
            Remove-Item -LiteralPath $stagingDirectory -Recurse -Force -ErrorAction Stop
        }
        catch {
            if ($null -ne $generationError) {
                $generationError.Exception.Data['GhesSshKeyPairCleanupError'] = $_.Exception
                try { Write-Warning "SSH key staging cleanup failed: $($_.Exception.Message)" }
                finally { throw $generationError }
            }
            throw
        }
    }
}

function Resolve-GhesSshKeyPair {
    <#
    .SYNOPSIS
        Resolves the SSH pair for deployment.
    .DESCRIPTION
        Requires and resolves existing files; never generates keys.
    .PARAMETER PrivateKeyPath
        Existing private key.
    .PARAMETER PublicKeyPath
        Existing public key.
    #>
    [CmdletBinding()]
    param(
        [string]$PrivateKeyPath,
        [string]$PublicKeyPath
    )

    if ([string]::IsNullOrWhiteSpace($PrivateKeyPath) -or [string]::IsNullOrWhiteSpace($PublicKeyPath)) {
        throw 'SSH PrivateKeyPath and PublicKeyPath must be supplied together.'
    }
    $paths = foreach ($path in @($PrivateKeyPath, $PublicKeyPath)) {
        $expandedPath = [Environment]::ExpandEnvironmentVariables($path)
        if (-not (Test-Path -LiteralPath $expandedPath -PathType Leaf -ErrorAction Stop)) {
            throw "SSH key file is not accessible: $expandedPath"
        }
        (Resolve-Path -LiteralPath $expandedPath -ErrorAction Stop).Path
    }
    Write-AzLog "Using existing SSH key pair at '$($paths[0])'." -Level Debug
    return [pscustomobject]@{ PrivateKeyPath = $paths[0]; PublicKeyPath = $paths[1] }
}

Export-ModuleMember -Function New-GhesSshKeyPair, Resolve-GhesSshKeyPair
