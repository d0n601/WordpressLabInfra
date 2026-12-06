# WordPress Security Research Lab

One command creates a disposable DigitalOcean droplet: Ubuntu 26.04 LTS with Apache, MySQL, the newest PHP and the latest WordPress. You get a random admin, the extra users you ask for, the plugins you ask for (installed and active), and a browser-trusted HTTPS certificate. Every lab gets new credentials.

## Setup

```sh
cp lab.conf.example lab.conf          # set DOMAIN (its DNS must be on DigitalOcean)
export DIGITALOCEAN_TOKEN=dop_v1_...  # or put it in lab.conf
```

Requires `terraform` (>= 1.6), `jq`, `ssh` and `column`. Run `./lab` from any directory.

## Usage

```sh
./lab up cf7 -p contact-form-7@5.9 -p hello-dolly -u ed:editor -u sam:subscriber:sam@example.com
./lab creds cf7            # table
./lab creds cf7 --json     # for scripts (also stored at labs/cf7/creds.json)
./lab ssh cf7 wp plugin list
./lab list
./lab refresh cf7          # re-apply saved settings, e.g. after your IP changed
./lab cert                 # issue/renew the wildcard cert (normally automatic)
./lab down cf7
```

- **Roles:** `administrator`, `editor`, `author`, `contributor`, `subscriber`. WordPress has no "guest" role. To test as a guest, send requests while logged out.
- **`--php 8.4`:** pins a PHP version (from the ondrej/php PPA). The default is the newest available.
- **Rebuilds:** running `./lab up` again on an existing name with different users, plugins or PHP version rebuilds the droplet from scratch. Passwords stay the same until you run `down`.
- A failed plugin install (for example, a mistyped slug) makes `up` fail. `./lab down <name>` cleans up.

## What you get

| | |
|---|---|
| Droplet | `s-1vcpu-1gb` ($6/mo) + 1 GB swap. Change with `--size` or `SIZE`. |
| Access | A DO Cloud Firewall allows ports 22/80/443 only from your public IPv4. It is detected automatically; override it with `--allow CIDR`. |
| TLS | One Let's Encrypt wildcard certificate (`*.DOMAIN` + `DOMAIN`), shared by every lab. HTTP redirects to HTTPS. |
| WordPress | Auto-updates off for core and plugins, so the versions under test stay put. `WP_DEBUG` is on and logs to `/var/log/wp-lab/debug.log` (outside the docroot). Permalinks are `/%postname%/`. |
| On the box | `wp …` runs WP-CLI as `www-data`. The provisioning log is `/var/log/lab-provision.log`. |

## Certificates

Your machine issues the wildcard certificate with the `cert/` Terraform module (ACME DNS-01 through the DigitalOcean API) and saves it in `certs/<domain>/`. `./lab up` reissues it automatically when it's missing or has fewer than 30 days left. Otherwise no new certificate is needed, however many labs you build, so Let's Encrypt rate limits don't come into play. The certificate transparency logs only show `*.DOMAIN`, never individual lab names.

A running lab keeps the certificate it was built with. After a renewal, rebuild any lab that will outlive the old certificate.

`./lab cert --force` reissues the certificate immediately. That counts against the Let's Encrypt limit of 5 identical certificates per week.

## Security notes

- Credentials and the TLS key are uploaded over SSH, not through `user_data`. An SSRF in a plugin under test therefore can't read them from the droplet metadata service. The uploaded config file is shredded once provisioning finishes. **No DigitalOcean token ever reaches a droplet.**
- Every lab has the same wildcard private key. If a lab is compromised, that key is exposed, so use this only on a throwaway research domain. Fix it with `./lab cert --force` and rebuild the labs.
- If `CERTBOT_DO_TOKEN` is set, the certificate step uses it instead of your main token. Give it only domain read/write scope.
- Terraform state (`terraform.tfstate.d/`, `cert/terraform.tfstate`), `labs/` and `certs/` hold plaintext credentials and private keys. All of them are gitignored.

## Layout

`versions.tf`, `variables.tf`, `main.tf` and `outputs.tf` hold the per-lab Terraform config (one workspace per lab). `cert/` holds the wildcard certificate module. `scripts/provision.sh` sets up the droplet. `lab` is the CLI wrapper.
