##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#     Distributed Under Apache v2.0 License

output "id" {
  description = "Helm release ID."
  value       = helm_release.release.id
}

output "namespace" {
  description = "Namespace where the Helm release is installed."
  value       = helm_release.release.namespace
}
