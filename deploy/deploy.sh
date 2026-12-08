#!/usr/bin/env bash
# Build and (re)start FieldOps on an instance already prepared by setup-ec2.sh.
# Run as the app user (not root) from anywhere:  bash deploy/deploy.sh
# Set SKIP_PULL=1 to deploy the working tree without git pull.
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$APP_DIR"

if [[ "${SKIP_PULL:-0}" != "1" ]]; then
  echo "==> git pull"
  git pull --ff-only
fi
echo "==> Revision $(git rev-parse --short HEAD)"

echo "==> Backend dependencies and database"
cd "$APP_DIR/backend"
.venv/bin/python -m pip install -q --upgrade pip
.venv/bin/python -m pip install -q -r requirements.txt
( set -a; . ./.env.server; set +a; .venv/bin/python -m app.init_db )

echo "==> Web build"
cd "$APP_DIR/web"
npm ci --no-audit --no-fund
npm run build

echo "==> Restart API"
sudo systemctl restart fieldops-api
for _ in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8000/health/ready >/dev/null 2>&1; then
    curl -fsS http://127.0.0.1:8000/health/ready; echo
    echo "==> Deploy OK"
    exit 0
  fi
  sleep 1
done
echo "API did not become ready; recent logs:"
sudo journalctl -u fieldops-api -n 50 --no-pager
exit 1
