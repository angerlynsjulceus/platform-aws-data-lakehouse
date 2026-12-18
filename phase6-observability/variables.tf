variable "yourname" {
  type = string
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "alert_email" {
  description = "Email address to receive pipeline failure alerts via SNS."
  type        = string
}

variable "tags" {
  type = map(string)
  default = {
    project     = "sales-intelligence"
    environment = "dev"
    managed_by  = "terraform"
  }
}
