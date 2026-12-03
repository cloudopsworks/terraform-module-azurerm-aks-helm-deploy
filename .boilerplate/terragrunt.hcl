locals {
  local_vars = yamldecode(file("inputs.yaml"))
}

include "root" {
  path = find_in_parent_folders("{{ .RootFileName }}")
}

terraform {
  source = "{{ .sourceUrl }}"
}

inputs = {
  release_name = local.local_vars.release_name
  settings     = local.local_vars.settings
  artifact     = try(local.local_vars.artifact, {})
}
