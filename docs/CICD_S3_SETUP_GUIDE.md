# CI/CD and S3 setup guide

This guide sets up two things for FieldOps, starting from nothing:

- **Part 1: CI/CD.** Every change to `main` is tested, built and deployed to EC2 by GitHub Actions.
- **Part 2: S3.** Evidence files uploaded through the FieldOps API are stored in a private S3 bucket.

Finish Part 1 before starting Part 2. Each step says where to run its commands:

- **On your computer:** use Terminal on macOS or Linux, or **PowerShell** on Windows. Where Windows needs a different command, both versions are shown. Otherwise, the same command works everywhere.
- **On the server:** these are always the same, because the server runs Ubuntu.

## Before you start

You need:

- **The app running on EC2:** Ubuntu, with the repository cloned to `~/fieldops`. If it isn't there yet, see [Appendix A](#appendix-a-install-the-app-on-ec2).
- **SSH access:** the `.pem` key for the `ubuntu` user.
- **Network access:** a security group that allows inbound port 80 for the website and port 22 for SSH. GitHub's servers don't have fixed addresses, so port 22 must accept connections from anywhere (`0.0.0.0/0`). Keep SSH key-only, which is the Ubuntu default on EC2.
- **GitHub:** admin access to the repository.
- **Tools:** Git, SSH and the [GitHub CLI](https://cli.github.com), plus a copy of the repository on your computer.
- **AWS:** console access to the account that owns the EC2 instance, with permission to manage S3, IAM and EC2.

**On Windows,** install Git and the GitHub CLI from PowerShell:

```powershell
winget install --id Git.Git -e
winget install --id GitHub.cli -e
```

Close and reopen PowerShell, then run `ssh -V`. If it isn't found, search Windows Settings for **Optional features** and add **OpenSSH Client**.

**On any system,** sign in to GitHub:

```bash
gh auth login
```

Fill in these values:

| Value | Example | Yours |
|---|---|---|
| EC2 public IP | `203.0.113.10` | |
| Path to the `.pem` key | `~/Downloads/my-key.pem` | |
| GitHub repository | `my-name/my-repo` | |
| AWS region of the instance | `ap-southeast-5` | |
| Bucket name | `fieldops-evidence-<AWS account ID>` | |

**On your computer,** open Terminal or PowerShell in the repository folder. Set these with your own values.

**macOS or Linux:**

```bash
EC2_HOST="203.0.113.10"
EC2_KEY="$HOME/Downloads/my-key.pem"
REPO="my-name/my-repo"
```

**Windows (PowerShell):**

```powershell
$EC2_HOST = "203.0.113.10"
$EC2_KEY = "$HOME\Downloads\my-key.pem"
$REPO = "my-name/my-repo"
```

Keep this window open. If you close it, set the values again.

SSH refuses a key file that other users can read, so make it private to you.

**macOS or Linux:**

```bash
chmod 400 "$EC2_KEY"
```

**Windows (PowerShell):**

```powershell
icacls "$EC2_KEY" /inheritance:r /grant:r "$(whoami):R"
```

Check that the server is ready. If SSH asks whether to continue connecting, type `yes`.

```bash
ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST" 'cd ~/fieldops && git remote -v && curl -s http://127.0.0.1:8000/health/ready'
```

You should see your repository address and `"status":"ready"`.

---

## Part 1: CI/CD

| Event | Tests and web build | Deploy to EC2 |
|---|---|---|
| Pull request opened or updated | Yes | No |
| Change merged or pushed to `main` | Yes | Yes, if they pass |

### Step 1: Create a deploy key

GitHub needs its own SSH key to reach the server. Don't reuse your `.pem` key: a separate one can be removed without locking you out.

**On your computer,** create the key. When asked for a passphrase, **press Enter twice** to leave it empty, because GitHub can't type one in.

```bash
ssh-keygen -t ed25519 -f "$HOME/.ssh/fieldops_deploy" -C "github-actions-deploy@fieldops"
```

Add the public half of the key to the server.

**macOS or Linux:**

```bash
ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST" 'cat >> ~/.ssh/authorized_keys' < "$HOME/.ssh/fieldops_deploy.pub"
```

**Windows (PowerShell):**

```powershell
Get-Content "$HOME/.ssh/fieldops_deploy.pub" | ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST" 'tr -d ''\r'' >> ~/.ssh/authorized_keys'
```

Check that the new key works:

```bash
ssh -i "$HOME/.ssh/fieldops_deploy" -o IdentitiesOnly=yes "ubuntu@$EC2_HOST" 'sudo -n true && echo Deploy key OK'
```

You should see `Deploy key OK`.

### Step 2: Record the server's identity

This lets GitHub confirm that it's connecting to your server and not an impostor.

**On your computer,** read the server's public host key.

**macOS or Linux:**

```bash
KNOWN_HOSTS="$EC2_HOST $(ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST" 'cat /etc/ssh/ssh_host_ed25519_key.pub')"
```

**Windows (PowerShell):**

```powershell
$KNOWN_HOSTS = "$EC2_HOST " + (ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST" 'cat /etc/ssh/ssh_host_ed25519_key.pub')
```

Check it:

```bash
echo "$KNOWN_HOSTS"
```

You should see one line that starts with your EC2 IP, followed by `ssh-ed25519` and a long code.

### Step 3: Add the settings to GitHub

**On your computer,** save the private half of the key as a secret.

**macOS or Linux:**

```bash
gh secret set EC2_SSH_KEY -R "$REPO" < "$HOME/.ssh/fieldops_deploy"
```

**Windows (PowerShell):**

```powershell
Get-Content -Raw "$HOME/.ssh/fieldops_deploy" | gh secret set EC2_SSH_KEY -R "$REPO"
```

Then add the variables:

```bash
gh variable set EC2_HOST -R "$REPO" --body "$EC2_HOST"
gh variable set EC2_USER -R "$REPO" --body "ubuntu"
gh variable set EC2_KNOWN_HOSTS -R "$REPO" --body "$KNOWN_HOSTS"
```

Check them:

```bash
gh secret list -R "$REPO"
gh variable list -R "$REPO"
```

You should see one secret (`EC2_SSH_KEY`) and three variables (`EC2_HOST`, `EC2_USER` and `EC2_KNOWN_HOSTS`). On the website, they're under **Settings → Secrets and variables → Actions**.

### Step 4: Add the workflow file

**On your computer,** create a branch:

```bash
git checkout main
git pull
git checkout -b add-ci-cd
```

In your code editor, create the file `.github/workflows/ci-cd.yml`. Create the folders too if they don't exist. Paste in this content:

```yaml
name: CI/CD

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  backend:
    name: Backend tests
    runs-on: ubuntu-latest
    defaults:
      run:
        working-directory: backend
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with:
          python-version: "3.14"  # matches the EC2 instance (Ubuntu 26.04)
          cache: pip
          cache-dependency-path: backend/requirements*.txt
      - run: python -m pip install -r requirements-dev.txt
      - name: Lint
        run: ruff check app tests
      - name: Test
        run: pytest -q

  web:
    name: Web build
    runs-on: ubuntu-latest
    defaults:
      run:
        working-directory: web
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: "22"
          cache: npm
          cache-dependency-path: web/package-lock.json
      - run: npm ci
      - run: npm run build
        env:
          VITE_API_BASE_URL: http://${{ vars.EC2_HOST }}
      - uses: actions/upload-artifact@v4
        with:
          name: web-dist-${{ github.sha }}
          path: web/dist
          retention-days: 14

  deploy:
    name: Deploy to EC2
    needs: [backend, web]
    if: github.event_name != 'pull_request' && github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    concurrency:
      group: deploy-ec2
      cancel-in-progress: false
    environment:
      name: ec2
      url: http://${{ vars.EC2_HOST }}
    steps:
      - name: Configure SSH
        env:
          SSH_KEY: ${{ secrets.EC2_SSH_KEY }}
          KNOWN_HOSTS: ${{ vars.EC2_KNOWN_HOSTS }}
        run: |
          install -m 700 -d ~/.ssh
          printf '%s\n' "$SSH_KEY" > ~/.ssh/deploy_key
          chmod 600 ~/.ssh/deploy_key
          printf '%s\n' "$KNOWN_HOSTS" > ~/.ssh/known_hosts
      - name: Deploy ${{ github.sha }}
        run: |
          ssh -i ~/.ssh/deploy_key -o StrictHostKeyChecking=yes -o ConnectTimeout=20 \
            "${{ vars.EC2_USER }}@${{ vars.EC2_HOST }}" \
            "cd ~/fieldops && git fetch -q origin && git reset -q --hard ${{ github.sha }} && SKIP_PULL=1 bash deploy/deploy.sh"
      - name: Smoke test public URL
        run: |
          base="http://${{ vars.EC2_HOST }}"
          curl -fsS --retry 5 --retry-delay 3 --retry-all-errors "$base/health/ready"; echo
          curl -fsS -o /dev/null "$base/"
          echo "Deployed $GITHUB_SHA to $base"
```

It has three jobs:

- **`backend`** checks code style and runs the Python tests.
- **`web`** builds the React site.
- **`deploy`** runs only on `main`, after the other two pass. It connects to EC2, runs `deploy/deploy.sh` and checks that the site responds.

### Step 5: Test it with a pull request

**On your computer:**

```bash
git add .github/workflows/ci-cd.yml
git commit -m "Add CI/CD workflow"
git push -u origin add-ci-cd
gh pr create --fill
```

Open the pull request on GitHub. **Backend tests** and **Web build** should turn green, and **Deploy to EC2** should be skipped.

### Step 6: Deploy

Merge the pull request, then open **Actions → CI/CD** on GitHub. All three jobs should turn green.

To check the site, open `http://YOUR_EC2_IP/health/ready` in a browser. You should see `"status":"ready"`.

> **Important:** each deployment resets `~/fieldops` on the server to match GitHub. Don't edit the app's code on the server, because those edits will be lost.

### Step 7: Protect `main` (recommended)

Failing tests already stop a deployment. This also stops broken code from being merged.

1. On GitHub, go to **Settings → Branches** and add a branch protection rule for `main`.
2. Turn on **Require a pull request before merging**.
3. Turn on **Require status checks to pass before merging**, then select **Backend tests** and **Web build**.

If you work alone, leave required approvals off, because you can't approve your own pull request.

---

## Part 2: S3

The app already contains the upload code, so this part is only configuration. The server gets permission through an IAM role, so **never put AWS access keys in the app or in GitHub**.

### Step 1: Replace the default passwords

The repository contains default passwords and an app secret. Anyone who can read it could sign in and upload files to your bucket, so replace them first.

**On your computer,** connect to the server:

```bash
ssh -i "$EC2_KEY" "ubuntu@$EC2_HOST"
```

**On the server:**

```bash
cd ~/fieldops/backend
sed -i "s|^APP_SECRET=.*|APP_SECRET=$(openssl rand -hex 32)|" .env.server
chmod 600 .env.server
( set -a; . ./.env.server; set +a; .venv/bin/python - <<'PY'
import os, secrets
from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session
from app.models import User
from app.security import hash_password
with Session(create_engine(os.environ["DATABASE_URL"])) as db:
    for name in ("dispatcher", "tech.amin"):
        pw = secrets.token_urlsafe(12)
        db.scalar(select(User).where(User.username == name)).password_hash = hash_password(pw)
        print(name, pw)
    db.commit()
PY
)
sudo systemctl restart fieldops-api
```

It prints a new password for `dispatcher` and `tech.amin`. **Save both in a password manager.** Anyone signed in will need to sign in again.

### Step 2: Create the bucket

**In the AWS console:**

1. Select the same region as your EC2 instance.
2. Go to **S3 → Create bucket**.
3. Enter your bucket name. It must be unique across all of AWS, so adding your account ID helps.
4. Keep **ACLs disabled** and **Block all public access** turned on.
5. Leave the other settings as they are and choose **Create bucket**.

### Step 3: Create a role for the server

1. Go to **IAM → Roles → Create role**.
2. Choose **AWS service**, then **EC2**, then **Next**.
3. Skip the permissions page.
4. Name the role `fieldops-ec2-role` and create it.
5. Open the role and choose **Add permissions → Create inline policy → JSON**.
6. Paste this, replacing `YOUR_BUCKET_NAME`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::YOUR_BUCKET_NAME/training/*"
    }
  ]
}
```

7. Name the policy `fieldops-s3-upload` and create it.

The server can now upload files under `training/` in this bucket. It can't read, list or delete anything.

### Step 4: Attach the role to the server

1. Go to **EC2 → Instances** and select your instance.
2. Choose **Actions → Security → Modify IAM role**.
3. Select `fieldops-ec2-role` and save.

If the instance already has a role, don't replace it. Add the policy from Step 3 to that role instead.

### Step 5: Connect the app to the bucket

**On the server,** set these with your own values:

```bash
MY_REGION="ap-southeast-5"
MY_BUCKET="YOUR_BUCKET_NAME"
```

Then update the app's settings and restart it:

```bash
cd ~/fieldops/backend
sed -i -e "s|^AWS_REGION=.*|AWS_REGION=$MY_REGION|" \
  -e "s|^S3_EVIDENCE_BUCKET=.*|S3_EVIDENCE_BUCKET=$MY_BUCKET|" .env.server
sudo systemctl restart fieldops-api
sleep 10
curl -s http://127.0.0.1:8000/api/config; echo
```

You should see `"s3_evidence_enabled":true`. This means the bucket name is set. Step 6 tests whether uploads work.

### Step 6: Test an upload

**On the server,** run this line by itself, then enter the `dispatcher` password from Step 1:

```bash
read -rsp "Dispatcher password: " PW; echo
```

Then run:

```bash
API=http://127.0.0.1:8000
TOKEN=$(curl -s "$API/api/login" -H 'Content-Type: application/json' \
  -d "{\"username\":\"dispatcher\",\"password\":\"$PW\"}" \
  | python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"])')
printf '%%PDF-1.4 test' > /tmp/test.pdf
curl -s "$API/api/work-orders/1/evidence" -H "Authorization: Bearer $TOKEN" \
  -F 'file=@/tmp/test.pdf;type=application/pdf'; echo
rm /tmp/test.pdf; unset PW TOKEN
```

You should see something like this:

```text
{"status":"stored","object_key":"training/safwa/orders/1/4f1c..."}
```

In the AWS console, open the bucket and look in the `training/` folder for the file.

Uploads must be JPEG, PNG or PDF, and no larger than 2 MB. The web and mobile apps don't have an upload button yet, so uploads only work through the API.

### Step 7: Check that S3 survives a deployment

**On your computer,** start a deployment. If you're still connected to the server, type `exit` first.

```bash
gh workflow run ci-cd.yml -R "$REPO" --ref main
```

When it finishes in **Actions → CI/CD**, open `http://YOUR_EC2_IP/api/config` in a browser. It should still show `"s3_evidence_enabled":true`. Git ignores `.env.server`, so deployments leave it alone.

> **Important:** running `deploy/setup-ec2.sh` again recreates `.env.server`. If you do, replace `APP_SECRET` again as in Step 1, then repeat Step 5.

---

## Final checklist

- [ ] A pull request runs the tests and web build without deploying.
- [ ] Merging to `main` deploys to EC2.
- [ ] The default passwords and app secret have been replaced.
- [ ] The bucket blocks all public access.
- [ ] The EC2 instance has the IAM role, and no AWS keys are stored anywhere.
- [ ] A test file appears in the bucket.
- [ ] Uploads are still enabled after a new deployment.

## Troubleshooting

### Your computer

| Problem | Likely cause and fix |
|---|---|
| `UNPROTECTED PRIVATE KEY FILE` or `bad permissions` | Other users can read the `.pem` file. Run the `chmod` or `icacls` command in [Before you start](#before-you-start). |
| `ssh`, `git` or `gh` isn't recognized | The tool isn't installed, or the window was open when you installed it. Install it, then open a new window and set your values again. |
| SSH can't find the host or key file | The values aren't set in this window. Set `EC2_HOST`, `EC2_KEY` and `REPO` again. |

### CI/CD

| Problem | Likely cause and fix |
|---|---|
| `Permission denied (publickey)` | The deploy key is missing from the server, or `EC2_SSH_KEY` is wrong. Repeat Part 1, Steps 1 and 3. |
| `Host key verification failed` | `EC2_KNOWN_HOSTS` doesn't match the server. Repeat Part 1, Steps 2 and 3. |
| `Connection timed out` | The instance is stopped, its IP changed, or port 22 is blocked. |
| `API did not become ready` | The app didn't start. Read the logs printed in the deploy job. |
| The site stopped working after an EC2 restart | The public IP probably changed. Update `EC2_HOST` and `EC2_KNOWN_HOSTS` in GitHub. On the server, update `CORS_ORIGINS` in `backend/.env.server` and the address in `web/.env.production.local`, then deploy again. An Elastic IP prevents this. |

### S3

| Problem | Likely cause and fix |
|---|---|
| `S3 training bucket not configured` | The bucket name isn't set. Repeat Part 2, Step 5. |
| `Evidence storage unavailable` | The server couldn't write to S3. Check the logs as shown below. |
| `Only JPEG, PNG or PDF evidence is accepted` | The file type isn't allowed. |
| `KeyError: 'access_token'` | The password is wrong. Enter it again. |

To see why a write to S3 failed, run this **on the server:**

```bash
sudo journalctl -u fieldops-api -n 20 --no-pager | grep evidence_upload_failed
```

- **`NoCredentialsError`:** the role isn't attached. Repeat Part 2, Step 4, wait a minute and try again.
- **`ClientError`:** the bucket name, region or policy is wrong. Check Part 2, Steps 2, 3 and 5.

## Appendix A: Install the app on EC2

Skip this if FieldOps is already running. These commands are for a **public** GitHub repository.

Connect to a new Ubuntu instance and run this with your own values:

```bash
EC2_HOST="203.0.113.10"
REPO="my-name/my-repo"
sudo apt-get update && sudo apt-get install -y git
git clone "https://github.com/$REPO.git" ~/fieldops
cd ~/fieldops
sudo PUBLIC_URL="http://$EC2_HOST" DB_MODE=postgres bash deploy/setup-ec2.sh
```

When it prints `Done`, open `http://` followed by your EC2 public IP in a browser.
