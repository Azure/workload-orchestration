#requires -Version 7.0
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$tempDirectory = Join-Path ([IO.Path]::GetTempPath()) "ghes-template-tests-$([guid]::NewGuid())"
New-Item -ItemType Directory $tempDirectory | Out-Null

function Assert-True([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Get-NormalizedJson($Value) {
    if ($Value -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in ($Value.Keys | Sort-Object)) {
            if ($key -ne 'metadata') { $result[$key] = Get-NormalizedJson $Value[$key] }
        }
        return $result
    }
    if ($Value -is [System.Collections.IList]) {
        return ,@($Value | ForEach-Object { Get-NormalizedJson $_ })
    }
    return $Value
}

try {
    $builds = @(
        @{ Source = 'BicepTemplates\ghes-all\ghes.bicep'; Output = 'ghes-infrastructure.json' }
        @{ Source = 'BicepTemplates\ghes-post-config\post-config.bicep'; Output = 'ghes-post-config.json' }
        @{ Source = 'main.bicep'; Output = 'main.json' }
    )
    foreach ($build in $builds) {
        $output = Join-Path $tempDirectory $build.Output
        az bicep build --file (Join-Path $PSScriptRoot $build.Source) --outfile $output --only-show-errors
        Assert-True ($LASTEXITCODE -eq 0) "Compilation failed: $($build.Source)"
        # The entry point is compiled only in this temporary directory, not over the ARM reference.
        if ($build.Source -eq 'main.bicep') { continue }
        $actual = Get-NormalizedJson (Get-Content $output -Raw | ConvertFrom-Json -AsHashtable)
        $expected = Get-NormalizedJson (Get-Content (Join-Path $PSScriptRoot "ArmTemplates\$($build.Output)") -Raw | ConvertFrom-Json -AsHashtable)
        Assert-True (($actual | ConvertTo-Json -Depth 100 -Compress) -ceq ($expected | ConvertTo-Json -Depth 100 -Compress)) "Stale ARM artifact: $($build.Output). Run Build-Templates.ps1."
    }

    $main = Get-Content (Join-Path $tempDirectory 'main.json') -Raw | ConvertFrom-Json -AsHashtable
    $resources = $main.resources
    $infrastructure = Get-Content (Join-Path $tempDirectory 'ghes-infrastructure.json') -Raw | ConvertFrom-Json -AsHashtable
    $postConfig = Get-Content (Join-Path $tempDirectory 'ghes-post-config.json') -Raw | ConvertFrom-Json -AsHashtable

    foreach ($stage in @(
        @{ Spec = 'ghesSpecVersionResource'; Solution = 'ghesSolutionVersion'; Deployment = 'ghesDeployment'; Payload = $infrastructure }
        @{ Spec = 'ghesPostConfigSpecVersionResource'; Solution = 'ghesPostConfigSolutionVersion'; Deployment = 'ghesPostConfigDeployment'; Payload = $postConfig }
    )) {
        Assert-True ($resources[$stage.Spec].properties.Contains('mainTemplate')) "Missing embedded spec payload: $($stage.Spec)"
        Assert-True ($resources[$stage.Solution].dependsOn -contains $stage.Spec) "Solution version does not wait for spec publication: $($stage.Solution)"
        Assert-True ($resources[$stage.Deployment].dependsOn -contains $stage.Solution) "Solution deployment does not wait for its version: $($stage.Deployment)"
        Assert-True ($resources[$stage.Solution]['@options'].Contains('onlyIfNotExists')) "WO solution version must remain create-only: $($stage.Solution)"
        $configs = $resources[$stage.Solution].properties.configurations.configs
        foreach ($name in $configs.Keys) {
            Assert-True ($stage.Payload.parameters.Contains($name)) "Unknown template-spec input: $($stage.Solution)/$name"
        }
        foreach ($parameter in $stage.Payload.parameters.GetEnumerator()) {
            if (-not $parameter.Value.Contains('defaultValue')) {
                Assert-True ($configs.Contains($parameter.Key)) "Missing template-spec input: $($stage.Solution)/$($parameter.Key)"
            }
        }
    }
    Assert-True ($resources.ghesDeployment.dependsOn -contains 'keyVaultSecrets') 'Infrastructure must wait for secret seeding.'
    Assert-True ($resources.deferredKeyVaultRbac.dependsOn -contains 'ghesDeployment') 'RBAC must wait for the WO-created machine identity.'
    Assert-True ($resources.ghesPostConfigDeployment.dependsOn -contains 'deferredKeyVaultRbac') 'Post-config must wait for Key Vault RBAC.'
    Assert-True ($resources.keyVault.existing -eq $true) 'The supplied Key Vault must not be recreated.'
    Assert-True ($resources.cloudTarget.dependsOn -contains 'updateExistingContext') 'Target creation must wait for context updates.'

    foreach ($secret in @('AdminPassword', 'GithubManagementConsolePassword', 'LicenseBase64', 'GHESAdminPassword', 'TlsCertificateBase64', 'TlsPrivateKeyBase64', 'TlsCaBase64')) {
        Assert-True ($main.parameters[$secret].type -eq 'secureString') "Input must remain secure: $secret"
    }
    foreach ($solution in @('ghesSolutionVersion', 'ghesPostConfigSolutionVersion')) {
        $configs = $resources[$solution].properties.configurations.configs
        foreach ($secret in @('AdminPassword', 'GithubManagementConsolePassword', 'LicenseBase64', 'GHESAdminPassword', 'TlsCertificateBase64', 'TlsPrivateKeyBase64', 'TlsCaBase64')) {
            Assert-True (-not $configs.Contains($secret)) "Secret value must not be stored in WO configuration: $solution/$secret"
        }
    }

    $vm = @($infrastructure.resources | Where-Object type -eq 'Microsoft.Resources/deployments')[0]
    Assert-True ($null -ne $vm.properties.parameters.AdminPassword.reference.keyVault.id) 'VM password must use an ARM Key Vault secret reference.'
    $runCommand = @($postConfig.resources | Where-Object type -eq 'Microsoft.HybridCompute/machines/runCommands')[0]
    Assert-True ($null -ne $runCommand.properties.source.scriptUri) 'Post-config must download the published script.'
    Assert-True (-not $runCommand.properties.Contains('protectedParameters')) 'Post-config must fetch secrets using managed identity, not receive secret values.'
    $storage = @($postConfig.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts')[0]
    Assert-True ($storage.properties.allowBlobPublicAccess -eq $false) 'Script storage must disallow anonymous blob access.'

    $armSample = Get-Content (Join-Path $PSScriptRoot 'ArmTemplates\main.parameters.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($name in $armSample.parameters.Keys) {
        Assert-True ($main.parameters.Contains($name)) "ARM sample contains an unknown parameter: $name"
    }
    foreach ($parameter in $main.parameters.GetEnumerator()) {
        if (-not $parameter.Value.Contains('defaultValue')) {
            Assert-True ($armSample.parameters.Contains($parameter.Key)) "ARM sample is missing a required parameter: $($parameter.Key)"
        }
    }
    Write-Output 'PASS: source/artifact parity, automatic publication, dependency ordering, secure inputs and parameter contracts.'
}
finally {
    foreach ($file in @('ghes-infrastructure.json', 'ghes-post-config.json', 'main.json')) {
        $path = Join-Path $tempDirectory $file
        if (Test-Path $path) { Remove-Item -LiteralPath $path }
    }
    Remove-Item -LiteralPath $tempDirectory
}
