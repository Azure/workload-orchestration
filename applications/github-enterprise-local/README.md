# Deploy GitHub Enterprise Server on Azure Local

Deploy a **GitHub Enterprise Server (GHES)** appliance on an **Azure Local** (Azure Stack HCI)
cluster through Azure **Workload Orchestration** (`Microsoft.Edge`).

`main.bicep` writes secrets to an existing Key Vault, publishes infrastructure and
post-configuration template specs, creates or updates a Workload Orchestration context, and
starts the two solution deployments. Template specs are published automatically in the deployment
subscription and resource group. Use `main.bicepparam` for the deployment inputs.

Both templates are embedded in `main.bicep`; supporting scripts and modules are included in
`BicepTemplates\ghes-all`. Keep that folder with the entry point when copying or deploying
the application.

## 1. What gets deployed

| Resource | Purpose |
|----------|---------|
| **Secrets in an existing Key Vault** | Stores the VM administrator password, management-console password, and two halves of the base64 license. Optional LDAP password and TLS material are stored when supplied. The vault itself is not created or reconfigured. |
| **Template specs** (`ghesspec` and `ghes-postconfig-spec`, version `1.0.0`) | Publish the infrastructure and post-configuration templates in the deployment subscription and resource group. |
| **Workload Orchestration context** | Creates `defaultContext` when `existingContextId` is blank, or updates the supplied context. |
| **Cloud target, two solution templates, and two solution deployments** | Associate the context with the `ghes-infrastructure` capability and deploy infrastructure before post-configuration. |
| **Gallery image** (`ghes-image`) | Imports the appliance VHDX from the cluster-local share. |
| **Logical network** | Creates the subnet, static IP pool, gateway route, and DNS configuration. |
| **Virtual machine** | Creates the Arc machine, NIC, one data disk, and Azure Local VM instance. The VM uses `StartIp` as its static IP. |
| **Key Vault role assignment** | Grants the Arc machine's managed identity Key Vault Secrets User at the vault scope after the infrastructure solution deployment, before post-configuration. |
| **Script storage account and private blob container** | Stores `post-config.sh` in the `scripts` container. The Run Command downloads it using an HTTPS, read-only blob SAS. |
| **Deployment scripts** | Upload the post-configuration script and add a short capability-propagation delay before creating the solution templates. Temporary script resources are cleaned up after execution. |
| **Arc Run Command** (`ghes-postconfig`) | Configures the appliance using settings, a Key Vault URI, and secret names. The on-box script retrieves secret values using the Arc machine's managed identity. |

Azure metadata resources use **`eastus`**, which is currently a variable in `main.bicep`, not a
deployment parameter. The template spec and solution template versions are both fixed at `1.0.0`.

### Context behavior

Leave `existingContextId = ''` to create `defaultContext` with the `ghes-infrastructure`
capability and a hierarchy named `line`.

When you supply an existing `Microsoft.Edge/contexts` resource ID, the template preserves its
capabilities and adds `ghes-infrastructure` if missing. It keeps existing hierarchies, or adds
`line` when none exist, and uses the last hierarchy for the cloud target. The context may be in
another resource group or subscription; deployment permissions must cover that scope too.

### Automatic cluster configuration

The embedded template reads the named cluster's `deploymentSettings/default` to resolve:

| Value | Resolution |
|-------|------------|
| Subnet CIDR | Derived from the first infrastructure network's gateway and subnet mask; supports `/8`, `/16`, and `/24` masks only. |
| DNS servers and gateway | Taken from the first infrastructure network. |
| Virtual switch | `ConvergedSwitch(<first-host-network-intent-name-in-lowercase>)`. |
| GHES hostname | `githubenterpriselocal.<domainFqdn>` from the first scale unit's deployment data. |
| Custom location | Resource ID constructed as `<clusterName>-customlocation` in the solution's resource group. This is a naming convention, not a deployment-settings lookup. |

The cluster and conventionally named custom location must be available in the resource group
where the infrastructure is deployed. IP pool endpoints are **not** auto-resolved.

For a different VLAN, subnet, switch, DNS,
gateway, custom location, or hostname, edit the corresponding variables in `main.bicep`
(see [Section 5](#5-template-controlled-settings)).

## 2. Files and prerequisites

| File | Description |
|------|-------------|
| `main.bicep` | Entry point containing both deployment templates and the Workload Orchestration resources. |
| `main.bicepparam` | Sample inputs; reads required passwords and license, plus optional LDAP/TLS secrets, from environment variables. |
| `BicepTemplates\ghes-all\post-config.sh` | Appliance configuration script; loaded at build time, uploaded to private blob storage, and executed by Arc Run Command. Retrieves secrets from Key Vault on-box. |
| `BicepTemplates\ghes-all\upload-post-config.sh` | Build-time script executed by an Azure deployment script to upload the appliance script. No manual upload is required. |
| `BicepTemplates\ghes-all\update-context.bicep` | Module for updating an existing context. Required at build time even when creating a new context. |
| `BicepTemplates\ghes-all\key-vault-secrets.bicep` | Module for writing required and supplied optional secrets to the existing vault. |
| `BicepTemplates\ghes-all\key-vault-rbac.bicep` | Module for granting the provisioned Arc machine access to vault secrets. |

Before deploying, have:

- **Azure CLI and Bicep tooling:** run `az --version` and `az bicep install`.
- The complete folder layout above, including all supporting scripts and modules.
- An Arc-connected **Azure Local cluster** with `deploymentSettings/default` and its custom location.
- The **GHES appliance VHDX** copied to a cluster-accessible path, such as
  `C:\ClusterStorage\<share>\<github-enterprise-image>.vhdx`.
- The full resource ID of the cluster's **storage container** for the image and VM configuration.
- An available **static IP range** compatible with the resolved subnet, and enough cluster capacity
  for the requested CPU, memory, and disks.
- A valid **GHES `.ghl` license**, VM administrator password, and management-console password.
- An existing **RBAC-enabled Key Vault** in the same Entra tenant, with template deployment
  enabled (`enabledForTemplateDeployment = true`). It may be in another resource group or
  subscription. Supply its full ARM resource ID as `KeyVaultResourceId`.
- Deployment permissions as described below, including access to an existing context's scope
  when applicable.
- The required Azure resource providers registered, including `Microsoft.Edge`,
  `Microsoft.AzureStackHCI`, `Microsoft.HybridCompute`, `Microsoft.ExtendedLocation`,
  `Microsoft.KeyVault`, `Microsoft.Resources`, and `Microsoft.Storage`.
- Outbound HTTPS access from the appliance to the script storage account and Key Vault,
  permitted by their network settings, and network access from your client to GHES. Blob
  anonymous access is disabled, but the script storage account uses a public endpoint.
- A working Arc managed identity/HIMDS service on the appliance, plus `curl`, `jq`, and GNU
  `timeout`. Custom TLS also requires `openssl`.
- For optional LDAP, existing directory accounts/groups and network access to the domain
  controller. For custom TLS, a PEM certificate/full chain and its unencrypted RSA private key.

### Deployment permissions

| Operation | Access to arrange |
|-----------|-------------------|
| Deploy `main.bicep` | The signed-in Azure CLI identity needs permission to create template specs, deployment scripts, and Workload Orchestration resources, and read cluster deployment settings in the deployment RG. |
| Write secrets and assign vault access | The entry-point identity needs vault read access, ARM secret-resource write access, and `Microsoft.Authorization/roleAssignments/write` at the vault scope, plus permission to create nested deployments in the vault's resource group/subscription. Contributor alone does not grant role-assignment write access. |
| Update an existing context | The entry-point deployment identity needs read and update access in that context's resource group/subscription. |
| Deploy solutions through Workload Orchestration | The downstream deployment identity needs template-spec read access, infrastructure/post-configuration resource deployment permissions, and access to the cluster settings and referenced resources. |
| Resolve the VM administrator password reference | The identity executing the infrastructure deployment needs `Microsoft.KeyVault/vaults/deploy/action` at the vault scope, or inherited from its RG/subscription. |
| Read post-configuration secrets on-box | The template grants the Arc machine identity Key Vault Secrets User. The appliance also needs network access to the vault; authorization propagation is retried by the script. |

The existing vault must already have template deployment and RBAC authorization enabled;
the template does not change those settings. The downstream Workload Orchestration deployment
identity is separate from the appliance's system-assigned identity. Confirm the deployment
identity and its permissions before deploying.

ARM secret references are different from direct data-plane secret reads. A blanket
**Key Vault Secrets Officer** assignment is not the prerequisite for ARM secret retrieval.
Owner and Contributor include the ARM deployment action at their assigned scope; custom roles
must include it explicitly. See [Key Vault deployment permissions](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/key-vault-parameter#grant-deployment-access-to-the-secrets).

## 3. Step-by-step deployment

Run these PowerShell commands from this folder. Keep the same session open through deployment
so Bicep can read the environment variables.

### Step 1 - Sign in and select the deployment resource group

```powershell
az login
az account set --subscription "<your-subscription-id>"

$deploymentResourceGroup = "<deployment-resource-group>"
$deploymentName = "ghes-main"
```

Use an existing resource group containing the Azure Local cluster and expected custom location,
unless you have explicitly adapted the template's resource resolution.

### Step 2 - Prepare the passwords and license

Read passwords without displaying them or putting literal passwords in command history:

```powershell
$env:GHES_ADMIN_PASSWORD = [System.Net.NetworkCredential]::new(
  '', (Read-Host "VM administrator password" -AsSecureString)
).Password

$env:GHES_MGMT_CONSOLE_PASSWORD = [System.Net.NetworkCredential]::new(
  '', (Read-Host "GHES management-console password" -AsSecureString)
).Password

$env:GHES_LICENSE_B64 = [Convert]::ToBase64String(
  [IO.File]::ReadAllBytes("C:\path\to\your.ghl")
)
```

Encode the original license bytes without editing the file. The template splits the resulting
base64 string into two Key Vault secrets to accommodate Key Vault's 25,600-character limit per
secret. The complete string must be no longer than **51,200 characters**. The appliance script
requires both protected halves, concatenates part 1 followed by part 2, and decodes the combined
string once. You still supply only the full `GHES_LICENSE_B64` value locally.

The parameter file uses `readEnvironmentVariable(..., '')`: an unset variable becomes an
empty string, **not** a prompt or an automatic validation error. Set all three before deploying.
Passwords and the license are secure Bicep inputs; they are not written into the parameter file.

If configuring LDAP, also set the bind-account password in the same session:

```powershell
$env:GHES_LDAP_BIND_PASSWORD = [System.Net.NetworkCredential]::new(
  '', (Read-Host "LDAP bind-account password" -AsSecureString)
).Password
```

For custom TLS, base64-encode the PEM files without modifying their contents:

```powershell
$env:GHES_TLS_CERTIFICATE_B64 = [Convert]::ToBase64String(
  [IO.File]::ReadAllBytes("C:\path\to\certificate-chain.pem")
)
$env:GHES_TLS_PRIVATE_KEY_B64 = [Convert]::ToBase64String(
  [IO.File]::ReadAllBytes("C:\path\to\private-key.pem")
)
# Optional trusted CA/chain, processed only when custom TLS is configured.
$env:GHES_TLS_CA_B64 = [Convert]::ToBase64String(
  [IO.File]::ReadAllBytes("C:\path\to\ca.pem")
)
```

Each TLS base64 value must be at most 24,000 characters; the LDAP password is limited to
4,096 characters and must not contain carriage returns or newlines. Leave optional environment
variables unset when not configuring those features.

### Step 3 - Edit `main.bicepparam`

Replace every `<...>` placeholder with your environment's values:

| Input group | Values to review |
|-------------|------------------|
| Context | Leave `existingContextId` blank for the default context, or provide a full existing context resource ID. |
| Cluster and image | `clusterName`, `LocalSharePath`, `StoragePathId`. |
| Network | `LogicalNetworkName`, `StartIp`, `EndIp`. `StartIp` is also the appliance IP. |
| VM | `VmName`, `AdminUsername`, `CPU`, `Memory`, `DiskSizeGB`. One data disk is created. |
| Key Vault | `KeyVaultResourceId`: full resource ID of the existing vault. |
| LDAP (optional) | Supply `DomainController`, `LdapBaseDomainName`, `GHESAdminUsername`, `GHESAdminPassword`, and `LdapUserGroups` together. Optionally set `LdapAdminGroup`; `LdapMethod` defaults to `SSL` (636), or use `Plain` (389). |
| TLS (optional) | Supply `TlsCertificateBase64` and `TlsPrivateKeyBase64` together through their environment variables. `TlsCaBase64` is optional and requires custom TLS. |
| SSH (optional) | `SshPublicKey`: one OpenSSH public key. |

The sample supplies **16 vCPUs, 32 GB RAM, and one 500 GB data disk**. CPU, memory, and disk
size are sample values, not defaults in `main.bicep`; all three sizing inputs are required.

Use only the public parameters listed in Section 4. Template-spec names, versions, and
deployment-scope overrides are not parameter-file inputs.

### Step 4 - Deploy

Check that the secrets are set, the license is decodable and within the size limit, and no
sample placeholders remain:

```powershell
foreach ($name in 'GHES_ADMIN_PASSWORD', 'GHES_MGMT_CONSOLE_PASSWORD', 'GHES_LICENSE_B64') {
  if ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable($name))) {
    throw "$name is empty or unset."
  }
}
if ($env:GHES_LICENSE_B64.Length -gt 51200) {
  throw "The base64 license exceeds the two-secret size limit."
}
[void][Convert]::FromBase64String($env:GHES_LICENSE_B64)
if ((Get-Content ".\main.bicepparam" -Raw) -match '<[^>]+>') {
  throw "Replace the placeholders in main.bicepparam before deploying."
}
```

Validate the resource-group deployment before creating resources:

```powershell
az deployment group validate `
  --resource-group $deploymentResourceGroup `
  --template-file ".\main.bicep" `
  --parameters ".\main.bicepparam" `
  --only-show-errors `
  --output none
if ($LASTEXITCODE -ne 0) { throw "Deployment validation failed." }
```

Validation compiles the supporting files and checks the entry-point deployment. It is not a
test of the downstream Workload Orchestration deployment or appliance configuration.

Then deploy:

```powershell
az deployment group create `
  --name $deploymentName `
  --resource-group $deploymentResourceGroup `
  --template-file ".\main.bicep" `
  --parameters ".\main.bicepparam"
```

After the command returns, remove the sensitive environment variables from your session:

```powershell
@(
  'GHES_ADMIN_PASSWORD', 'GHES_MGMT_CONSOLE_PASSWORD', 'GHES_LICENSE_B64',
  'GHES_LDAP_BIND_PASSWORD', 'GHES_TLS_CERTIFICATE_B64',
  'GHES_TLS_PRIVATE_KEY_B64', 'GHES_TLS_CA_B64'
) | ForEach-Object { Remove-Item -LiteralPath "Env:\$_" -ErrorAction SilentlyContinue }
```

### Step 5 - Check the deployment and appliance

Check the entry-point deployment and its outputs:

```powershell
az deployment group show `
  --resource-group $deploymentResourceGroup `
  --name $deploymentName `
  --query "{state:properties.provisioningState, outputs:properties.outputs}"
```

The entry point returns:

| Output | Meaning |
|--------|---------|
| `keyVaultResourceId` | Existing Key Vault containing required and supplied optional secrets. |
| `keyVaultUri` | URI of that vault. |
| `infrastructureTemplateSpecVersionId` | Published infrastructure template-spec version resource ID. |
| `postConfigTemplateSpecVersionId` | Published post-configuration template-spec version resource ID. |
| `infrastructureSolutionDeploymentId` | Infrastructure solution deployment to monitor. |
| `postConfigSolutionDeploymentId` | Post-configuration solution deployment to monitor. |
| `runCommandResourceId` | Arc Run Command resource ID. |
| `contextResourceId` | Created or reused context resource ID. |

Inspect both solution deployments in the portal. Post-configuration depends on completion of
the infrastructure solution deployment and the deferred Key Vault role assignment. Once the
Arc Run Command exists, inspect its execution separately:

```powershell
$runCommandId = az deployment group show `
  --resource-group $deploymentResourceGroup `
  --name $deploymentName `
  --query properties.outputs.runCommandResourceId.value --output tsv

az rest --method get `
  --url "https://management.azure.com${runCommandId}?api-version=2024-07-10&`$expand=instanceView" `
  --query "{provisioningState:properties.provisioningState, execution:properties.instanceView}"
```

Wait for `execution.executionState` to be **`Succeeded`** and `execution.exitCode` to be **`0`**.
If the command is not created yet, keep monitoring the solution deployments; if it is pending
or running, check again later. Review execution output and errors, including `verify FAIL` or
`WARNING` messages: endpoint verification failures are non-fatal by default.

The infrastructure template also defines `imageId`, `logicalNetworkId`, `machineId`, and
`resolved*` outputs for the custom location, gateway, CIDR, DNS, switch, domain, and VM name.
These belong to the infrastructure deployment, not the eight top-level outputs above.

After post-configuration succeeds and DNS is configured, browse to
`https://githubenterpriselocal.<your-domain>`. The management-console port is `8443`.
DNS records and Active Directory objects must be created separately. LDAP authentication is
configured only when the complete LDAP input set is supplied. Subdomain isolation is disabled
by default; enabling it also requires the appropriate wildcard DNS and certificate coverage.

## 4. Deployment parameter reference

These are the public parameters accepted by **`main.bicep`**. Required parameters have no
template defaults. Optional strings default to `''`, except `LdapMethod`, which defaults to
`SSL`. Values shown in the sample column are from `main.bicepparam`.

| Parameter | Required | Sample value | Description |
|-----------|----------|--------------|-------------|
| `existingContextId` | No | `''` | Full existing `Microsoft.Edge/contexts` resource ID. Blank creates `defaultContext`. |
| `clusterName` | Yes | Placeholder | Azure Local cluster used for deployment-settings resolution. |
| `LocalSharePath` | Yes | Placeholder | Cluster-local path to the source GHES VHDX. |
| `StoragePathId` | Yes | Placeholder | Full Azure Local storage container resource ID for the image and VM configuration. |
| `LogicalNetworkName` | Yes | Placeholder | Name of the logical network to create. |
| `StartIp` | Yes | Placeholder | Static IP for GHES and first address in the workload IP pool. |
| `EndIp` | Yes | Placeholder | Last address in the workload IP pool. |
| `VmName` | Yes | Placeholder | VM and Arc machine name; also used for the NIC name and data disk naming. |
| `AdminUsername` | Yes | Placeholder | VM administrator username. |
| `AdminPassword` | Yes, secure | `GHES_ADMIN_PASSWORD` environment variable | VM administrator password, stored as `ghes-admin-password` in Key Vault. |
| `CPU` | Yes | `16` | vCPU count; allowed values are `4`, `8`, `16`, or `32`. |
| `Memory` | Yes | `32768` | Memory in MB, from `32768` to `131072` (32-128 GB). |
| `DiskSizeGB` | Yes | `500` | Size of the single data disk in GB; minimum `500`. |
| `KeyVaultResourceId` | Yes | Placeholder ARM resource ID | Existing RBAC-enabled vault in the same Entra tenant; minimum input length `80`. |
| `GithubManagementConsolePassword` | Yes, secure | `GHES_MGMT_CONSOLE_PASSWORD` environment variable | Console password, stored as `ghes-mgmt-console-password` in Key Vault. |
| `LicenseBase64` | Yes, secure | `GHES_LICENSE_B64` environment variable | Base64 of the original `.ghl` file, stored as `ghl-license-part1` and `ghl-license-part2`. |
| `DomainController` | No | `''` | LDAP server DNS hostname without a scheme or port. Required with the other LDAP connection inputs. |
| `LdapBaseDomainName` | No | `''` | LDAP search-base distinguished name, e.g. `DC=corp,DC=contoso,DC=com`; may include an OU prefix. |
| `GHESAdminUsername` | No | `''` | LDAP bind-account UPN or full distinguished name; not the VM or Management Console username. |
| `GHESAdminPassword` | No, secure | `GHES_LDAP_BIND_PASSWORD` environment variable | LDAP bind-account password, maximum `4096` characters. |
| `LdapUserGroups` | No | `''` | Comma-separated LDAP groups allowed to sign in; required when configuring LDAP. |
| `LdapAdminGroup` | No | `''` | Optional LDAP site-admin group. |
| `LdapMethod` | No | `SSL` | `SSL` uses port `636`; `Plain` uses `389`. |
| `TlsCertificateBase64` | No, secure | `GHES_TLS_CERTIFICATE_B64` environment variable | Base64 PEM certificate/full chain; maximum `24000` characters. Supply with the private key. |
| `TlsPrivateKeyBase64` | No, secure | `GHES_TLS_PRIVATE_KEY_B64` environment variable | Base64 unencrypted RSA private key; maximum `24000` characters. Supply with the certificate. |
| `TlsCaBase64` | No, secure | `GHES_TLS_CA_B64` environment variable | Base64 PEM CA/chain; maximum `24000` characters, processed only with custom TLS. |
| `SshPublicKey` | No | `''` | One OpenSSH public key to upload to the appliance. |

## 5. Template-controlled settings

The following are **variables in `main.bicep`, not `.bicepparam` inputs**. When changing a
previously published solution configuration, also follow the versioning guidance in Section 6.

| Setting | Current value / behavior |
|---------|--------------------------|
| `Location` | `eastus`. |
| `cloudTargetName` / `infraCapabilityName` | `cloud-target` / `ghes-infrastructure`. |
| `contextName` / `contextHierarchyName` | `defaultContext` / `line` for new contexts or missing hierarchies. |
| `ghesSolutionTemplateName` / `ghesSolutionTemplateVersionName` | `ghes-solution-template` / `1.0.0`. |
| `ghesSpecName` / `ghesSpecVersion` | `ghesspec` / `1.0.0`; published in the current deployment scope. |
| `ghesPostConfigSolutionTemplateName` / `ghesPostConfigSolutionTemplateVersionName` | `ghes-postconfig-template` / `1.0.0`. |
| `ghesPostConfigSpecName` / `ghesPostConfigSpecVersion` | `ghes-postconfig-spec` / `1.0.0`; published in the current deployment scope. |
| `VmImageName` / `CreateImage` / `ExistingImageResourceId` | `ghes-image` / `true` / `''`. |
| `CustomLocationId` | `''`; uses the `<clusterName>-customlocation` convention. |
| `IpAllocationMethod` / `Vlan` | `Static` / `0` (untagged). |
| `AddressPrefix` / `VmSwitchName` / `DefaultGateway` | `''`; resolved from deployment settings. |
| `DnsServers` | `[]`; resolved from deployment settings. |
| `GithubHostName` / `GithubHostLabel` | `''` / `githubenterpriselocal`; combines the label with the cluster domain. |
| `SubdomainIsolation` / `SignupEnabled` / `PublicPages` | `false` / `false` / `false`. |
| `ManagePort` | `8443`. |
| `ApplyTimeoutMinutes` / `ReadyTimeoutMinutes` | `180` / `30`. These entry-point values override the embedded template's defaults. |
| `SkipApply` / `AsyncExecution` | `false` / `false`; Run Command provisioning waits for script completion by default. |
| `Verify` / `VerifyStrict` | `true` / `false`; passed to the Run Command as `GHES_VERIFY` and `GHES_VERIFY_STRICT`. |
| `LdapUid` | `sAMAccountName`. |
| `RunCommandName` | `ghes-postconfig`. |

The script SAS starts five minutes before the post-configuration template's base timestamp
and expires one day and 15 minutes after it. The timestamp defaults to deployment evaluation
time and is also used to trigger the script upload on a subsequent post-configuration deployment.

### Appliance post-configuration behavior

`post-config.sh` runs as root on the appliance. It validates inputs, obtains an Arc managed
identity token through HIMDS, retrieves required and requested optional secrets from Key Vault,
reconstructs the license, and:

1. Uploads the license and console password through `/manage/v1/config/init`. HTTP `202` or
   HTTP `400` reporting an already-set password allows it to continue. Otherwise it tries
   `/setup/api/start`, accepting HTTP `200`, `201`, `202`, or an already-set-password response.
2. Waits for authenticated Manage API access and for any initial `ghe-config-apply` to settle.
3. Stages hostname, subdomain isolation, signup, public Pages, and optional LDAP settings,
   verifies the persisted settings, and uploads an optional SSH public key.
4. Unless `SkipApply` is true, runs the first `ghe-config-apply`, verifies settings, installs
   optional TLS material, and disables cloud-init.
5. Runs a second `ghe-config-apply`, verifies settings and any supplied TLS leaf certificate,
   runs `ghe-config-check --error-checks-only` if available, and checks web/management endpoints.

The apply log is written to
`/data/user/common/ghe-config-apply.<UTC-timestamp>.log` on the appliance. Log contents and API
response bodies are suppressed from Run Command output. Temporary license, password, TLS,
token, and API-response files are removed on exit with `rm -f`.

`Verify = true` and `VerifyStrict = false` are passed from `main.bicep`. Endpoint-check failures
therefore produce warnings rather than a failed Run Command. Settings verification, supplied
TLS certificate verification, and blocking configuration checks remain fatal. To make endpoint
checks fatal too, set the `VerifyStrict` variable to `true` and publish a new solution version.
Review health-check output and verify client access to GHES.

`SkipApply = true` still performs initialization, waits for readiness, stages and verifies
settings, and uploads a supplied SSH key. It is **not** a no-change dry run; it skips both
explicit applies, TLS installation, cloud-init disablement, and the final checks.

## 6. Redeployment and troubleshooting

### Publish configuration updates

Solution-template versions use `@onlyIfNotExists()`: deploying the same version does not
overwrite its configuration. For changed inputs, settings, or scripts, increment the
solution-template and template-spec versions, then redeploy. Keep all four version variables
aligned: `ghesSolutionTemplateVersionName`, `ghesSpecVersion`,
`ghesPostConfigSolutionTemplateVersionName`, and `ghesPostConfigSpecVersion`.

### Reuse an existing image

To avoid importing the VHDX again, change **`var CreateImage = false` in `main.bicep`**.
Leave `ExistingImageResourceId = ''` to reference `VmImageName` in the infrastructure resource
group, or set that variable to the full ID of an existing gallery image.

These cannot be set in `main.bicepparam`. `LocalSharePath` remains a required entry-point input
even when image creation is disabled. Keep resource names consistent when updating an existing
deployment; the default names do not distinguish multiple independent GHES instances in one RG.

### Reconfigure an initialized appliance

If post-config runs again, it attempts initialization and accepts an already-set-password
response before continuing to authenticated readiness checks, settings, and applies.
**This is not a password-rotation or license-update workflow**: an already-initialized
response does not confirm that a new password or license was installed.

Keep `GithubManagementConsolePassword` aligned with the appliance's current console password.
Changing the parameter updates the vault secret but does not guarantee a console-password
change on an initialized appliance. Use the supported GHES administration workflow for password
rotation or license changes before rerunning with the matching inputs.

### Common issues

| Symptom | Check / action |
|---------|----------------|
| Build reports a missing script or module | Keep both scripts and all three Bicep modules under `BicepTemplates\ghes-all` in the documented folder structure. |
| Parameter is not recognized | Use `main.bicepparam` and the public inputs in Section 4. Former override and template-spec parameters are now variables or inferred from deployment scope. |
| Context update fails | Check the full `existingContextId`, permissions at that context's scope, and availability of the context module. |
| Cluster or custom location is not found | Check the deployment resource group, `clusterName`, `deploymentSettings/default`, and the `<clusterName>-customlocation` convention. Change `CustomLocationId` in the template if needed. |
| Subnet or networking values are empty or incorrect | Auto-derived CIDR supports only `/8`, `/16`, and `/24`. Set the `AddressPrefix` variable explicitly for other masks; review the DNS, gateway, switch, and VLAN variables for your network. |
| Password or license is empty | Set all three environment variables in the same PowerShell session used for deployment. Their parameter-file fallbacks are empty strings. |
| Key Vault lookup or secret-reference failure | Check the full existing `KeyVaultResourceId`, same-tenant scope, RBAC mode, template-deployment setting, ARM secret write permissions, and downstream deployment identity's `Microsoft.KeyVault/vaults/deploy/action` permission. |
| Deferred vault role assignment fails | Check entry-point `Microsoft.Authorization/roleAssignments/write` permission at the vault and that the infrastructure deployment created the named Arc machine with a managed identity. |
| Post-config cannot retrieve vault secrets | Check Arc HIMDS, appliance-to-vault connectivity, vault network rules, and the Arc identity's Key Vault Secrets User assignment. The script retries authorization-propagation failures. |
| Template spec or solution deployment fails | Inspect the entry-point deployment operations and Workload Orchestration solution status. The spec is published automatically; there is no external spec location to configure. |
| ARM deployment succeeds but GHES is not ready | Inspect both solution deployments and the Run Command execution state and exit code. `AsyncExecution` defaults to `false`, but endpoint checks are non-fatal by default. |
| Script download fails | Check appliance HTTPS access to the storage account, successful blob upload, and SAS validity. A later rerun after SAS expiry requires a fresh post-configuration deployment to generate a new URI. |
| Post-config times out | Review Run Command errors and on-box apply logs. If needed, increase `ApplyTimeoutMinutes` (per apply) or `ReadyTimeoutMinutes` and publish a new post-configuration version. There are two apply passes. |
| Initialization fails or readiness never completes on redeployment | Verify that the supplied console password matches the initialized appliance. Initialization accepts an already-set-password response; otherwise it attempts the legacy endpoint before failing. |
| Changed inputs or settings do not take effect | Existing solution-template versions are not overwritten. Increment the solution-template and template-spec versions as described above. |
| Optional LDAP or TLS configuration fails | Supply the complete LDAP connection set or both TLS certificate/key values. Confirm directory connectivity, account/group existence, and valid matching PEM material. |
| Run Command succeeds but health checks report failures | Endpoint checks are non-fatal by default. Read `verify FAIL` / `WARNING` output and the appliance apply log; confirm DNS and client access separately. |
| GHES hostname does not resolve | Create the required DNS records pointing to `StartIp`; hostname configuration does not create DNS records. |
