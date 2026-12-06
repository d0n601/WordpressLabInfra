#!/usr/bin/env bash
# Provisions a WordPress security research lab on a fresh Ubuntu droplet.
# Uploaded and run as root by Terraform:  bash /root/provision.sh /root/lab-config.json
# The config file (credentials + TLS key) is shredded when this script exits.
set -euo pipefail

CONFIG=${1:-/root/lab-config.json}
LOG=/var/log/lab-provision.log
WP_PATH=/var/www/wordpress
TLS_DIR=/etc/ssl/wp-lab
export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -q -o DPkg::Lock::Timeout=600
  -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

exec > >(tee -a "$LOG") 2>&1
cleanup() { shred -u "$CONFIG" 2>/dev/null || true; }
trap cleanup EXIT
trap 'echo "==> [lab] FAILED at line $LINENO (see $LOG)"' ERR

step() { printf '\n==> [lab] %s\n' "$*"; }

# ---------------------------------------------------------------------------
step "Base system"
if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
  fallocate -l 1G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
"${APT[@]}" update
"${APT[@]}" install jq curl ca-certificates unzip software-properties-common

cfg() { jq -r "$1" "$CONFIG"; }
FQDN=$(cfg .fqdn)
PHP_VERSION=$(cfg '.php_version // ""')

hostnamectl set-hostname "$FQDN"
# WordPress loopback requests (cron, site health) must not leave the box: the
# cloud firewall only admits the operator's IP, not the droplet's own.
grep -qE "^127\.0\.0\.1\s+$FQDN\b" /etc/hosts || echo "127.0.0.1 $FQDN" >> /etc/hosts

"${APT[@]}" full-upgrade

# ---------------------------------------------------------------------------
step "Apache, MySQL, PHP"
if add-apt-repository -y -n ppa:ondrej/php && "${APT[@]}" update; then
  echo "Using ondrej/php PPA"
else
  echo "ondrej/php PPA unavailable for this release; using distro PHP"
  rm -f /etc/apt/sources.list.d/ondrej-*
  "${APT[@]}" update
fi

P="php${PHP_VERSION}"
"${APT[@]}" install apache2 mysql-server "$P" "libapache2-mod-$P" \
  "$P-mysql" "$P-curl" "$P-gd" "$P-intl" "$P-mbstring" "$P-xml" "$P-zip" \
  "$P-imagick" "$P-bcmath"

PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
for sapi in apache2 cli; do
  cat > "/etc/php/$PHPV/$sapi/conf.d/99-lab.ini" <<'EOF'
memory_limit = 256M
upload_max_filesize = 64M
post_max_size = 64M
max_execution_time = 120
EOF
done

cat > /etc/mysql/mysql.conf.d/zz-lab.cnf <<'EOF'
[mysqld]
performance_schema = OFF
innodb_buffer_pool_size = 128M
max_connections = 40
EOF
systemctl restart mysql

DB_NAME=$(cfg .db.name)
DB_USER=$(cfg .db.user)
DB_PASS=$(cfg .db.password)
mysql <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
ALTER USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';
FLUSH PRIVILEGES;
SQL

# ---------------------------------------------------------------------------
step "WP-CLI"
curl -fsSL -o /usr/local/bin/wp-cli.phar \
  https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
chmod 755 /usr/local/bin/wp-cli.phar
install -d -o www-data -g www-data "$WP_PATH" /var/www/.wp-cli /var/log/wp-lab
# `wp` always runs as www-data against the lab site, so files stay web-owned.
cat > /usr/local/bin/wp <<EOF
#!/bin/sh
exec sudo -u www-data -H php /usr/local/bin/wp-cli.phar --path=$WP_PATH "\$@"
EOF
chmod 755 /usr/local/bin/wp
wp --info

# ---------------------------------------------------------------------------
step "WordPress core"
if ! wp core is-installed 2>/dev/null; then
  [ -f "$WP_PATH/wp-load.php" ] || wp core download --quiet
  if [ ! -f "$WP_PATH/wp-config.php" ]; then
    wp config create --dbname="$DB_NAME" --dbuser="$DB_USER" --dbpass="$DB_PASS" \
      --dbhost=localhost --dbcharset=utf8mb4 --quiet
  fi
  wp core install --url="https://$FQDN" --title="$(cfg .site_title)" \
    --admin_user="$(cfg .admin.user)" --admin_password="$(cfg .admin.password)" \
    --admin_email="$(cfg .admin.email)" --skip-email
else
  wp user update "$(cfg .admin.user)" --user_pass="$(cfg .admin.password)" --skip-email
fi

# Research-friendly settings: log errors outside the docroot, never auto-update
# (the plugin versions under test must stay put).
wp config set WP_DEBUG true --raw
wp config set WP_DEBUG_LOG /var/log/wp-lab/debug.log
wp config set WP_DEBUG_DISPLAY false --raw
wp config set AUTOMATIC_UPDATER_DISABLED true --raw
wp config set WP_AUTO_UPDATE_CORE false --raw
wp config set FS_METHOD direct
wp option update home "https://$FQDN"
wp option update siteurl "https://$FQDN"

cat > "$WP_PATH/.htaccess" <<'EOF'
# BEGIN WordPress
<IfModule mod_rewrite.c>
RewriteEngine On
RewriteRule .* - [E=HTTP_AUTHORIZATION:%{HTTP:Authorization}]
RewriteBase /
RewriteRule ^index\.php$ - [L]
RewriteCond %{REQUEST_FILENAME} !-f
RewriteCond %{REQUEST_FILENAME} !-d
RewriteRule . /index.php [L]
</IfModule>
# END WordPress
EOF
chown www-data:www-data "$WP_PATH/.htaccess"
wp rewrite structure '/%postname%/'

# ---------------------------------------------------------------------------
step "Users"
mapfile -t USERS < <(jq -c '.users | to_entries[]' "$CONFIG")
for u in "${USERS[@]}"; do
  login=$(jq -r .key <<<"$u")
  role=$(jq -r .value.role <<<"$u")
  email=$(jq -r .value.email <<<"$u")
  pass=$(jq -r .value.password <<<"$u")
  if wp user get "$login" --field=ID >/dev/null 2>&1; then
    wp user update "$login" --role="$role" --user_email="$email" --user_pass="$pass" --skip-email
  else
    wp user create "$login" "$email" --role="$role" --user_pass="$pass"
  fi
  echo "user $login ($role)"
done

# ---------------------------------------------------------------------------
step "Plugins"
mapfile -t PLUGINS < <(jq -c '.plugins[]' "$CONFIG")
for p in "${PLUGINS[@]}"; do
  slug=$(jq -r .slug <<<"$p")
  version=$(jq -r '.version // empty' <<<"$p")
  args=("$slug" --activate --force)
  if [ -n "$version" ]; then args+=(--version="$version"); fi
  wp plugin install "${args[@]}"   # failure is fatal: a bad slug fails the apply
done
wp plugin auto-updates disable --all >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
step "TLS certificate (wildcard, issued on the operator's machine)"
install -d -m 755 "$TLS_DIR"
cfg .tls.fullchain > "$TLS_DIR/fullchain.pem"
install -m 600 /dev/null "$TLS_DIR/privkey.pem"
cfg .tls.privkey > "$TLS_DIR/privkey.pem"
openssl x509 -in "$TLS_DIR/fullchain.pem" -noout -subject -enddate
openssl x509 -in "$TLS_DIR/fullchain.pem" -noout -checkhost "$FQDN" | grep -q 'does match' ||
  { echo "certificate does not cover $FQDN"; exit 1; }

# ---------------------------------------------------------------------------
step "Apache virtual host"
cat > /etc/apache2/sites-available/wp-lab.conf <<EOF
<VirtualHost *:80>
    ServerName $FQDN
    Redirect permanent / https://$FQDN/
</VirtualHost>

<VirtualHost *:443>
    ServerName $FQDN
    DocumentRoot $WP_PATH

    <Directory $WP_PATH>
        Options FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    SSLEngine on
    SSLCertificateFile $TLS_DIR/fullchain.pem
    SSLCertificateKeyFile $TLS_DIR/privkey.pem

    ErrorLog \${APACHE_LOG_DIR}/wp-lab-error.log
    CustomLog \${APACHE_LOG_DIR}/wp-lab-access.log combined
</VirtualHost>
EOF
a2enmod -q rewrite ssl headers
a2dissite -q 000-default || true
a2ensite -q wp-lab
apache2ctl configtest
systemctl restart apache2

# ---------------------------------------------------------------------------
step "Smoke test"
curl -fsS -o /dev/null -w "GET https://$FQDN/ -> %{http_code}\n" "https://$FQDN/"

php -v | head -1
echo "WordPress $(wp core version)"
wp plugin list --fields=name,status,version
wp user list --fields=user_login,roles

touch /root/lab-provision.ok
step "Done: https://$FQDN/"
