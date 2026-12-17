Set-StrictMode -Version Latest

$script:GhesLogFilePath = $null
$script:GhesLogInitialized = $false
$script:GhesLogLevel = 'INFO'

Function Get-GhesLogLevelRank {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        [string]$Level
    )

    switch ($Level.ToUpperInvariant()) {
        'DEBUG' { return 10 }
        'INFO' { return 20 }
        'WARNING' { return 30 }
        'ERROR' { return 40 }
        default { throw "Unsupported log level '$Level'." }
    }
}

Function Resolve-GhesConfiguredLogLevel {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$RequestedLevel
    )

    $candidate = $RequestedLevel
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        $candidate = [Environment]::GetEnvironmentVariable('GHES_LOG_LEVEL', 'Process')
    }
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        return 'INFO'
    }

    $normalized = $candidate.Trim().ToUpperInvariant()
    if ($normalized -notin @('DEBUG', 'INFO', 'WARNING', 'ERROR')) {
        throw "Invalid GHES log level '$candidate'. Valid values: DEBUG, INFO, WARNING, ERROR."
    }
    return $normalized
}

Function Get-DefaultGhesLogFilePath {
    [CmdletBinding()]
    param()

    $logsDirectory = Join-Path $PSScriptRoot 'logs'
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    return (Join-Path $logsDirectory ("ghes-$timestamp.log"))
}

Function Resolve-GhesLogFilePath {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$LogFilePath)

    $persistedLogPath = [Environment]::GetEnvironmentVariable('GHES_LOG_FILE_PATH', 'Process')

    if (-not [string]::IsNullOrWhiteSpace($LogFilePath)) {
        $requestedPath = $LogFilePath.Trim()
    }
    elseif ($script:GhesLogInitialized -and -not [string]::IsNullOrWhiteSpace($script:GhesLogFilePath)) {
        $requestedPath = $script:GhesLogFilePath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($persistedLogPath)) {
        $requestedPath = $persistedLogPath.Trim()
    }
    else {
        $requestedPath = Get-DefaultGhesLogFilePath
    }

    $expandedLogPath = [Environment]::ExpandEnvironmentVariables($requestedPath)
    if ([string]::IsNullOrWhiteSpace($expandedLogPath)) {
        throw 'The resolved GHES log file path is empty.'
    }

    if (-not [System.IO.Path]::IsPathRooted($expandedLogPath)) {
        $expandedLogPath = Join-Path (Get-Location).Path $expandedLogPath
    }
    $resolvedPath = [IO.Path]::GetFullPath($expandedLogPath)
    $fileName = [IO.Path]::GetFileName($resolvedPath)
    if ([string]::IsNullOrWhiteSpace($fileName) -or $fileName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
        $resolvedPath.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
        throw "Invalid log file path '$LogFilePath'; specify a filesystem file path."
    }
    return $resolvedPath
}

Function Initialize-GhesLogging {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [ValidatePattern('\S')]
        [string]$LogFilePath,

        [Parameter()]
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        [string]$LogLevel
    )

    $expandedLogPath = Resolve-GhesLogFilePath -LogFilePath $LogFilePath
    $logDirectory = Split-Path -Path $expandedLogPath -Parent
    if ([string]::IsNullOrWhiteSpace($logDirectory)) {
        throw "Unable to determine the log directory for path '$expandedLogPath'."
    }

    if (-not (Test-Path -LiteralPath $logDirectory -PathType Container -ErrorAction Stop)) {
        New-Item -Path $logDirectory -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    if (-not (Test-Path -LiteralPath $expandedLogPath -PathType Leaf -ErrorAction Stop)) {
        New-Item -Path $expandedLogPath -ItemType File -Force -ErrorAction Stop | Out-Null
    }

    $script:GhesLogFilePath = (Resolve-Path -LiteralPath $expandedLogPath -ErrorAction Stop).Path
    $script:GhesLogLevel = Resolve-GhesConfiguredLogLevel -RequestedLevel $LogLevel
    $script:GhesLogInitialized = $true
    [Environment]::SetEnvironmentVariable('GHES_LOG_FILE_PATH', $script:GhesLogFilePath, 'Process')
    [Environment]::SetEnvironmentVariable('GHES_LOG_LEVEL', $script:GhesLogLevel, 'Process')
    return $script:GhesLogFilePath
}

Function Get-GhesLogFilePath {
    [CmdletBinding()]
    param()

    if (-not $script:GhesLogInitialized -or [string]::IsNullOrWhiteSpace($script:GhesLogFilePath)) {
        Initialize-GhesLogging -LogFilePath (Resolve-GhesLogFilePath) | Out-Null
    }

    return $script:GhesLogFilePath
}

Function Write-GhesLogFileLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Line
    )

    $logFilePath = Get-GhesLogFilePath
    Add-Content -LiteralPath $logFilePath -Value $Line -Encoding UTF8 -ErrorAction Stop
}

Function Protect-GhesLogMessage {
    param([string]$Message)

    return [regex]::Replace($Message, '(?i)\bhttps?://[^\s''"<>]+', {
        param($match)
        $uri = $null
        if ([Uri]::TryCreate($match.Value, [UriKind]::Absolute, [ref]$uri)) {
            return '{0}://{1}{2}' -f $uri.Scheme, $uri.Authority, $uri.AbsolutePath
        }
        return '[redacted URL]'
    })
}

Function Write-AzLog {
    <#
    .SYNOPSIS
        Writes a log message with a timestamp and severity level.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $false)]
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        $Level = 'INFO',

        [Parameter(Mandatory = $false)]
        [System.ConsoleColor]$ForegroundColor
    )

    $colorMapping = @{
        'DEBUG' = 'Gray'
        'INFO'  = 'Green'
        'WARNING'  = 'Yellow'
        'ERROR' = 'Red'
    }

    if (-not $script:GhesLogInitialized) {
        Get-GhesLogFilePath | Out-Null
    }

    $normalizedLevel = [string]$Level
    $minimumRank = Get-GhesLogLevelRank -Level $script:GhesLogLevel
    $entryRank = Get-GhesLogLevelRank -Level $normalizedLevel
    $shouldEmit = $entryRank -ge $minimumRank
    if (-not $shouldEmit) {
        return
    }

    $formattedMessage = "[{0:u}] [{1}] {2}" -f [DateTime]::UtcNow, $normalizedLevel, (Protect-GhesLogMessage -Message $Message)
    $selectedColor = if ($PSBoundParameters.ContainsKey('ForegroundColor')) {
        $ForegroundColor
    }
    else {
        $colorMapping[$normalizedLevel]
    }

    Write-GhesLogFileLine -Line $formattedMessage

    Write-Host `
        -Object $formattedMessage `
        -ForegroundColor $selectedColor

    if ($normalizedLevel -eq 'ERROR') {
        throw $Message
    }
}

Function Start-GhesRunScope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Operation,

        [Parameter()]
        [hashtable]$Details
    )

    $startUtc = [DateTime]::UtcNow
    $runId = [guid]::NewGuid().ToString('N')
    $detailsText = $null
    if ($null -ne $Details -and $Details.Count -gt 0) {
        $detailsText = ($Details.GetEnumerator() |
            Sort-Object Name |
            ForEach-Object { "{0}='{1}'" -f $_.Key, [string]$_.Value }) -join ', '
    }

    if ([string]::IsNullOrWhiteSpace($detailsText)) {
        Write-AzLog "Run start: operation='$Operation', operation_run_id='$runId'."
    }
    else {
        Write-AzLog "Run start: operation='$Operation', operation_run_id='$runId', details=[$detailsText]."
    }

    return [pscustomobject]@{
        Operation = $Operation
        RunId = $runId
        StartUtc = $startUtc
    }
}

Function Stop-GhesRunScope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNull()]
        [object]$Scope,

        [Parameter()]
        [ValidateSet('Success', 'Failure')]
        [string]$Status = 'Success',

        [Parameter()]
        [string]$ErrorMessage
    )

    $elapsedSeconds = [Math]::Round(([DateTime]::UtcNow - $Scope.StartUtc).TotalSeconds, 1)
    if ($Status -eq 'Success') {
        Write-AzLog "Run end: operation='$($Scope.Operation)', operation_run_id='$($Scope.RunId)', status='Success', duration_seconds=$elapsedSeconds."
        return
    }

    if ([string]::IsNullOrWhiteSpace($ErrorMessage)) {
        Write-AzLog "Run end: operation='$($Scope.Operation)', operation_run_id='$($Scope.RunId)', status='Failure', duration_seconds=$elapsedSeconds." -Level WARNING
    }
    else {
        Write-AzLog "Run end: operation='$($Scope.Operation)', operation_run_id='$($Scope.RunId)', status='Failure', duration_seconds=$elapsedSeconds, error='$ErrorMessage'." -Level WARNING
    }
}

Function Write-FunctionFailureLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FunctionName,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $message = if ($null -ne $ErrorRecord.Exception) {
        $ErrorRecord.Exception.Message
    }
    else {
        [string]$ErrorRecord
    }

    $logMessage = "[{0:u}] [ERROR] {1} failed: {2}" -f [DateTime]::UtcNow, $FunctionName, (Protect-GhesLogMessage -Message $message)
    Write-GhesLogFileLine -Line $logMessage
    Write-Host -Object $logMessage -ForegroundColor Red
}

Export-ModuleMember -Function Resolve-GhesLogFilePath, Get-GhesLogFilePath, Initialize-GhesLogging, Write-AzLog, Write-FunctionFailureLog, Start-GhesRunScope, Stop-GhesRunScope
