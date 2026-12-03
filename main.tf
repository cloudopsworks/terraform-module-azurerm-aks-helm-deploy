##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#     Distributed Under Apache v2.0 License

locals {
  image_parts = var.artifact.destroy ? [] : try(regex("^([^@]+)@(sha256:[a-f0-9]{64})$", var.artifact.image), [])
  image_values = length(local.image_parts) == 2 ? {
    (var.settings.image_repository_key) = local.image_parts[0]
    (var.settings.image_digest_key)     = local.image_parts[1]
    } : (
    var.settings.image_tag_key != null && var.artifact.version != null ? {
      (coalesce(var.settings.image_tag_key, "image.tag")) = var.artifact.version
    } : {}
  )
  overrides = merge(var.settings.values_overrides, local.image_values, local.mount_overrides)
}

resource "kubernetes_namespace_v1" "release" {
  count = var.settings.create_namespace ? 1 : 0
  metadata {
    name = var.settings.namespace
  }
  lifecycle {
    ignore_changes = [
      metadata[0].annotations,
      metadata[0].labels
    ]
  }
}

# Manage app-owned metadata without taking over the namespace's whole map.
resource "kubernetes_labels" "namespace" {
  count       = var.settings.create_namespace ? 1 : 0
  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = kubernetes_namespace_v1.release[count.index].metadata[0].name
  }
  labels = merge(local.workload_labels, var.settings.namespace_labels)
}

resource "kubernetes_annotations" "namespace" {
  count       = var.settings.create_namespace && length(var.settings.namespace_annotations) > 0 ? 1 : 0
  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = kubernetes_namespace_v1.release[count.index].metadata[0].name
  }
  annotations = var.settings.namespace_annotations
}

resource "helm_release" "release" {
  depends_on = [
    kubernetes_labels.namespace, kubernetes_annotations.namespace,
    kubernetes_config_map_v1.files, kubernetes_secret_v1.files, kubernetes_manifest.external_secret
  ]

  name            = var.release_name
  namespace       = var.settings.create_namespace ? kubernetes_namespace_v1.release[0].metadata[0].name : var.settings.namespace
  chart           = var.settings.chart
  repository      = var.settings.chart_repository
  version         = var.settings.chart_version
  atomic          = true
  cleanup_on_fail = true
  wait            = true
  wait_for_jobs   = true
  timeout         = var.settings.wait_timeout
  values          = var.artifact.destroy ? [] : concat([for path in var.settings.values_files : file(path)], var.settings.values)
  set = [
    for key, value in local.overrides : {
      name  = key
      value = replace(value, ",", "\\,")
      type  = "string"
    }
  ]

  lifecycle {
    precondition {
      condition     = !var.artifact.destroy
      error_message = "artifact.destroy is only valid for a Terraform destroy plan, not for normal changes."
    }
    precondition {
      condition     = var.artifact.destroy || var.artifact.image == null || length(local.image_parts) == 2
      error_message = "A configured image must be pinned to a sha256 digest. Leave image unset only when the chart owns the image selection."
    }
    precondition {
      condition     = var.settings.image_repository_key != var.settings.image_digest_key
      error_message = "The chart repository and digest value paths must be distinct."
    }
  }
}
