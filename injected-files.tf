##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#


locals {
  config_map_name          = "${var.release_name}-injected-cm"
  template_secret_name     = "${var.release_name}-injected-secret-files"
  external_env_secret_name = "${var.release_name}-external-secret"
  existing_env_secret      = var.settings.secrets.existing_secret_name
  existing_file_secret     = var.settings.secret_files.existing_secret_name
  external_env             = var.settings.secrets.external_secrets.enabled && var.settings.secrets.external_secrets.inject_env
  external_files           = var.settings.secret_files.enabled && local.existing_file_secret == null && var.settings.secrets.external_secrets.enabled
  native_file_secret       = var.settings.secret_files.enabled && local.existing_file_secret == null && !var.settings.secrets.external_secrets.enabled
  native_file_secret_name  = "${var.release_name}-injected-native-files"

  # Volume names have a 63-character limit; Helm release names can be up to 53 characters.
  volume_prefix      = length(var.release_name) <= 40 ? var.release_name : "${substr(var.release_name, 0, 31)}-${substr(sha256(var.release_name), 0, 8)}"
  config_volume_name = "${local.volume_prefix}-injected-cm"
  secret_volume_name = "${local.volume_prefix}-injected-secret-files"

  file_roots = {
    config = join("/", compact([var.settings.values_root, var.settings.config_map.files_path]))
    secret = join("/", compact([var.settings.values_root, var.settings.secret_files.files_path]))
  }
  config_files = !var.artifact.destroy && var.settings.config_map.enabled && try(startswith(var.settings.values_root, "/"), false) ? {
    for key in fileset(local.file_roots.config, "*") : key => file("${local.file_roots.config}/${key}")
    if !contains([".empty", ".placeholder"], key)
  } : {}
  secret_file_paths = !var.artifact.destroy && (local.external_files || local.native_file_secret) && try(startswith(var.settings.values_root, "/"), false) ? {
    for key in fileset(local.file_roots.secret, "*") : key => "${local.file_roots.secret}/${key}"
    if !contains([".empty", ".placeholder"], key)
  } : {}
  secret_templates = local.external_files ? { for key, path in local.secret_file_paths : key => file(path) } : {}
  # Only replace literal key references. Do not evaluate Terraform functions or directives from app files.
  render_native_files = nonsensitive(length(var.secret_file_variables)) > 0
  native_text_files = local.native_file_secret ? {
    for key, path in local.secret_file_paths : key => file(path) if can(file(path))
  } : {}
  secret_key_pattern      = "[$]\\{([A-Za-z_][A-Za-z0-9_]*)\\}"
  secret_template_markers = "[$%]\\{|\\{\\{"
  native_file_templates = local.render_native_files ? {
    for key, content in local.native_text_files : key => (
      length(regexall(local.secret_template_markers, replace(content, "/${local.secret_key_pattern}/", ""))) == 0 &&
      length(regexall("[$][$]\\{", content)) == 0 ? try(join("", [
        for token in regexall("${local.secret_key_pattern}|([^$]+|[$])", content) :
        token[0] == null ? token[1] : var.secret_file_variables[token[0]]
      ]), null) : null
    ) if length(regexall(local.secret_template_markers, content)) > 0
  } : {}
  native_file_data = local.native_file_secret ? {
    for key, path in local.secret_file_paths : key => (
      local.render_native_files && contains(keys(local.native_file_templates), key) ?
      try(base64encode(local.native_file_templates[key]), "") : filebase64(path)
    )
  } : {}

  file_secret_name = local.existing_file_secret != null ? local.existing_file_secret : (local.external_files ? local.template_secret_name : local.native_file_secret_name)
  env_secret_name  = local.external_env ? local.external_env_secret_name : local.existing_env_secret
  secret_index     = var.settings.config_map.enabled ? 1 : 0

  mount_overrides = merge(
    var.settings.config_map.enabled ? {
      "injectedVolumes[0].name"           = local.config_volume_name
      "injectedVolumes[0].configMap.name" = local.config_map_name
      "injectedVolumeMounts[0].name"      = local.config_volume_name
      "injectedVolumeMounts[0].mountPath" = var.settings.config_map.mount_point
    } : {},
    var.settings.secret_files.enabled ? {
      ("injectedVolumes[${local.secret_index}].name")              = local.secret_volume_name
      ("injectedVolumes[${local.secret_index}].secret.secretName") = local.file_secret_name
      ("injectedVolumeMounts[${local.secret_index}].name")         = local.secret_volume_name
      ("injectedVolumeMounts[${local.secret_index}].mountPath")    = var.settings.secret_files.mount_point
    } : {},
    local.env_secret_name != null ? {
      "injectEnvFrom[0].secretRef.name" = local.env_secret_name
    } : {}
  )

  workload_labels = merge({
    "app.kubernetes.io/name"       = var.release_name
    "app.kubernetes.io/managed-by" = "Terraform"
    }, var.artifact.version == null ? {} : {
    "app.kubernetes.io/version" = substr(replace(var.artifact.version, "+", "_"), 0, 63)
  })
}

resource "kubernetes_config_map_v1" "files" {
  count      = var.settings.config_map.enabled ? 1 : 0
  depends_on = [kubernetes_namespace_v1.release]

  metadata {
    name      = local.config_map_name
    namespace = var.settings.namespace
    labels    = local.workload_labels
  }

  data = local.config_files

  lifecycle {
    precondition {
      condition     = var.artifact.destroy || length(local.config_files) > 0
      error_message = "An enabled ConfigMap requires at least one staged text file under the configured values directory."
    }
  }
}

# Explicit raw-file mode. Never query a cloud secret store or interpolate its values in Terraform.
resource "kubernetes_secret_v1" "files" {
  count      = local.native_file_secret ? 1 : 0
  depends_on = [kubernetes_namespace_v1.release]

  metadata {
    name      = local.native_file_secret_name
    namespace = var.settings.namespace
    labels    = local.workload_labels
  }

  type        = "Opaque"
  binary_data = local.native_file_data

  lifecycle {
    precondition {
      condition = var.artifact.destroy || (
        length(local.secret_file_paths) > 0 &&
        alltrue([for key in keys(local.secret_file_paths) : can(regex("^[A-Za-z0-9._-]+$", key))])
      )
      error_message = "Raw secret-file mode requires at least one staged file with a Kubernetes-compatible key (letters, digits, periods, underscores, or hyphens)."
    }
    precondition {
      condition = alltrue([
        for key, content in local.native_text_files :
        try(length(regexall(local.secret_template_markers, local.render_native_files ? local.native_file_templates[key] : content)) == 0, false)
        if length(regexall(local.secret_template_markers, content)) > 0
      ])
      error_message = "A secret-file template could not be rendered or contains unresolved markers. Supply all required keys through the protected secret_file_variables input, or use an existing Secret or External Secrets Operator."
    }
  }
}
