variable "name" {
  type    = string
  default = "mcaiops-azure"
}

variable "subscription_id" {
  type = string
}

variable "location" {
  type    = string
  default = "southeastasia"
}

variable "api_allowed_cidrs" {
  type    = list(string)
  default = []
}

variable "github_repo" {
  type    = string
  default = ""
}
