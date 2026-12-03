output "cluster_name" {
  value = module.cluster.cluster_name
}

output "kubeconfig_command" {
  value = module.cluster.kubeconfig_command
}

output "github_wif_provider" {
  value = try(google_iam_workload_identity_pool_provider.github[0].name, null)
}

output "github_service_account" {
  value = try(google_service_account.github_terraform[0].email, null)
}
