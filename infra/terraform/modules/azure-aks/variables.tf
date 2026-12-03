variable "name" {
  type = string
}

variable "location" {
  type    = string
  default = "southeastasia"
}

variable "kubernetes_version" {
  type    = string
  default = null
}

variable "vm_size" {
  type        = string
  description = "Check quota in your region: az vm list-usage -l <region>"
  default     = "Standard_D2as_v5"
}

variable "node_min" {
  type    = number
  default = 1
}

variable "node_max" {
  type    = number
  default = 4
}

variable "spot_enabled" {
  type    = bool
  default = true
}

variable "api_allowed_cidrs" {
  type        = list(string)
  description = "Authorized IP ranges for the API server. Empty list = open."
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}
