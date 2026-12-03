##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#


locals {
  external   = var.settings.secrets.external_secrets
  store_name = local.external.azure_key_vault == null ? local.external.store_name : "${var.release_name}-external-secret-store"
  external_consumers = merge(
    local.external_env ? { env = local.external_env_secret_name } : {},
    local.external_files ? { files = local.template_secret_name } : {}
  )

  external_data = [
    for entry in local.external.data : {
      secretKey = entry.secret_key
      remoteRef = merge({ key = entry.remote_key }, entry.property == null ? {} : { property = entry.property })
    }
  ]
  external_find = concat([
    for query in local.external.find : {
      find = merge(
        query.name_regexp == null ? {} : { name = { regexp = query.name_regexp } },
        length(query.tags) == 0 ? {} : { tags = query.tags }
      )
    }
    ], [
    for prefix in var.settings.secrets.secrets_path_filter : {
      find = { name = { regexp = "^${replace(prefix, ".", "[.]")}" } }
    }
  ])
}

resource "kubernetes_manifest" "external_secret_store" {
  count      = local.external.enabled && local.external.azure_key_vault != null ? 1 : 0
  depends_on = [kubernetes_namespace_v1.release]

  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "SecretStore"
    metadata = {
      name      = local.store_name
      namespace = var.settings.namespace
    }
    spec = {
      provider = {
        azurekv = {
          authType = "WorkloadIdentity"
          vaultUrl = local.external.azure_key_vault.vault_url
          serviceAccountRef = {
            name = local.external.azure_key_vault.service_account_name
          }
        }
      }
    }
  }

  wait {
    condition {
      type   = "Ready"
      status = "True"
    }
  }

  timeouts {
    create = "${var.settings.wait_timeout}s"
    update = "${var.settings.wait_timeout}s"
  }
}


resource "kubernetes_manifest" "external_secret" {
  for_each   = local.external_consumers
  depends_on = [kubernetes_namespace_v1.release, kubernetes_manifest.external_secret_store]

  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = each.value
      namespace = var.settings.namespace
    }
    spec = merge({
      refreshPolicy = local.external.on_change ? "OnChange" : "Periodic"
      secretStoreRef = {
        name = local.store_name
        kind = local.external.store_kind
      }
      target = merge({
        name           = each.value
        creationPolicy = "Owner"
        deletionPolicy = "Retain"
        }, each.key == "files" ? {
        template = {
          engineVersion = "v2"
          mergePolicy   = "Replace"
          data          = local.secret_templates
        }
      } : {})
      },
      local.external.on_change ? {} : { refreshInterval = local.external.refresh_interval },
      length(local.external_data) == 0 ? {} : { data = local.external_data },
      length(local.external_find) == 0 ? {} : { dataFrom = local.external_find },
    )
  }

  wait {
    condition {
      type   = "Ready"
      status = "True"
    }
  }

  timeouts {
    create = "${var.settings.wait_timeout}s"
    update = "${var.settings.wait_timeout}s"
  }

  lifecycle {
    precondition {
      condition     = var.artifact.destroy || each.key != "files" || length(local.secret_templates) > 0
      error_message = "Enabled secret file templates require at least one staged ESO template under the configured values directory."
    }
  }
}
