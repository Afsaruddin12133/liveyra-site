#!/usr/bin/env bash
# Liveyra static site -> VPS (Ubuntu/Debian + nginx).
#
# Usage:
#   ./deploy/vps-deploy.sh <VPS_IP> [user] [domain]
#   ./deploy/vps-deploy.sh 203.0.113.10 root liveyra.com
#
# First run : installs nginx, writes the site config, uploads the files.
# Next runs : just uploads the changed files (setup steps are idempotent).
#
# Password: ssh asks for it ONCE. The connection is kept open (ControlMaster)
# and reused for every step, so nothing is stored in a file or in this script.
# Optional: INSTALL_KEY=1 copies your public key so later updates need no password.
# Optional: SSL=1 gets a Let's Encrypt certificate (DNS must already point at the VPS).
set -euo pipefail

HOST="${1:?usage: $0 <VPS_IP> [user] [domain]}"
USER_NAME="${2:-root}"
DOMAIN="${3:-liveyra.com}"
WEBROOT="/var/www/liveyra"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

CTL_DIR="$(mktemp -d)"
SSH_OPTS=(-o ControlMaster=auto -o "ControlPath=$CTL_DIR/cm" -o ControlPersist=10m -o StrictHostKeyChecking=accept-new)
TARGET="$USER_NAME@$HOST"
cleanup() { ssh "${SSH_OPTS[@]}" -O exit "$TARGET" 2>/dev/null || true; rm -rf "$CTL_DIR"; }
trap cleanup EXIT

run() { ssh "${SSH_OPTS[@]}" "$TARGET" "$@"; }

echo "==> Connecting to $TARGET (enter the password once)"
run 'echo connected: $(uname -sr) / $(. /etc/os-release && echo $PRETTY_NAME)'

if [ "${INSTALL_KEY:-0}" = "1" ]; then
  echo "==> Installing your SSH public key"
  PUB="$(cat "${SSH_PUBKEY:-$HOME/.ssh/id_ed25519.pub}")"
  run "mkdir -p ~/.ssh && chmod 700 ~/.ssh && grep -qxF '$PUB' ~/.ssh/authorized_keys 2>/dev/null || echo '$PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys"
fi

echo "==> Installing nginx and writing the site config"
run "DOMAIN='$DOMAIN' WEBROOT='$WEBROOT' bash -s" <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
command -v nginx >/dev/null || { apt-get update -y && apt-get install -y nginx; }
mkdir -p "$WEBROOT"
cat > /etc/nginx/sites-available/liveyra <<CONF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN www.$DOMAIN;
    root $WEBROOT;
    index index.html;

    gzip on;
    gzip_types text/plain text/css application/javascript application/json image/svg+xml;

    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;

    location / { try_files \$uri \$uri/ =404; }
    location /assets/ { expires 30d; add_header Cache-Control "public, immutable"; }
}
CONF
ln -sf /etc/nginx/sites-available/liveyra /etc/nginx/sites-enabled/liveyra
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable --now nginx
systemctl reload nginx
REMOTE

echo "==> Uploading site files to $WEBROOT"
tar -C "$ROOT_DIR" -czf - index.html assets llms.txt robots.txt sitemap.xml \
  | run "tar -xzf - -C '$WEBROOT' && chown -R www-data:www-data '$WEBROOT' 2>/dev/null || true"

if [ "${SSL:-0}" = "1" ]; then
  echo "==> Requesting a Let's Encrypt certificate"
  run "command -v certbot >/dev/null || apt-get install -y certbot python3-certbot-nginx; certbot --nginx --non-interactive --agree-tos --register-unsafely-without-email --redirect -d '$DOMAIN' -d 'www.$DOMAIN'"
fi

echo "==> Done. Check: curl -I http://$HOST/  (Host: $DOMAIN)"
