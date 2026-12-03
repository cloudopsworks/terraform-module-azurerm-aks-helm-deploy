##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#     Distributed Under Apache v2.0 License
#

mock_provider "helm" {}
mock_provider "kubernetes" {}

variables {
  release_name = "parity-app"
  artifact = {
    image   = "registry.example.com/apps/example@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    version = "1.2.3+build.5"
  }
  settings = {
    cluster_name = "test-cluster"
    namespace    = "shared"
    chart        = abspath("tests/fixtures/parity")
    values_files = []
    wait_timeout = 180
  }
}

run "inject_configmap_and_premade_secret_without_owning_shared_namespace" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      wait_timeout = 180
      config_map   = { enabled = true, files_path = "config", mount_point = "/etc/parity/config" }
      secret_files = { enabled = true, mount_point = "/etc/parity/secrets", existing_secret_name = "pre-existing-files" }
      secrets      = { existing_secret_name = "pre-existing-env" }
    }
  }
  assert {
    condition = (
      length(kubernetes_namespace_v1.release) == 0 && length(kubernetes_labels.namespace) == 0 && length(kubernetes_annotations.namespace) == 0
    )
    error_message = "ConfigMap and existing-secret use must not take over a shared namespace."
  }
  assert {
    condition = (
      keys(kubernetes_config_map_v1.files[0].data) == tolist(["parity.conf"]) && kubernetes_config_map_v1.files[0].data["parity.conf"] == file("tests/fixtures/parity/config/parity.conf")
    )
    error_message = "The workload ConfigMap must include only the staged configuration file."
  }
  assert {
    condition = (
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumes[0].configMap.name") == "parity-app-injected-cm" &&
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumes[1].secret.secretName") == "pre-existing-files" &&
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectEnvFrom[0].secretRef.name") == "pre-existing-env" &&
      helm_release.release.timeout == 180 && length(kubernetes_manifest.external_secret) == 0 && length(kubernetes_secret_v1.files) == 0
    )
    error_message = "Helm must mount the ConfigMap/Secret separately and reference, not read or create, the existing Secrets."
  }
}

run "external_secret_templates_and_namespace_metadata" {
  command = plan
  variables {
    settings = {
      cluster_name          = "test-cluster"
      chart                 = abspath("tests/fixtures/parity")
      namespace             = "dedicated"
      create_namespace      = true
      namespace_labels      = { "example.org/team" = "application" }
      namespace_annotations = { "example.org/owner" = "example" }
      values_root           = abspath("tests/fixtures/parity")
      secret_files          = { enabled = true, files_path = "templates", mount_point = "/etc/parity/secrets" }
      secrets = {
        secrets_path_filter = ["apps/dev.v1/"]
        external_secrets = {
          enabled    = true
          store_name = "platform-store"
          store_kind = "ClusterSecretStore"
          data       = [{ secret_key = "password", remote_key = "app-password", property = "password" }]
          find       = [{ name_regexp = "^application-", tags = { application = "parity" } }]
        }
      }
    }
  }
  assert {
    condition = (
      kubernetes_labels.namespace[0].labels["example.org/team"] == "application" &&
      kubernetes_labels.namespace[0].labels["app.kubernetes.io/version"] == "1.2.3_build.5" &&
      kubernetes_annotations.namespace[0].annotations["example.org/owner"] == "example"
    )
    error_message = "An app-owned namespace must receive app metadata and configured annotations."
  }
  assert {
    condition = (
      kubernetes_manifest.external_secret["env"].manifest.spec.data[0].remoteRef.key == "app-password" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.data[0].remoteRef.property == "password" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.dataFrom[0].find.tags.application == "parity" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.dataFrom[1].find.name.regexp == "^apps/dev[.]v1/" &&
      can(regex(kubernetes_manifest.external_secret["env"].manifest.spec.dataFrom[1].find.name.regexp, "apps/dev.v1/config")) &&
      !can(regex(kubernetes_manifest.external_secret["env"].manifest.spec.dataFrom[1].find.name.regexp, "apps/devXv1/config")) &&
      kubernetes_manifest.external_secret["env"].manifest.spec.secretStoreRef.kind == "ClusterSecretStore" &&
      length(kubernetes_manifest.external_secret_store) == 0 &&
      kubernetes_manifest.external_secret["files"].manifest.spec.target.template.data["app.conf"] == file("tests/fixtures/parity/templates/app.conf") &&
      length(kubernetes_secret_v1.files) == 0
    )
    error_message = "ESO must get key references and find queries and render file templates in-cluster without direct Terraform secret reads."
  }
  assert {
    condition = (
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumes[0].secret.secretName") == "parity-app-injected-secret-files" &&
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectEnvFrom[0].secretRef.name") == "parity-app-external-secret"
    )
    error_message = "Helm must consume the ESO-created workload Secret names."
  }
}

run "reject_sources_outside_the_staged_values_root" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      config_map   = { enabled = true, files_path = "../outside", mount_point = "/config" }
    }
  }
  expect_failures = [var.settings]
}

run "reject_unresolved_templates_in_native_secret_files" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "templates", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "workload_owned_azure_key_vault_store" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          on_change       = true
          data            = [{ secret_key = "password", remote_key = "app-password" }]
          azure_key_vault = { vault_url = "https://app.vault.azure.net", service_account_name = "app-vault" }
        }
      }
    }
  }
  assert {
    condition = (
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.authType == "WorkloadIdentity" &&
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.vaultUrl == "https://app.vault.azure.net" &&
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.serviceAccountRef.name == "app-vault" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.secretStoreRef.name == "parity-app-external-secret-store" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.refreshPolicy == "OnChange" &&
      !contains(keys(kubernetes_manifest.external_secret["env"].manifest.spec), "refreshInterval")
    )
    error_message = "The AKS workload store must use a platform-provisioned service account and produce OnChange references."
  }
}


run "create_key_vault_store_using_names" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          create_store    = true
          store_name      = "orders-vault-store"
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          azure_key_vault = { vault_name = "Orders-Dev-KV", service_account_name = "orders-vault" }
        }
      }
    }
  }
  assert {
    condition = (
      kubernetes_manifest.external_secret_store[0].manifest.kind == "SecretStore" &&
      kubernetes_manifest.external_secret_store[0].manifest.metadata.namespace == "shared" &&
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.authType == "WorkloadIdentity" &&
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.vaultUrl == "https://orders-dev-kv.vault.azure.net" &&
      kubernetes_manifest.external_secret_store[0].manifest.spec.provider.azurekv.serviceAccountRef.name == "orders-vault" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.secretStoreRef.name == "orders-vault-store" &&
      kubernetes_manifest.external_secret["env"].manifest.spec.data[0].remoteRef.key == "orders-password" &&
      length(kubernetes_secret_v1.files) == 0 &&
      length(kubernetes_namespace_v1.release) == 0
    )
    error_message = "The named vault should use a namespaced federated store and the application should consume secret references, not secret values."
  }
}


run "reject_key_vault_name_and_url_together" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          azure_key_vault = { vault_name = "orders-dev-kv", vault_url = "https://other-vault.vault.azure.net", service_account_name = "orders-vault" }
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "reject_invalid_vault_name" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          azure_key_vault = { vault_name = "orders--dev", service_account_name = "orders-vault" }
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "reject_no_vault_reference" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          azure_key_vault = { service_account_name = "orders-vault" }
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "reject_missing_vault_settings_when_creating_store" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled      = true
          data         = [{ secret_key = "password", remote_key = "orders-password" }]
          create_store = true
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "reject_managed_cluster_secret_store" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          create_store    = true
          store_kind      = "ClusterSecretStore"
          azure_key_vault = { vault_name = "orders-dev-kv", service_account_name = "orders-vault" }
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "reject_key_vault_settings_for_existing_store" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        external_secrets = {
          enabled         = true
          data            = [{ secret_key = "password", remote_key = "orders-password" }]
          create_store    = false
          store_name      = "existing-store"
          azure_key_vault = { vault_name = "orders-dev-kv", service_account_name = "orders-vault" }
        }
      }
    }
  }
  expect_failures = [var.settings]
}

run "default_leaves_file_secret_disabled" {
  command = plan
  assert {
    condition     = length(kubernetes_secret_v1.files) == 0 && length(kubernetes_manifest.external_secret) == 0 && length(kubernetes_config_map_v1.files) == 0
    error_message = "Omitted inputs must not create secret or file resources."
  }
}

run "native_workload_secret_preserves_text_and_binary" {
  command = plan
  variables {
    release_name = "long-application-release-name-for-kubernetes-previews"
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "native", mount_point = "/etc/parity/secrets" }
    }
  }
  assert {
    condition = (
      length(kubernetes_secret_v1.files) == 1 &&
      kubernetes_secret_v1.files[0].type == "Opaque" &&
      kubernetes_secret_v1.files[0].metadata[0].namespace == "shared" &&
      kubernetes_secret_v1.files[0].binary_data["sample.conf"] == "ZGVtbz12YWx1ZQo=" &&
      kubernetes_secret_v1.files[0].binary_data["sample.binary"] == "/wCAAQ==" &&
      length(kubernetes_manifest.external_secret) == 0
    )
    error_message = "Raw-file mode must preserve both UTF-8 and non-UTF-8 bytes in a workload-owned Secret."
  }
  assert {
    condition = (
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumes[0].secret.secretName") == kubernetes_secret_v1.files[0].metadata[0].name &&
      lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumeMounts[0].mountPath") == "/etc/parity/secrets" &&
      length(lookup({ for pair in helm_release.release.set : pair.name => pair.value }, "injectedVolumes[0].name")) <= 63
    )
    error_message = "Helm must reference the native Secret and use a valid volume name for long releases."
  }
}

run "native_file_mode_requires_selected_files" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "missing-on-purpose", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "destroy_mode_does_not_require_staged_values_or_files" {
  command = plan
  variables {
    artifact              = { destroy = true }
    secret_file_variables = { password = "not-required-on-destroy" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("missing-chart")
      values_files = [abspath("missing-values.yaml")]
      values_root  = abspath("missing-root")
      config_map   = { enabled = true, files_path = "missing-config", mount_point = "/config" }
      secret_files = { enabled = true, files_path = "missing-secret", mount_point = "/secret" }
    }
  }
  expect_failures = [helm_release.release]
}

run "classic_terraform_templates_and_binary_files" {
  command = plan
  variables {
    secret_file_variables = { username = "example", password = "mock-example" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "classic", mount_point = "/secrets" }
    }
  }
  assert {
    condition = (
      kubernetes_secret_v1.files[0].binary_data["app.conf"] == base64encode("username=example\npassword=mock-example\n") &&
      kubernetes_secret_v1.files[0].binary_data["sample.binary"] == "/wCAAQ==" &&
      kubernetes_secret_v1.files[0].binary_data["static.conf"] == filebase64("tests/fixtures/parity/classic/static.conf")
    )
    error_message = "Classic file templates must use the explicitly supplied map and leave binary data unchanged."
  }
}

run "classic_terraform_templates_fail_closed_on_missing_variables" {
  command = plan
  variables {
    secret_file_variables = { password = "mock-never-print" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "classic", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "classic_terraform_templates_fail_closed_on_unresolved_markers" {
  command = plan
  variables {
    secret_file_variables = { password = "mock-{{ unresolved }}" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "unresolved", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "reject_classic_terraform_function_calls" {
  command = plan
  variables {
    secret_file_variables = { password = "mock-never-print" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "unsafe-expression", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "reject_classic_terraform_directives" {
  command = plan
  variables {
    secret_file_variables = { password = "mock-never-print" }
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      values_root  = abspath("tests/fixtures/parity")
      secret_files = { enabled = true, files_path = "unsafe-directive", mount_point = "/secrets" }
    }
  }
  expect_failures = [kubernetes_secret_v1.files]
}

run "reject_regex_metacharacters_in_literal_secret_prefix" {
  command = plan
  variables {
    settings = {
      cluster_name = "test-cluster"
      namespace    = "shared"
      chart        = abspath("tests/fixtures/parity")
      secrets = {
        secrets_path_filter = ["apps/dev*/"]
        external_secrets    = { enabled = true, store_name = "app-store" }
      }
    }
  }
  expect_failures = [var.settings]
}
