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

  validation {
    condition     = contains(keys(var.hostnames), "production") && contains(keys(var.hostnames), "staging")
    error_message = "hostnames needs a production and a staging entry."
  }
}

variable "vpc_cidr" {
  description = "Address range of the VPC; each subnet gets a /24 of it."
  type        = string
  default     = "10.20.0.0/16"
}

variable "server_count" {
  description = "Servers in the Auto Scaling group, spread over the two availability zones. Two is the fewest that survive the loss of one server or one zone."
  type        = number
  default     = 2

  validation {
    condition     = var.server_count >= 1 && var.server_count <= 4 && floor(var.server_count) == var.server_count
    error_message = "server_count must be a whole number from 1 to 4."
  }
}

variable "repository" {
  description = "Git repository that a server gets its configuration from (ansible/). Public: a server has no GitHub credentials."
  type        = string
  default     = "https://github.com/thientr18/roombook-platform.git"
}

variable "server_commit" {
  description = "Commit that a server configures itself from. scripts/lib.sh passes the last one that changed ansible/, so only such a change makes new servers."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{40}$", var.server_commit))
    error_message = "server_commit must be a full commit ID."
  }
}

variable "instance_type" {
  description = "x86 (AMD): 2 vCPU, 4 GB. ADR 2 explains why not Intel or Graviton."
  type        = string
  default     = "t3a.medium"
}

variable "root_volume_gb" {
  description = "Size of each server's encrypted gp3 root volume."
  type        = number
  default     = 30
}

variable "db_instance_class" {
  description = "RDS instance class of PostgreSQL: Graviton, 2 vCPU, 1 GB. Multi-AZ runs two of them."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_storage_gb" {
  description = "gp3 storage of PostgreSQL. Storage autoscaling may grow it to five times this instead of letting it fill up."
  type        = number
  default     = 20

  validation {
    condition     = var.db_storage_gb >= 20 && var.db_storage_gb <= 200
    error_message = "db_storage_gb must be from 20 (the gp3 minimum) to 200."
  }
}

variable "cache_node_type" {
  description = "ElastiCache node type of every Valkey node: Graviton, 0.5 GB."
  type        = string
  default     = "cache.t4g.micro"
}

variable "restore_snapshot" {
  description = "RDS snapshot that PostgreSQL is created from. scripts/cloud-up.sh passes the newest final snapshot; empty, the very first build, creates an empty database."
  type        = string
  default     = ""

  validation {
    condition     = var.restore_snapshot == "" || can(regex("^[a-zA-Z][a-zA-Z0-9-]{0,254}$", var.restore_snapshot))
    error_message = "restore_snapshot must be an RDS snapshot identifier, or empty."
  }
}

variable "first_build" {
  description = "The database starts empty in this session: let the servers use its admin password to create the roles and databases. scripts/cloud-up.sh decides."
  type        = bool
  default     = false
}

variable "nightly_stop" {
  description = "When the servers go to zero and the database stops, in case make cloud-down was forgotten. The second time is for a session that began after the first."
  type = object({
    hours    = list(number)
    timezone = string
  })
  default = {
    hours    = [3, 23]
    timezone = "Asia/Ho_Chi_Minh"
  }

  validation {
    condition     = length(var.nightly_stop.hours) > 0 && alltrue([for h in var.nightly_stop.hours : h >= 0 && h <= 23 && floor(h) == h])
    error_message = "nightly_stop.hours must be whole hours from 0 to 23."
  }
}
