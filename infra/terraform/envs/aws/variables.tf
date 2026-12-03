variable "name" {
  type    = string
  default = "mcaiops-aws"
}

variable "region" {
  type    = string
  default = "ap-southeast-1"
}

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "api_allowed_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "github_repo" {
  type        = string
  description = "owner/repo for GitHub OIDC trust, e.g. bipro-b/multicloud-aiops. Empty = skip."
  default     = ""
}
