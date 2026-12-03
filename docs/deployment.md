# Deploy a Helm workload to AKS

Blueprint generates Kubernetes and Helm provider configuration and supplies an
Entra-authenticated AKS user context, not AKS admin credentials. Authorize the
deployment principal for the namespace and all kinds the chart operates on.
If `create_namespace` is true the state owns that namespace and deletes it on
destroy; never select it for a namespace shared with other releases. Set it to
false for an externally managed namespace.

Supply an immutable chart version for remote charts and the absolute paths of
values files. For a built image, `artifact.image` must be a digest-qualified OCI
reference. The module writes the repository and digest to distinct Helm value
paths (defaults `image.repository` and `image.digest`); make sure your chart
renders `repository@sha256:…`. Without an image the chart selects its own image.
A chart can explicitly accept the supplied release version at `image_tag_key`
instead when no image is provided. Release changes are atomic and wait for jobs.

Blueprint needs neither built images nor values files for a saved destroy plan.
It uses `artifact = { destroy = true }` only in Terraform destroy mode.
See [the scaffold input template](../.boilerplate/inputs.yaml) for each setting.

## Application configuration and secrets

Blueprint uses the same release and preview values directories as the other Kubernetes targets:
`.cloudopsworks/values/<environment>/` for releases and `.cloudopsworks/vars/preview/values/`
for previews. A standalone Terraform/Terragrunt caller must set `settings.values_root`
to the absolute staging path. File directories are relative to that root.
Only immediate files are used; `.empty` and `.placeholder` are ignored.

| Setting | Behavior |
| --- | --- |
| `config_map` | Creates an application ConfigMap from staged UTF-8 files and mounts it at `mount_point`. |
| `secret_files.existing_secret_name` | Mounts a pre-existing Secret in this namespace. Omit `files_path`. |
| `secret_files` with External Secrets Operator enabled | Renders staged UTF-8 files as ESO v2 Go templates, in the cluster, into a workload Secret. Use `data` to name resolved keys and `find` or `secrets_path_filter` to select groups of keys. |
| `secret_files` without a named Secret or enabled ESO | Creates an application Secret from staged files. Text and binary are copied byte for byte by default; a protected variable map explicitly enables Terraform text templates. |
| `secrets.existing_secret_name` | References an existing same-namespace Secret for environment variables. |
| `secrets.external_secrets` | With `inject_env: true` (default), syncs environment variables from the configured store. Disable `inject_env` for template-only syncing. |

The chart must support the CloudOps Works `injectedVolumes`,
`injectedVolumeMounts`, and `injectEnvFrom` values for the features enabled.
To render classic Terraform templates, pass a non-empty JSON map of strings as
`TF_VAR_secret_file_variables` through the protected Terraform/Terragrunt runner
environment. For Blueprint, configure the protected deployment Environment secret `KUBERNETES_SECRET_FILE_VARIABLES` (in the isolated preview environment use only `PREVIEW_KUBERNETES_SECRET_FILE_VARIABLES`). Never
put it in checked-in YAML or pass literal values on the command line. UTF-8 files
can reference map keys using only simple Terraform-style syntax (for example, `${api_password}`).
Names must start with a letter or underscore and use only letters, digits, and underscores.
Terraform functions, directives, expressions, escaped markers, missing keys, and unresolved
Terraform/ESO markers fail the plan; the module never evaluates app files as Terraform code.
Use ESO for complex templates. Non-UTF-8 binary files are never rendered.
Only supply the variable map for trusted source, never for an untrusted pull request.

Raw and rendered file contents persist in Terraform/OpenTofu state and saved plans;
base64 is not encryption. Restrict access to the staging checkout, state and
plans. Do not add literal credentials to inputs or template files. For
provider-managed credentials or substitutions, prefer an existing Kubernetes
Secret or ESO with an authorized Store. ESO sends references and template
definitions to the cluster, not resolved secret bytes to Terraform.

The platform must install the ESO `external-secrets.io/v1` CRDs before running
a plan that uses ESO. Configure access narrowly for the workload, and let the
platform own shared stores and identities. `secrets_path_filter` adds
anchored ESO queries. Prefixes can contain letters, digits, underscores, hyphens, periods,
and slashes; periods are matched literally. Whether prefixes or tags match depends on the
store provider and its naming rules. ESO template bodies use ESO Go syntax; this is not the AWS
Secrets Manager Terraform templating implementation.

Namespace labels and annotations are applied only for a namespace explicitly
owned by this state (`create_namespace: true`). Existing shared namespaces are
not modified. Neither staged files nor a built image are needed to plan a
destroy. Set `artifact.destroy` only with a Terraform/OpenTofu destroy plan.

### Azure Key Vault with Workload Identity

In the Blueprint Kubernetes environment file, set the Key Vault and service
account by **name** under the Azure provider:

```yaml
azure:
  external_secrets:
    enabled: true
    create_store: true
    azure_key_vault:
      vault_name: orders-dev-kv
      service_account_name: orders-vault
    data:
      - secret_key: APP_PASSWORD
        remote_key: orders-password
```

For direct module callers, the same options live under
`settings.secrets.external_secrets`. An existing public Azure Key Vault name
derives its normal HTTPS endpoint, including for vaults reachable through
Private Link. To keep an existing endpoint-based configuration, supply
`vault_url` instead of `vault_name`; the two are mutually exclusive. Omitting
`create_store` still creates a store when `azure_key_vault` is provided.
When creating, omit `store_name` to use the existing release-scoped name
`<release_name>-external-secret-store`. To reuse a platform store by name,
set `create_store: false`, provide `store_name` and the appropriate
`store_kind` (`SecretStore` or `ClusterSecretStore`), and omit `azure_key_vault`.

Before planning, the platform must provision the vault, ESO v1 CRDs, the named
service account in the release namespace, and Azure federated credentials
bound to that service account and the AKS OIDC issuer. The service account
must identify the intended Azure client and tenant. Grant only the necessary
Key Vault data-plane access; prefix/tag queries also need the applicable
list permissions. Use a platform-managed namespace with `create_namespace: false`
when the service account already lives there. The deployment identity only
manages workload Kubernetes resources; ESO resolves the secret values in the
cluster. This module neither creates the identity nor puts vault secret
values in Terraform plans or state. See the
[ESO Azure Key Vault provider](https://external-secrets.io/latest/provider/azure-key-vault/).
