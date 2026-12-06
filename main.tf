locals {
  name    = terraform.workspace
  fqdn    = "${local.name}.${var.domain}"
  lab_dir = "${path.module}/labs/${local.name}"

  allowed_cidrs = length(var.allowed_cidrs) > 0 ? var.allowed_cidrs : ["${trimspace(data.http.my_ip[0].response_body)}/32"]

  admin = {
    user     = "admin-${random_string.admin_suffix.result}"
    password = random_password.admin.result
    email    = var.admin_email != "" ? var.admin_email : "admin@${local.fqdn}"
  }

  users = {
    for login, u in var.users : login => {
      role     = u.role
      email    = coalesce(u.email, "${login}@${local.fqdn}")
      password = random_password.user[login].result
    }
  }

  db = {
    name     = "wordpress"
    user     = "wp"
    password = random_password.db.result
  }

  # Wildcard cert for *.<domain>, issued locally by the ./cert module (./lab cert).
  cert_dir      = "${path.module}/certs/${var.domain}"
  tls_fullchain = fileexists("${local.cert_dir}/fullchain.pem") ? file("${local.cert_dir}/fullchain.pem") : ""
  tls_privkey   = fileexists("${local.cert_dir}/privkey.pem") ? file("${local.cert_dir}/privkey.pem") : ""

  # Uploaded over SSH (not user_data, which any SSRF on the box could read from
  # the metadata service) and shredded by the provision script when it exits.
  # No DigitalOcean token ever reaches the droplet.
  provision_config = {
    fqdn        = local.fqdn
    site_title  = "WP Lab: ${local.name}"
    php_version = var.php_version
    admin       = local.admin
    db          = local.db
    users       = local.users
    plugins     = var.plugins
    tls = {
      fullchain = local.tls_fullchain
      privkey   = local.tls_privkey
    }
  }
}

data "http" "my_ip" {
  count = length(var.allowed_cidrs) == 0 ? 1 : 0
  url   = "https://ipv4.icanhazip.com"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && can(cidrhost("${trimspace(self.response_body)}/32", 0))
      error_message = "Could not detect your public IPv4; pass --allow <cidr> to ./lab."
    }
  }
}

# --- Credentials (regenerated whenever a lab is created) ---------------------

resource "random_string" "admin_suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "random_password" "admin" {
  length           = 24
  override_special = "-_.~^"
}

resource "random_password" "db" {
  length           = 24
  override_special = "-_.~^"
}

resource "random_password" "user" {
  for_each         = var.users
  length           = 24
  override_special = "-_.~^"
}

# --- SSH access ---------------------------------------------------------------

resource "tls_private_key" "ssh" {
  algorithm = "ED25519"
}

resource "digitalocean_ssh_key" "lab" {
  name       = "wp-lab-${local.name}"
  public_key = tls_private_key.ssh.public_key_openssh
}

resource "local_sensitive_file" "ssh_key" {
  content              = tls_private_key.ssh.private_key_openssh
  filename             = "${local.lab_dir}/id_ed25519"
  file_permission      = "0600"
  directory_permission = "0700"
}

# --- Droplet ------------------------------------------------------------------

# Changing users/plugins/PHP rebuilds the droplet from scratch so
# every lab starts clean.
resource "terraform_data" "config_fingerprint" {
  input = sha256(jsonencode([var.users, var.plugins, var.php_version, var.domain]))
}

resource "digitalocean_droplet" "lab" {
  name     = "wp-lab-${local.name}"
  image    = var.image
  region   = var.region
  size     = var.size
  ssh_keys = [digitalocean_ssh_key.lab.id]
  tags     = ["wp-lab", "wp-lab-${local.name}"]

  lifecycle {
    replace_triggered_by = [terraform_data.config_fingerprint]

    precondition {
      condition     = local.name != "default" && can(regex("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$", local.name))
      error_message = "Select a lab workspace (DNS-safe name), e.g. via ./lab up <name>; the default workspace is not used."
    }

    precondition {
      condition     = local.tls_fullchain != "" && local.tls_privkey != ""
      error_message = "No wildcard certificate in certs/${var.domain}/. Run ./lab cert first."
    }
  }
}

resource "digitalocean_firewall" "lab" {
  name        = "wp-lab-${local.name}"
  droplet_ids = [digitalocean_droplet.lab.id]

  dynamic "inbound_rule" {
    for_each = toset(["22", "80", "443"])
    content {
      protocol         = "tcp"
      port_range       = inbound_rule.value
      source_addresses = local.allowed_cidrs
    }
  }

  inbound_rule {
    protocol         = "icmp"
    source_addresses = local.allowed_cidrs
  }

  outbound_rule {
    protocol              = "tcp"
    port_range            = "1-65535"
    destination_addresses = ["0.0.0.0/0", "::/0"]
  }

  outbound_rule {
    protocol              = "udp"
    port_range            = "1-65535"
    destination_addresses = ["0.0.0.0/0", "::/0"]
  }

  outbound_rule {
    protocol              = "icmp"
    destination_addresses = ["0.0.0.0/0", "::/0"]
  }
}

resource "digitalocean_record" "lab" {
  domain = var.domain
  type   = "A"
  name   = local.name
  value  = digitalocean_droplet.lab.ipv4_address
  ttl    = 60
}

# --- Provisioning (apply only returns once WordPress is up on HTTPS) ----------

resource "terraform_data" "provision" {
  triggers_replace = [digitalocean_droplet.lab.id]
  depends_on       = [digitalocean_firewall.lab, digitalocean_record.lab]

  connection {
    type        = "ssh"
    host        = digitalocean_droplet.lab.ipv4_address
    user        = "root"
    private_key = tls_private_key.ssh.private_key_openssh
    timeout     = "5m"
  }

  provisioner "file" {
    content     = jsonencode(local.provision_config)
    destination = "/root/lab-config.json"
  }

  provisioner "file" {
    source      = "${path.module}/scripts/provision.sh"
    destination = "/root/provision.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /root/lab-config.json",
      "cloud-init status --wait >/dev/null 2>&1 || true",
      "bash /root/provision.sh /root/lab-config.json",
    ]
  }
}
