##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#     Distributed Under Apache v2.0 License

variable "release_name" {
  description = "Stable release name scoped to this Terraform state."
  type        = string
  validation {
    condition     = length(trimspace(var.release_name)) > 0
    error_message = "release_name must not be empty."
  }
}

variable "artifact" {
  description = "Prepared deployment inputs. Paths are absolute, and image references use a sha256 digest. Set destroy only for a destroy plan."
  type = object({
    image        = optional(string)
    package_path = optional(string)
    static_dir   = optional(string)
    openapi_path = optional(string)
    version      = optional(string)
    destroy      = optional(bool, false)
  })
  default = {}
}

variable "settings" {
  description = "Chart, values, and namespace. The caller supplies Kubernetes and Helm provider authentication."
  type = object({
    namespace             = string
    create_namespace      = optional(bool, false)
    cluster_name          = string
    chart                 = string
    chart_version         = optional(string)
    chart_repository      = optional(string)
    values_files          = optional(list(string), [])
    values_overrides      = optional(map(string), {})
    image_repository_key  = optional(string, "image.repository")
    image_digest_key      = optional(string, "image.digest")
    image_tag_key         = optional(string)
    values                = optional(list(string), [])
    wait_timeout          = optional(number, 300)
    namespace_annotations = optional(map(string), {})
    namespace_labels      = optional(map(string), {})
    values_root           = optional(string)
    config_map = optional(object({
      enabled     = optional(bool, false)
      files_path  = optional(string, "")
      mount_point = optional(string)
    }), {})
    secret_files = optional(object({
      enabled              = optional(bool, false)
      files_path           = optional(string, "")
      mount_point          = optional(string)
      existing_secret_name = optional(string)
    }), {})
    secrets = optional(object({
      existing_secret_name = optional(string)
      secrets_path_filter  = optional(list(string), [])
      external_secrets = optional(object({
        enabled          = optional(bool, false)
        create_store     = optional(bool)
        store_name       = optional(string)
        store_kind       = optional(string, "SecretStore")
        inject_env       = optional(bool, true)
        refresh_interval = optional(string, "1h")
        on_change        = optional(bool, false)
        data = optional(list(object({
          secret_key = string
          remote_key = string
          property   = optional(string)
        })), [])
        find = optional(list(object({
          name_regexp = optional(string)
          tags        = optional(map(string), {})
        })), [])
        azure_key_vault = optional(object({
          vault_name           = optional(string)
          vault_url            = optional(string)
          service_account_name = string
        }))
      }), {})
    }), {})
  })

  validation {
    condition = (
      (!var.settings.create_namespace || !contains(["default", "kube-system", "kube-public", "kube-node-lease"], coalesce(var.settings.namespace, "~"))) &&
      var.settings.wait_timeout >= 1 && floor(var.settings.wait_timeout) == var.settings.wait_timeout
    )
    error_message = "create_namespace cannot own built-in namespaces. wait_timeout must be a positive integer."
  }

  validation {
    condition = alltrue([
      for dir in [var.settings.config_map.files_path, var.settings.secret_files.files_path] :
      dir == "" || (can(regex("^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", dir)) &&
      alltrue([for part in split("/", dir) : !contains([".", ".."], part)]))
    ])
    error_message = "ConfigMap and secret template directories must be relative to settings.values_root without '.' or '..' segments."
  }

  validation {
    condition = (
      (var.settings.config_map.enabled || var.settings.secret_files.enabled ?
        alltrue([
          for mount in concat(
            var.settings.config_map.enabled ? [var.settings.config_map.mount_point] : [],
            var.settings.secret_files.enabled ? [var.settings.secret_files.mount_point] : []
          ) : can(regex("^/[^[:space:],]+$", mount))
      ]) : true) &&
      !(var.settings.config_map.enabled && var.settings.secret_files.enabled &&
      var.settings.config_map.mount_point == var.settings.secret_files.mount_point)
    )
    error_message = "Enabled ConfigMap and secret file injection require distinct absolute mount points without commas or whitespace."
  }

  validation {
    condition = (
      !var.settings.secret_files.enabled || var.settings.secret_files.existing_secret_name == null ||
      var.settings.secret_files.files_path == ""
    )
    error_message = "Omit secret_files.files_path when mounting an existing Kubernetes Secret."
  }

  validation {
    condition = (
      contains(["SecretStore", "ClusterSecretStore"], var.settings.secrets.external_secrets.store_kind) &&
      alltrue([for prefix in var.settings.secrets.secrets_path_filter : can(regex("^[A-Za-z0-9_./-]+$", prefix))]) &&
      alltrue([for query in var.settings.secrets.external_secrets.find : (
        (query.name_regexp != null || length(query.tags) > 0) &&
        (query.name_regexp == null || can(regexall(query.name_regexp, "")))
      )]) &&
      alltrue([for entry in var.settings.secrets.external_secrets.data :
        can(regex("^[A-Za-z0-9_.-]+$", entry.secret_key)) && try(trimspace(entry.remote_key) != "", false)
      ]) &&
      length(distinct([for entry in var.settings.secrets.external_secrets.data : entry.secret_key])) == length(var.settings.secrets.external_secrets.data)
    )
    error_message = "Use a SecretStore or ClusterSecretStore, unique valid secret keys, nonempty remote keys, valid find regex/tags, and literal alphanumeric, hyphen or underscore prefixes."
  }

  validation {
    condition = (
      var.settings.secrets.external_secrets.enabled ? (
        (var.settings.secrets.external_secrets.inject_env ||
        (var.settings.secret_files.enabled && var.settings.secret_files.existing_secret_name == null)) &&
        (length(var.settings.secrets.external_secrets.data) + length(var.settings.secrets.external_secrets.find) + length(var.settings.secrets.secrets_path_filter) > 0) &&
        (!var.settings.secrets.external_secrets.inject_env || var.settings.secrets.existing_secret_name == null)
      ) : length(var.settings.secrets.secrets_path_filter) == 0
    )
    error_message = "External secrets need at least one remote key or find query and an environment or file consumer. Do not also configure an existing environment Secret for ESO environment injection."
  }

  validation {
    condition = !var.settings.secrets.external_secrets.enabled || (
      coalesce(var.settings.secrets.external_secrets.create_store, var.settings.secrets.external_secrets.azure_key_vault != null) ? (
        var.settings.secrets.external_secrets.azure_key_vault != null &&
        var.settings.secrets.external_secrets.store_kind == "SecretStore" &&
        (var.settings.secrets.external_secrets.store_name == null || try(trimspace(var.settings.secrets.external_secrets.store_name) != "", false))
        ) : (
        var.settings.secrets.external_secrets.azure_key_vault == null &&
        try(trimspace(var.settings.secrets.external_secrets.store_name) != "", false)
      )
    )
    error_message = "To create a namespaced SecretStore provide azure_key_vault and omit store_name to use the release default; to reuse a store, supply its name without azure_key_vault."
  }

  validation {
    condition = (
      !var.settings.secrets.external_secrets.enabled ||
      var.settings.secrets.external_secrets.azure_key_vault == null ||
      try(
        trimspace(var.settings.secrets.external_secrets.azure_key_vault.service_account_name) != "" && (
          var.settings.secrets.external_secrets.azure_key_vault.vault_name != null ? (
            var.settings.secrets.external_secrets.azure_key_vault.vault_url == null &&
            can(regex("^[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9]$", var.settings.secrets.external_secrets.azure_key_vault.vault_name)) &&
            !strcontains(var.settings.secrets.external_secrets.azure_key_vault.vault_name, "--")
            ) : can(regex(
              "^https://[A-Za-z0-9-]+[.]vault[.]azure[.]net/?$",
              var.settings.secrets.external_secrets.azure_key_vault.vault_url
          ))
        ),
        false
      )
    )
    error_message = "Azure Key Vault needs an existing service_account_name and exactly one of vault_name (preferred) or an HTTPS public Azure Key Vault vault_url."
  }
}

variable "secret_file_variables" {
  description = "Optional substitutions for non-ESO Terraform secret-file templates; pass as protected TF_VAR_secret_file_variables, not in settings. Rendered contents persist in state and plans."
  type        = map(string)
  default     = {}
  sensitive   = true
  nullable    = false
}
