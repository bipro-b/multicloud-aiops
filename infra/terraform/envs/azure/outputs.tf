output "cluster_name" {
  value = module.cluster.cluster_name
}

output "kubeconfig_command" {
  value = module.cluster.kubeconfig_command
}

output "github_client_id" {
  value = try(azurerm_user_assigned_identity.github[0].client_id, null)
}
