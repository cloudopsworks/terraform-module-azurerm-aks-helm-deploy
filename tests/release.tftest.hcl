##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#     Distributed Under Apache v2.0 License

mock_provider "helm" {}
mock_provider "kubernetes" {}

variables {
  release_name = "example-release"
  settings = {
    cluster_name     = "example-cluster"
    chart            = "example-chart"
    chart_repository = "https://charts.example.com"
    chart_version    = "1.2.3"
    namespace        = "example-namespace"
    create_namespace = true
    values_files     = ["tests/example-values.yaml"]
    values_overrides = { "image.repository" = "incorrect.example.com", "config.enabled" = "yes" }
  }
}

run "helm_release_with_immutable_image" {
  command = plan
  variables {
    artifact = { image = "registry.example.com/apps/example@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
  }

  assert {
    condition     = helm_release.release.chart == "example-chart" && helm_release.release.version == "1.2.3"
    error_message = "The configured chart version must be preserved."
  }

  assert {
    condition     = kubernetes_namespace_v1.release[0].metadata[0].name == "example-namespace" && helm_release.release.namespace == "example-namespace"
    error_message = "The managed namespace must be used by the release."
  }

  assert {
    condition     = helm_release.release.atomic && contains(helm_release.release.values, file("tests/example-values.yaml"))
    error_message = "Helm must use the supplied values and atomic rollout."
  }

  assert {
    condition     = lookup({ for assignment in helm_release.release.set : assignment.name => assignment.value }, "image.repository") == "registry.example.com/apps/example" && lookup({ for assignment in helm_release.release.set : assignment.name => assignment.value }, "image.digest") == "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    error_message = "The built image must override conflicting chart inputs and pin its digest."
  }
}

run "reject_mutable_tag" {
  command = plan
  variables {
    artifact = { image = "registry.example.com/apps/example:latest" }
  }

  expect_failures = [helm_release.release]
}

run "use_chart_owned_image" {
  command = plan
  variables {
    artifact = {}
  }

  assert {
    condition     = !contains([for assignment in helm_release.release.set : assignment.name], "image.digest")
    error_message = "A chart-owned image must not receive an invented digest."
  }
}

run "reject_destroy_input_for_normal_plan" {
  command = plan
  variables {
    artifact = { destroy = true }
    settings = {
      cluster_name = "example-cluster"
      chart        = "example-chart"
      namespace    = "example-namespace"
      values_files = ["/not-present/on-destroy.yaml"]
    }
  }

  expect_failures = [helm_release.release]
}
