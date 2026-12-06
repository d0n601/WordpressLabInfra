# Wildcard certificate for *.<domain>, issued once on the operator's machine via
# DNS-01 (DigitalOcean) and reused by every lab. Re-applying renews it once
# fewer than 30 days remain. Driven by `./lab cert` (and automatically by `./lab up`).

variable "do_token" {
  description = "DigitalOcean token used for the DNS-01 challenge (domain read/write is enough)."
  type        = string
  sensitive   = true
}

variable "domain" {
  type = string
}

provider "acme" {
  server_url = "https://acme-v02.api.letsencrypt.org/directory"
}

locals {
  out_dir = "${path.module}/../certs/${var.domain}"
}

resource "tls_private_key" "account" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "acme_registration" "this" {
  account_key_pem = tls_private_key.account.private_key_pem
}

resource "acme_certificate" "wildcard" {
  account_key_pem           = acme_registration.this.account_key_pem
  common_name               = "*.${var.domain}"
  subject_alternative_names = [var.domain]
  key_type                  = "P256"
  min_days_remaining        = 30
  # Use public resolvers to check propagation; LAN resolvers often cache stale answers.
  recursive_nameservers = ["1.1.1.1:53", "8.8.8.8:53"]

  dns_challenge {
    provider = "digitalocean"
    config = {
      DO_AUTH_TOKEN          = var.do_token
      DO_TTL                 = "30"
      DO_PROPAGATION_TIMEOUT = "300"
      DO_POLLING_INTERVAL    = "10"
    }
  }
}

resource "local_file" "fullchain" {
  content         = "${acme_certificate.wildcard.certificate_pem}${acme_certificate.wildcard.issuer_pem}"
  filename        = "${local.out_dir}/fullchain.pem"
  file_permission = "0644"
}

resource "local_sensitive_file" "privkey" {
  content              = acme_certificate.wildcard.private_key_pem
  filename             = "${local.out_dir}/privkey.pem"
  file_permission      = "0600"
  directory_permission = "0700"
}

output "names" {
  value = concat([acme_certificate.wildcard.common_name], tolist(acme_certificate.wildcard.subject_alternative_names))
}

output "not_after" {
  value = acme_certificate.wildcard.certificate_not_after
}
