# Deploy GitHub Enterprise Server on Azure Local

Deploy the GHES stack through Azure Workload Orchestration with **one deployment command**:
`az deployment group create` against `main.bicep`. There is no separate `az ts create`
or second deployment to run.

## What gets deployed

The entry point follows the flow in `ArmTemplates/main.json`:

1. Publish the infrastructure and post-configuration template specs in the deployment resource group.
2. Write the VM password, Management Console password and two license parts to an **existing Key Vault**.
   Optional LDAP and TLS secrets are written only when supplied.
3. Create a Workload Orchestration context, or update the supplied context to include the GHES
   capability while retaining its location, tags, capabilities and hierarchies. Create the cloud target.
4. Deploy the infrastructure solution: gallery image, logical network, one data disk, Arc machine
   with a system-assigned identity, NIC and VM instance. The VM password is retrieved using an
   ARM Key Vault secret reference rather than stored in the solution configuration.
5. After the infrastructure solution succeeds, grant the Arc machine identity **Key Vault Secrets User**
   on the existing vault.
6. Deploy the post-configuration solution: upload the script to a non-public blob container and run
   it on the appliance through Azure Arc Run Command. The script fetches secrets using the Arc identity,
   initializes GHES, configures settings and performs two blocking configuration-apply passes.
   LDAP, TLS and SSH-key configuration are optional.

These are two **sequenced internal solution deployments**, not two commands for the operator.
By default the parent deployment waits for post-configuration to finish.

The cluster, its storage container/custom location, the existing Key Vault, AD accounts/groups and
DNS records are prerequisites; they are not provisioned by this template.

## Files

| File | Purpose |
|------|---------|
| `main.bicep` | Single deployment entry point; publishes template specs and sequences both WO solutions and RBAC. |
| `main.params.bicepparam` | Editable sample parameters; reads secrets from environment variables. |
| `BicepTemplates/ghes-all/ghes.bicep`, `vm.bicep` | Infrastructure template-spec source and VM module. |
| `BicepTemplates/ghes-all/post-config.sh` | On-appliance script, including Key Vault secret retrieval and optional LDAP/TLS setup. |
| `BicepTemplates/ghes-post-config/` | Post-config template-spec source and script-upload helper. |
| `BicepTemplates/modules/` | Cross-resource-group Key Vault secret/RBAC and existing-context modules. |
| `ArmTemplates/ghes-infrastructure.json`, `ghes-post-config.json` | Checked-in template-spec payloads loaded by `main.bicep`; no pre-build needed for deployment. |
| `ArmTemplates/main.json`, `main.parameters.json` | Original ARM reference and its parameter sample; preserved unchanged. |
| `Build-Templates.ps1` | Maintainer-only local compilation of the two template-spec payloads after source edits. |
| `Test-Templates.ps1` | Local compilation, source/artifact parity and deployment dependency/secret-contract checks. |

## Prerequisites

- Azure CLI with Bicep tooling installed. Check `az --version` and `az bicep version`;
  run `az bicep install` if Bicep is missing.
- An Arc-connected Azure Local cluster with `deploymentSettings/default` and the standard
  `<clusterName>-customlocation` custom location (or provide `CustomLocationId`).
- Deploy into the **resource group containing the cluster and custom location**, since cluster
  deployment settings are resolved there. Set `Location` to the supported Azure location for your environment
  (the ARM baseline defaults to `eastus`).
- GHES VHDX already copied to the cluster share, the Azure Local storage-container resource ID,
  an available static IP pool, and a GHES `.ghl` license.
- An **existing RBAC-enabled Key Vault** in the same Entra tenant. It can be in another resource
  group/subscription. Enable **Azure Resource Manager for template deployment**
  (`enabledForTemplateDeployment`) so ARM can resolve the VM password.
  The appliance must have network/DNS access to the vault endpoint.
- Deployment permissions for template specs, WO resources, Azure Local resources, deployment scripts
  and storage; permission to write secrets and create role assignments on the vault; and permissions
  for nested deployments in the vault/context resource groups. The identity executing the infrastructure
  template also needs `Microsoft.KeyVault/vaults/deploy/action` to resolve its secret reference.
- If the tenant already has a WO context, supply its full resource ID in `existingContextId`
  and ensure you can update it. Leave this blank only when a new context should be created.
- Outbound HTTPS from the appliance to Azure Key Vault and the script storage endpoint. The script
  container disallows anonymous access; script download uses a read-only HTTPS SAS. The ARM baseline's
  storage shared-key support is retained for script upload/SAS generation.
- Create GHES DNS records, including wildcard records when subdomain isolation is enabled.
  Create AD bind accounts/groups before enabling LDAP.

## Deployment steps

Run these commands from `applications\github-enterprise-local` in PowerShell.

### 1. Sign in and select the target subscription

```powershell
az login
az account set --subscription "<cluster-subscription-id>"
```

The deployment resource group must already exist and contain the Azure Local cluster.

### 2. Set secrets in the current PowerShell session

```powershell
$env:GHES_LICENSE_B64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\path\to\your.ghl"))
$env:GHES_ADMIN_PASSWORD = "<strong-vm-admin-password>"
$env:GHES_MGMT_CONSOLE_PASSWORD = "<strong-management-console-password>"
```

The sample parameter file requires these variables. Never commit real passwords, license data or
TLS private keys. Secret values are passed as secure parameters and stored in Key Vault; WO solution
configurations contain only the vault reference and secret names.

For optional LDAP, also set `GHES_LDAP_BIND_PASSWORD`. For optional TLS, set
`GHES_TLS_CERTIFICATE_B64` and `GHES_TLS_PRIVATE_KEY_B64` together (base64 PEM certificate/full
chain and unencrypted RSA private key). `GHES_TLS_CA_B64` is optional.

### 3. Edit `main.params.bicepparam`

Set `Location`, `clusterName`, `LocalSharePath`, `StoragePathId`, `LogicalNetworkName`,
`StartIp`, `EndIp`, `VmName`, `AdminUsername` and `KeyVaultResourceId`.
Set `existingContextId` if reusing a context. Review CPU, memory and disk sizing.

Network prefix, VM switch, DNS, gateway and GHES domain are derived from the cluster's deployment
settings. Override them through the parameters below when needed; `StartIp`/`EndIp` are always
operator-supplied. Non-octet-aligned subnet masks require an explicit `AddressPrefix`.

For LDAP, supply the complete set: `DomainController` (DNS hostname, no scheme/port),
`LdapBaseDomainName` (distinguished name), `GHESAdminUsername` (bind account UPN or DN),
`GHESAdminPassword` and `LdapUserGroups`. `LdapAdminGroup` is optional.
This bind account is separate from the VM administrator and the Management Console password.
Leave all LDAP inputs empty to skip LDAP.

### 4. Deploy everything with one command

```powershell
az deployment group create `
  --name "main" `
  --resource-group "<cluster-registration-rg>" `
  --template-file ".\main.bicep" `
  --parameters ".\main.params.bicepparam"
```

**Do not publish template specs manually.** Both specs and their versions are created by this command
before their solution versions are deployed.

With `AsyncExecution = false` (default), the command waits for Run Command completion.
Its timeout is `ReadyTimeoutMinutes + (2 * ApplyTimeoutMinutes) + 50` minutes to cover both applies.
With `AsyncExecution = true`, monitor the Run Command separately.

### 5. Verify the result

```powershell
az deployment group show `
  --resource-group "<cluster-registration-rg>" `
  --name "main" `
  --query "{state:properties.provisioningState,outputs:properties.outputs}"
```

Outputs include `contextResourceId`, `keyVaultResourceId`, `keyVaultUri`,
`infrastructureTemplateSpecVersionId`, `postConfigTemplateSpecVersionId`,
`infrastructureSolutionDeploymentId`, `postConfigSolutionDeploymentId` and `runCommandResourceId`.
The infrastructure solution's template outputs also expose the resolved network values.

Browse to `https://githubenterpriselocal.<cluster-domain>`, or the explicit `GithubHostName`.
Check the two WO solution deployments and Arc Run Command logs if configuration is incomplete.

## Parameter reference

### Required environment inputs

| Parameter | Meaning |
|-----------|---------|
| `clusterName` | Azure Local cluster in the deployment resource group. |
| `LocalSharePath` | Cluster-local source VHDX path; unused when referencing an existing image. |
| `StoragePathId` | Azure Local storage-container resource ID for image and VM configuration. |
| `LogicalNetworkName` | Logical network to create. |
| `StartIp`, `EndIp` | Workload pool; `StartIp` is also the VM's static IP. |
| `VmName` | Explicit VM and Arc machine name, also used for deferred RBAC and post-config. |
| `AdminUsername`, `AdminPassword` | VM administrator username and secure password. |
| `KeyVaultResourceId` | Full resource ID of the existing RBAC-enabled vault in the same tenant. |
| `GithubManagementConsolePassword` | Secure GHES Management Console password. |
| `LicenseBase64` | Secure base64-encoded GHES license, split into two Key Vault secrets. |

### Sizing, image and networking

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `Location` | `eastus` | Azure location for deployment resources. |
| `CPU` | `16` | 4, 8, 16 or 32 vCPUs. |
| `Memory` | `32768` | Memory in MB, 32768-131072. |
| `DiskSizeGB` | `500` | Size of the single data disk; minimum 500 GB. |
| `VmImageName`, `CreateImage` | `ghes-image`, `true` | Create the gallery image or reference it. |
| `ExistingImageResourceId` | Empty | With `CreateImage=false`, defaults to `VmImageName` in the deployment RG. |
| `CustomLocationId` | Auto-derived | Override the cluster custom location. |
| `IpAllocationMethod`, `Vlan` | `Static`, `0` | Subnet allocation and VLAN (0-4094). |
| `AddressPrefix`, `VmSwitchName`, `DefaultGateway`, `DnsServers` | Auto-derived | Explicit values override deployment settings. |

### Context, publication and versions

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `existingContextId` | Empty | Reuse/update an existing context; otherwise create one. |
| `contextName`, `contextHierarchyName` | `defaultContext`, `line` | Names used when creating the context or a missing hierarchy. |
| `cloudTargetName`, `infraCapabilityName` | `cloud-target`, `ghes-infrastructure` | Cloud target and shared capability. |
| `ghesSpecName`, `ghesPostConfigSpecName` | `ghesspec`, `ghes-postconfig-spec` | Specs automatically published in the deployment RG/subscription. |
| `ghesSpecVersion`, `ghesPostConfigSpecVersion` | `1.0.0` | Published infrastructure/post-config spec versions. |
| `ghesSolutionTemplateName`, `ghesPostConfigSolutionTemplateName` | `ghes-solution-template`, `ghes-postconfig-template` | Internal WO solution templates. |
| `ghesSolutionTemplateVersionName`, `ghesPostConfigSolutionTemplateVersionName` | `1.0.0` | Immutable WO solution-version labels; increment when changing configurations. |

### Post-configuration and optional integrations

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `GithubHostName`, `GithubHostLabel` | Empty, `githubenterpriselocal` | Explicit FQDN or label prepended to the cluster domain. |
| `SubdomainIsolation`, `SignupEnabled`, `PublicPages` | `false` | GHES feature flags, matching the ARM baseline. |
| `ManagePort` | `8443` | Appliance Manage API port. |
| `ApplyTimeoutMinutes`, `ReadyTimeoutMinutes` | `180`, `30` | Per-apply and readiness timeouts. |
| `SkipApply` | `false` | Only `false` is supported; full configuration is required. |
| `AsyncExecution`, `RunCommandName` | `false`, `ghes-postconfig` | Wait for configuration and name of the Arc Run Command. |
| `Verify`, `VerifyStrict` | `true`, `false` | Run health checks; optionally fail on health-check failures. |
| `DomainController`, `LdapBaseDomainName`, `GHESAdminUsername`, `GHESAdminPassword`, `LdapUserGroups` | Empty | Complete LDAP inputs; the bind password is secure. |
| `LdapAdminGroup`, `LdapUid`, `LdapMethod` | Empty, `sAMAccountName`, `SSL` | Optional site-admin group, UID attribute and connection method; SSL uses 636, Plain uses 389. |
| `TlsCertificateBase64`, `TlsPrivateKeyBase64`, `TlsCaBase64` | Empty | Optional secure base64 PEM TLS inputs; cert and key must be supplied together. |
| `SshPublicKey` | Empty | Optional OpenSSH public key uploaded through the Manage API. |

Secret-name parameters have defaults: `AdminPasswordSecretName=ghes-admin-password`,
`ManagementConsolePasswordSecretName=ghes-mgmt-console-password`,
`LicensePart1SecretName=ghl-license-part1`, `LicensePart2SecretName=ghl-license-part2`,
`LdapBindPasswordSecretName=ghes-ldap-bind-password`, `TlsCertificateSecretName=ghes-tls-certificate`,
`TlsPrivateKeySecretName=ghes-tls-private-key`, `TlsCaSecretName=ghes-tls-ca`.
Use a dedicated vault or distinct secret names for multiple instances.

## Redeployment and troubleshooting

- Set `CreateImage=false` when reusing an existing gallery image. Leave `ExistingImageResourceId`
  empty to use `VmImageName` in the deployment RG, or provide the full image ID.
- WO solution versions are create-only. When changing parameters/configuration, increment **both**
  solution-template version labels; increment the relevant spec version when changing template code.
  Run the same single deployment command again.
- **Context/capability failures:** supply `existingContextId` if the tenant already has a context.
  Check permissions on its resource group. The deployment includes a short capability-propagation delay.
- **VM password reference fails:** check the vault ID, `enabledForTemplateDeployment` and
  `Microsoft.KeyVault/vaults/deploy/action` for the identity executing the infrastructure template.
- **Post-config cannot read secrets:** check the VM identity's vault role assignment, vault
  firewall/private-endpoint routing, DNS and RBAC propagation. Secret retrieval includes retries.
- **Network resolution fails:** deploy into the cluster RG. Override `AddressPrefix` for masks
  other than /8, /16 or /24; override DNS, switch, gateway or custom location if necessary.
- **Post-config times out:** increase the readiness/per-apply timeouts, or monitor separately with
  `AsyncExecution=true`. Inspect the Arc Run Command output for LDAP/TLS validation and apply errors.

## Maintaining the templates

Deployment uses the checked-in JSON payloads; operators do **not** need to run a build or publish specs.
After editing Bicep or shell sources, maintainers regenerate the two template-spec payloads locally and run
the regression checks in PowerShell 7:

```powershell
.\Build-Templates.ps1
.\Test-Templates.ps1
```

Commit the updated source and generated `ghes-infrastructure.json` / `ghes-post-config.json` payloads
together. `ArmTemplates/main.json` remains the original reference and is never regenerated by these
scripts. Tests compile `main.bicep` into a temporary directory. Neither script deploys or publishes
Azure resources.
