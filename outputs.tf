output "name" {
  value = local.name
}

output "url" {
  value = "https://${local.fqdn}/"
}

output "admin_url" {
  value = "https://${local.fqdn}/wp-admin/"
}

output "ip" {
  value = digitalocean_droplet.lab.ipv4_address
}

output "ssh_command" {
  value = "ssh -i ${abspath(local_sensitive_file.ssh_key.filename)} -o UserKnownHostsFile=${abspath(local.lab_dir)}/known_hosts -o StrictHostKeyChecking=accept-new root@${digitalocean_droplet.lab.ipv4_address}"
}

output "allowed_cidrs" {
  value = local.allowed_cidrs
}

output "plugins" {
  value = var.plugins
}

output "admin" {
  value     = local.admin
  sensitive = true
}

output "users" {
  value     = local.users
  sensitive = true
}

output "db" {
  value     = local.db
  sensitive = true
}
