#!/usr/bin/env bash
# One-time setup of a single Ubuntu EC2 instance (arm64 or x86_64) for the FieldOps training lab.
# TRAINING ONLY. Run on the instance from inside the cloned repo:
#   sudo PUBLIC_URL=http://<public-ip> DB_MODE=postgres bash deploy/setup-ec2.sh
#
# PUBLIC_URL  The address browsers use to reach the instance (no trailing slash). Required.
# DB_MODE     postgres (default; APP_ENV=staging) or sqlite (APP_ENV=local).
set -euo pipefail

PUBLIC_URL="${PUBLIC_URL:?Set PUBLIC_URL, e.g. http://1.2.3.4}"
PUBLIC_URL="${PUBLIC_URL%/}"
DB_MODE="${DB_MODE:-postgres}"
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_USER="${SUDO_USER:-ubuntu}"
DB_PASSWORD="fieldops-training-db-password"

[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
echo "==> Setting up FieldOps in $APP_DIR for $PUBLIC_URL (db: $DB_MODE, user: $APP_USER, arch: $(uname -m))"

# Small instances (t4g.nano/micro) need swap for npm/pip builds.
if ! swapon --show | grep -q . ; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y git curl ca-certificates nginx python3 python3-venv python3-pip

# Python 3.11+ is required. Ubuntu 22.04 ships 3.10, so use deadsnakes there.
PY=python3
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
  apt-get install -y software-properties-common
  add-apt-repository -y ppa:deadsnakes/ppa
  apt-get update -y
  apt-get install -y python3.12 python3.12-venv
  PY=python3.12
fi

# Node.js 22 (Vite needs 20.19+; Ubuntu's own nodejs is too old). NodeSource builds for arm64.
if ! command -v node >/dev/null || ! node -e 'process.exit(+process.versions.node.split(".")[0] >= 22 ? 0 : 1)'; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y nodejs
fi

if [[ "$DB_MODE" == "postgres" ]]; then
  apt-get install -y postgresql
  # Low-memory tuning for a small instance; listens on localhost only (Ubuntu default).
  for confd in /etc/postgresql/*/main/conf.d; do
    cat > "$confd/fieldops-lowmem.conf" <<'PGCONF'
max_connections = 40
shared_buffers = 32MB
effective_cache_size = 128MB
work_mem = 2MB
maintenance_work_mem = 16MB
wal_buffers = 1MB
max_worker_processes = 2
max_parallel_workers = 1
max_parallel_workers_per_gather = 0
PGCONF
  done
  systemctl enable postgresql
  systemctl restart postgresql
  sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='fieldops'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE ROLE fieldops LOGIN PASSWORD '$DB_PASSWORD'"
  sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='fieldops'" | grep -q 1 \
    || sudo -u postgres psql -c "CREATE DATABASE fieldops OWNER fieldops"
  APP_ENV=staging
  DATABASE_URL="postgresql+psycopg://fieldops:$DB_PASSWORD@127.0.0.1:5432/fieldops"
else
  APP_ENV=local
  DATABASE_URL="sqlite:///$APP_DIR/backend/fieldops.db"
fi

# Server env files, derived from the committed local ones.
sed -e "s|^APP_ENV=.*|APP_ENV=$APP_ENV|" \
    -e "s|^DATABASE_URL=.*|DATABASE_URL=$DATABASE_URL|" \
    -e "s|^CORS_ORIGINS=.*|CORS_ORIGINS=$PUBLIC_URL|" \
    "$APP_DIR/backend/.env" > "$APP_DIR/backend/.env.server"
echo "VITE_API_BASE_URL=$PUBLIC_URL" > "$APP_DIR/web/.env.production.local"

# Backend virtualenv.
[[ -d "$APP_DIR/backend/.venv" ]] || sudo -u "$APP_USER" "$PY" -m venv "$APP_DIR/backend/.venv"
chown -R "$APP_USER":"$APP_USER" "$APP_DIR"

# systemd unit for the API.
sed -e "s|__APP_DIR__|$APP_DIR|g" -e "s|__APP_USER__|$APP_USER|g" \
    "$APP_DIR/deploy/fieldops-api.service" > /etc/systemd/system/fieldops-api.service
systemctl daemon-reload
systemctl enable fieldops-api

# nginx: static web + reverse proxy to the API.
sed -e "s|__APP_DIR__|$APP_DIR|g" "$APP_DIR/deploy/nginx-fieldops.conf" > /etc/nginx/sites-available/fieldops
ln -sf /etc/nginx/sites-available/fieldops /etc/nginx/sites-enabled/fieldops
rm -f /etc/nginx/sites-enabled/default
# nginx (www-data) must be able to traverse into the app directory.
d="$APP_DIR"; while [[ "$d" != "/" ]]; do chmod o+x "$d"; d="$(dirname "$d")"; done
nginx -t
systemctl enable nginx

sudo -u "$APP_USER" -H SKIP_PULL=1 bash "$APP_DIR/deploy/deploy.sh"
systemctl reload nginx
echo "==> Done: open $PUBLIC_URL"
