variable "name" {
  type = string
}

variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "asia-southeast1"
}

variable "zone" {
  type    = string
  default = "asia-southeast1-a"
}

variable "machine_type" {
  type    = string
  default = "e2-standard-2"
}

variable "spot" {
  type    = bool
  default = true
}

variable "node_min" {
  type    = number
  default = 1
}

variable "node_max" {
  type    = number
  default = 4
}

variable "api_allowed_cidrs" {
  type        = list(string)
  description = "CIDRs allowed to reach the K8s API"
  default     = ["0.0.0.0/0"]
}

variable "labels" {
  type    = map(string)
  default = {}
}
