---
name: wordpress-lab
description: Spin up, use, and tear down disposable WordPress security-research labs on DigitalOcean with this repo's ./lab CLI. Each lab is a real HTTPS WordPress site with a random admin, extra users with chosen roles (editor, author, contributor, subscriber), and specific plugin versions installed and active. Use this whenever you need a live WordPress target. That includes confirming a suspected plugin vulnerability, testing a PoC or exploit, reproducing a CVE against a pinned plugin version, comparing vulnerable and patched versions, checking which role can reach an endpoint, or running scanners or automated tests against WordPress. It applies even if the user just says "get me a WordPress instance with plugin X" or "test this against a real site". Also use it to list, inspect, SSH into, or destroy existing labs.
---

# WordPress research labs (`./lab`)

This repo builds throwaway WordPress targets for security research. One command creates a firewalled droplet with WordPress, the users and plugins you ask for, and a trusted TLS certificate. It writes the credentials to a JSON file for your scripts to use, and one command destroys it all.

Run every command from the repo root (the directory that contains `lab` and `main.tf`).

## Before you start

- **`lab.conf` must exist.** It holds `DOMAIN` and the DigitalOcean token(s), and it is gitignored. If it's missing, ask the user. Don't invent a domain, and never print, copy or commit the tokens.
- **Outbound network access is required** for the DigitalOcean API, SSH to the droplet, the ACME DNS challenge and IP detection. If your shell is sandboxed, these commands need to run outside the sandbox.
- **Only the machine that runs `./lab up` can reach the lab.** The cloud firewall admits the public IPv4 detected at build time. If you test from somewhere else, pass `--allow <cidr>` (repeatable). Don't open labs to the internet (`0.0.0.0/0`), because they run deliberately vulnerable code.
- **Labs cost money while they exist** (about $6/month, billed hourly). Destroy the labs you create when the task is done, unless the user wants them kept.

## Core workflow

### 1. Check what already exists

```sh
./lab list
```

Running `./lab up` on a name that already exists **re-applies that lab**. If its users, plugins or PHP version change, the droplet is rebuilt and all data on it is lost. Pick a new name unless you're deliberately changing your own lab. Treat labs you didn't create as the user's: don't rebuild or destroy them without asking.

### 2. Create the lab

```sh
./lab up <name> [-p slug[@version]]... [-u login:role[:email]]... [--php X.Y] [--allow CIDR]...
```

- **`<name>`:** lowercase letters, digits and hyphens, up to 32 characters. It becomes `https://<name>.<DOMAIN>/`. Neutral names such as `t1` or `cf7a` are fine.
- **`-p slug@version`:** a wordpress.org plugin, installed and activated. To reproduce a CVE, pin the last vulnerable version, for example `-p contact-form-7@5.9`. Leave off `@version` for the latest. A wrong slug or version fails the whole build. That's deliberate: it stops you testing a lab that's missing the plugin.
- **`-u login:role`:** the role must be `administrator`, `editor`, `author`, `contributor` or `subscriber`. WordPress has no "guest" role; test as a guest by sending requests without logging in. Add one user per role your test needs, such as a `subscriber` to test whether low-privilege users can reach an endpoint.
- **`--php 8.4`:** pins PHP. The default is the newest version.

A build takes **about 5 minutes**, and `up` only returns once the site is serving HTTPS (or the build has failed). Run it with a long timeout (about 10 minutes) or in the background. Don't treat the lab as ready until the command exits successfully.

### 3. Read the credentials

`up` prints a table and writes **`labs/<name>/creds.json`**. Read the JSON instead of parsing the table:

```json
{
  "name": "t1",
  "url": "https://t1.example.com/",
  "admin_url": "https://t1.example.com/wp-admin/",
  "ip": "203.0.113.10",
  "ssh_command": "ssh -i …/labs/t1/id_ed25519 … root@203.0.113.10",
  "allowed_cidrs": ["198.51.100.7/32"],
  "plugins": [{"slug": "contact-form-7", "version": "5.9"}],
  "admin": {"user": "admin-ab12cd", "password": "…", "email": "…"},
  "users": {"ed": {"role": "editor", "password": "…", "email": "…"}},
  "db": {"name": "wordpress", "user": "wp", "password": "…"}
}
```

The admin username is random (`admin-xxxxxx`), so always read it from the file. `./lab creds <name> --json` reprints the JSON at any time.

### 4. Test

**Log in with a browser-style cookie session**, as needed for `wp-admin` pages and for `admin-ajax.php` calls that check a nonce:

```sh
C=labs/t1/creds.json; U=$(jq -r .url "$C"); jar=$(mktemp)
curl -sS -c "$jar" -b 'wordpress_test_cookie=WP Cookie check' -o /dev/null \
  --data-urlencode "log=ed" --data-urlencode "pwd=$(jq -r .users.ed.password "$C")" \
  -d testcookie=1 "${U}wp-login.php"
curl -sS -b "$jar" "${U}wp-admin/profile.php"   # 200 = logged in; 302 to wp-login = failed
```

To get a nonce, fetch the admin page that outputs it while logged in, then extract it from the HTML or inline JS.

**For the REST API, use an application password.** It's simpler than cookies plus nonces:

```sh
AP=$(./lab ssh t1 wp user application-password create ed test --porcelain)
curl -sS -u "ed:$AP" "${U}wp-json/wp/v2/users/me"
```

**Run commands on the box:** `./lab ssh <name> <command>` runs as root. On the droplet, `wp` is WP-CLI running as `www-data` against the site, so no `--path` or `--allow-root` is needed:

```sh
./lab ssh t1 wp plugin list
./lab ssh t1 wp option get siteurl
./lab ssh t1 tail -n 50 /var/log/wp-lab/debug.log
```

**Useful logs on the box:**
- `/var/log/wp-lab/debug.log`: PHP notices and errors from `WP_DEBUG`. It's written outside the docroot, and it's often the fastest way to confirm you reached a vulnerable code path.
- `/var/log/apache2/wp-lab-access.log` and `/var/log/apache2/wp-lab-error.log`
- `/var/log/lab-provision.log`: the build log.

**Switch plugin versions without a rebuild.** That's faster than `up` when comparing vulnerable and patched versions:

```sh
./lab ssh t1 wp plugin install contact-form-7 --version=5.9.2 --force --activate
```

Auto-updates are off for core and plugins, so a pinned version stays put.

**Plugins that aren't on wordpress.org** (closed or removed plugins, local zips): copy the zip up with the lab's key, then install it:

```sh
KEY=labs/t1/id_ed25519; KH=labs/t1/known_hosts; IP=$(jq -r .ip labs/t1/creds.json)
scp -i "$KEY" -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=accept-new plugin.zip "root@$IP:/tmp/"
./lab ssh t1 'chmod 644 /tmp/plugin.zip && wp plugin install /tmp/plugin.zip --activate'
```

For a clean baseline to repeat an exploit against, rebuild the lab with `./lab down <name>` followed by `./lab up <name> …`.

### 5. Tear down

```sh
./lab down <name>
```

This prints the credentials it's about to discard, then destroys the droplet, firewall, DNS record, SSH key and everything under `labs/<name>/`. Run it for every lab you created once you're done, and tell the user which labs you destroyed. If you leave a lab running on purpose, say so and give its URL.

## When things go wrong

| Symptom | What to do |
|---|---|
| `up` fails during `terraform_data.provision` | The last lines of output show the failing step. Common causes: a mistyped plugin slug, or a version that doesn't exist. Fix the arguments and run `./lab down <name>`, then `./lab up` again. |
| `up` fails before the droplet exists (`DOMAIN not set`, token missing, IP detection failed) | Check `lab.conf` and network access. Pass `--allow <cidr>` if IP detection fails. |
| Requests to the lab time out | Your public IP has probably changed. Run `./lab refresh <name>`, which re-applies the saved settings and updates the firewall without rebuilding. Also check you're testing from the machine that ran `up`. |
| Certificate errors | Run `./lab cert` to check or renew the wildcard certificate. Avoid `./lab cert --force`: each forced reissue uses one of Let's Encrypt's 5 identical certificates per week. |

## Things to leave alone

- **`certs/`, `cert/terraform.tfstate`, `terraform.tfstate.d/`, `labs/`, `lab.conf`:** these hold private keys, credentials and Terraform state. They're gitignored. Don't delete them, edit them by hand, commit them or paste their contents anywhere.
- **The `default` Terraform workspace:** labs live in their own workspaces. Use `./lab` instead of running `terraform` directly, so the workspace, variables and credential files stay consistent.
