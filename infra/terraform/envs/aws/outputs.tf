output "cluster_name" {
  value = module.cluster.cluster_name
}

output "kubeconfig_command" {
  value = module.cluster.kubeconfig_command
}

output "github_role_arn" {
  value = try(aws_iam_role.github_terraform[0].arn, null)
}
