[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# Regenerate only the embedded payloads. ArmTemplates\main.json is the original reference.
$templates = @(
    @{ Source = 'BicepTemplates\ghes-all\ghes.bicep'; Output = 'ArmTemplates\ghes-infrastructure.json' }
    @{ Source = 'BicepTemplates\ghes-post-config\post-config.bicep'; Output = 'ArmTemplates\ghes-post-config.json' }
)

foreach ($template in $templates) {
    az bicep build --file (Join-Path $PSScriptRoot $template.Source) --outfile (Join-Path $PSScriptRoot $template.Output) --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "Bicep compilation failed: $($template.Source)"
    }
}
