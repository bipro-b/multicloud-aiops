variable "name" {
  type        = string
  description = "Cluster / resource name prefix"
}

variable "kubernetes_version" {
  type        = string
  description = "EKS version. Stay on a version in *standard* support (extended support costs ~6x). Check: aws eks describe-cluster-versions"
  default     = "1.35"
}

variable "vpc_cidr" {
  type    = string
  default = "10.10.0.0/16"
}

variable "api_allowed_cidrs" {
  type        = list(string)
  description = "CIDRs allowed to reach the public K8s API. Lock to your IP + CI runners."
  default     = ["0.0.0.0/0"]
}

variable "tags" {
  type    = map(string)
  default = {}
}
