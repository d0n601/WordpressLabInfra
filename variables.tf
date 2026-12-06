variable "do_token" {
  description = "DigitalOcean API token (supplied by ./lab from DIGITALOCEAN_TOKEN)."
  type        = string
  sensitive   = true
}

variable "domain" {
  description = "Existing DigitalOcean-hosted domain. Labs are served at <workspace>.<domain>."
  type        = string
}

variable "region" {
  type    = string
  default = "nyc3"
}

variable "size" {
  type    = string
  default = "s-1vcpu-1gb"
}

variable "image" {
  type    = string
  default = "ubuntu-26-04-x64"
}

variable "php_version" {
  description = "PHP version like \"8.4\". Empty = newest available (ondrej/php PPA, else distro)."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^([0-9]+\\.[0-9]+)?$", var.php_version))
    error_message = "php_version must be empty or MAJOR.MINOR, e.g. 8.4."
  }
}

variable "allowed_cidrs" {
  description = "CIDRs allowed to reach the droplet. Empty = auto-detect your current public IPv4."
  type        = list(string)
  default     = []
}

variable "admin_email" {
  type    = string
  default = ""
}

variable "users" {
  description = "Extra WordPress users keyed by login."
  type = map(object({
    role  = string
    email = optional(string)
  }))
  default = {}

  validation {
    condition = alltrue([
      for u in values(var.users) : contains(["administrator", "editor", "author", "contributor", "subscriber"], u.role)
    ])
    error_message = "User roles must be one of: administrator, editor, author, contributor, subscriber."
  }

  validation {
    condition     = alltrue([for login in keys(var.users) : can(regex("^[A-Za-z0-9._-]+$", login))])
    error_message = "User logins may contain only letters, digits, '.', '_' and '-'."
  }
}

variable "plugins" {
  description = "wordpress.org plugin slugs to install and activate, optionally pinned to a version."
  type = list(object({
    slug    = string
    version = optional(string)
  }))
  default = []

  validation {
    condition = alltrue([
      for p in var.plugins : can(regex("^[a-z0-9_-]+$", p.slug)) && (p.version == null || can(regex("^[A-Za-z0-9._-]+$", p.version)))
    ])
    error_message = "Plugin slugs must match ^[a-z0-9_-]+$ and versions ^[A-Za-z0-9._-]+$."
  }
}
