variable "project" {
  description = "Prefix of every name, and the value of the Project tag."
  type        = string
  default     = "roombook"
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "ap-southeast-1"
}

variable "owner" {
  description = "Value of the Owner tag."
  type        = string
}

variable "domain" {
  description = "Cloudflare zone that serves RoomBook."
  type        = string
}

variable "hostnames" {
  description = "Environment => host name inside var.domain. One level deep, so Cloudflare's free certificate covers them."
  type        = map(string)
  default = {
    production = "rooms"
    staging    = "rooms-staging"
  }
}

variable "vpc_cidr" {
  description = "Address range of the VPC; each subnet gets a /24 of it."
  type        = string
  default     = "10.20.0.0/16"
}

variable "instance_type" {
  description = "x86 (AMD): 2 vCPU, 4 GB. ADR 2 explains why not Intel or Graviton."
  type        = string
  default     = "t3a.medium"
}

variable "root_volume_gb" {
  description = "Size of the encrypted gp3 root volume."
  type        = number
  default     = 30
}

variable "nightly_stop" {
  description = "When EventBridge Scheduler stops the server in case make cloud-down was forgotten."
  type = object({
    cron     = string
    timezone = string
  })
  default = {
    cron     = "cron(0 23 * * ? *)"
    timezone = "Asia/Ho_Chi_Minh"
  }
}
