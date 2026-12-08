#!/usr/bin/env bash
# Build and (re)start FieldOps on an instance already prepared by setup-ec2.sh.
# Run as the app user (not root) from anywhere:  bash deploy/deploy.sh
# Set DEPLOY_SHA=<commit> to deploy an exact commit (used by CI),
# or SKIP_PULL=1 to deploy the working tree without git pull.
#
# Everything lives in main() so bash parses the whole file before git
# updates it on disk.
set -euo pipefail

main() {
  local app_dir
  app_dir="$(cd "$(dirname "$0")/.." && pwd)"
  cd "$app_dir"

  if [[ -n "${DEPLOY_SHA:-}" ]]; then
    echo "==> Checking out $DEPLOY_SHA"
    git fetch -q origin
    git reset -q --hard "$DEPLOY_SHA"
  elif [[ "${SKIP_PULL:-0}" != "1" ]]; then
    echo "==> git pull"
    git pull --ff-only
  fi
  echo "==> Revision $(git rev-parse --short HEAD)"

  echo "==> Backend dependencies and database"
  cd "$app_dir/backend"
  .venv/bin/python -m pip install -q --upgrade pip
  .venv/bin/python -m pip install -q -r requirements.txt
  ( set -a; . ./.env.server; set +a; .venv/bin/python -m app.init_db )

  echo "==> Web build"
  cd "$app_dir/web"
  npm ci --no-audit --no-fund
  npm run build

  echo "==> Restart API"
  sudo systemctl restart fieldops-api
  for _ in $(seq 1 30); do
    if curl -fsS http://127.0.0.1:8000/health/ready >/dev/null 2>&1; then
      curl -fsS http://127.0.0.1:8000/health/ready; echo
      echo "==> Deploy OK"
      return 0
    fi
    sleep 1
  done
  echo "API did not become ready; recent logs:"
  sudo journalctl -u fieldops-api -n 50 --no-pager
  return 1
}

main "$@"
exit $?
