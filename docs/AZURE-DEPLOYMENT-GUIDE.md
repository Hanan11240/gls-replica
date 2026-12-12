# Azure Deployment Guide — GLS Replica

A complete, step-by-step guide to deploying a production-grade Next.js application on Azure. This guide assumes you are starting from scratch on Windows 11 with a pay-as-you-go Azure subscription and a personal GitHub account (Free plan).

**What you will build:**

```
Internet
  ↓
Azure Front Door (TLS 1.2+, managed certificate, custom domain)
  ↓ (X-Azure-FDID header validated)
Azure App Service (Linux, Node 22, VNet-integrated, accepts only Front Door traffic)
  ↓
├── PostgreSQL Flexible Server (private subnet, no public access, SSL verify-full)
├── Azure Blob Storage (private endpoint, no public access)
├── Azure Key Vault (RBAC, purge-protected, private endpoint)
├── Application Insights + Log Analytics (monitoring)
└── Logic Apps (scheduled cron jobs)
```

**Estimated time:** 3-5 hours for first deployment, 1-2 hours for each additional tenant.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Azure Resource Group & Subscription Setup](#2-azure-resource-group--subscription-setup)
3. [Infrastructure Provisioning (Standalone)](#3-infrastructure-provisioning-standalone)
4. [Infrastructure Provisioning (Multi-Tenant)](#4-infrastructure-provisioning-multi-tenant)
5. [GitHub Repository Setup](#5-github-repository-setup)
6. [First Deployment](#6-first-deployment)
7. [Database Bootstrap](#7-database-bootstrap)
8. [First Admin Creation](#8-first-admin-creation)
9. [Custom Domain Setup](#9-custom-domain-setup)
10. [Key Vault & Secrets Management](#10-key-vault--secrets-management)
11. [Security Verification](#11-security-verification)
12. [Monitoring & Alerting](#12-monitoring--alerting)
13. [Multi-Tenant Isolation](#13-multi-tenant-isolation)
14. [CI/CD Pipeline Deep Dive](#14-cicd-pipeline-deep-dive)
15. [Scheduled Jobs (Cron)](#15-scheduled-jobs-cron)
16. [Backup & Recovery](#16-backup--recovery)
17. [Operational Runbook](#17-operational-runbook)
18. [Cost Estimation](#18-cost-estimation)
19. [Troubleshooting](#19-troubleshooting)
20. [Security Checklist](#20-security-checklist)

---

## 1. Prerequisites

### 1.1 Azure Account

If you don't have an Azure account yet:

1. Go to https://azure.microsoft.com and click "Start free" or "Pay as you go".
2. Sign in with a Microsoft account (or create one).
3. Add a credit card for pay-as-you-go billing. You will only be charged for what you use.
4. Confirm your subscription is active in the Azure Portal at https://portal.azure.com → Subscriptions.

**Note your Subscription ID** — you will need it. Find it at: Azure Portal → Subscriptions → click your subscription → copy the Subscription ID (a UUID like `12345678-abcd-1234-abcd-123456789abc`).

### 1.2 Required CLI Tools

Install all of these on your Windows 11 machine:

#### Azure CLI (az)

```powershell
# Option 1: MSI installer (recommended)
# Download from: https://aka.ms/installazurecliwindowsx64

# Option 2: winget
winget install -e --id Microsoft.AzureCLI

# Verify installation (must be ≥2.90.0):
az --version
```

#### GitHub CLI (gh)

```powershell
# Option 1: winget
winget install -e --id GitHub.cli

# Option 2: Scoop
scoop install gh

# Verify:
gh --version
```

#### Node.js 22.x

```powershell
# Option 1: winget
winget install -e --id OpenJS.NodeJS.LTS

# Option 2: Download from https://nodejs.org (LTS version)

# Verify:
node --version   # Should be v22.x.x
npm --version    # Should be 10.x.x
```

#### PowerShell 7+ (optional but recommended)

Windows 11 ships with PowerShell 5.1 (`powershell.exe`). The operator scripts work with 5.1, but PowerShell 7+ (`pwsh.exe`) gives better error messages:

```powershell
winget install -e --id Microsoft.PowerShell
```

#### Git

```powershell
winget install -e --id Git.Git
```

### 1.3 Azure CLI Login

```powershell
# Log in to Azure (opens a browser):
az login

# If you have multiple subscriptions, set the one you want:
az account list --output table
az account set --subscription "YOUR-SUBSCRIPTION-ID"

# Verify:
az account show --query "{Name:name, SubscriptionId:id, State:state}" --output table
```

### 1.4 GitHub CLI Login

```powershell
# Log in to GitHub (opens a browser):
gh auth login

# Choose: GitHub.com → HTTPS → Yes (authenticate with browser)

# Verify:
gh auth status
```

### 1.5 Bicep CLI

Bicep is Azure's infrastructure-as-code language (like Terraform, but native to Azure). It is included with the Azure CLI:

```powershell
# Verify Bicep is available:
az bicep version

# If missing, install it:
az bicep install
```

---

## 2. Azure Resource Group & Subscription Setup

### 2.1 Choose a Region

Pick the region closest to your users. Common choices:

| Region | Code | Good for |
|--------|------|----------|
| Australia East | `australiaeast` | Australian users |
| East US | `eastus` | US East Coast |
| West Europe | `westeurope` | European users |
| Southeast Asia | `southeastasia` | Asian users |
| UK South | `uksouth` | UK users |

**Important:** All resources in this guide will be in the same region. Cross-region networking is more complex and expensive.

### 2.2 Register Resource Providers

Azure requires resource providers to be registered before you can create resources of that type. Most are registered by default, but some may not be:

```powershell
# Register all required providers (idempotent — safe to run if already registered):
$providers = @(
    "Microsoft.Web",
    "Microsoft.DBforPostgreSQL",
    "Microsoft.Storage",
    "Microsoft.KeyVault",
    "Microsoft.Cdn",
    "Microsoft.Network",
    "Microsoft.OperationalInsights",
    "Microsoft.Insights",
    "Microsoft.Logic",
    "Microsoft.ManagedIdentity",
    "Microsoft.AlertsManagement"
)

foreach ($p in $providers) {
    Write-Host "Registering $p..."
    az provider register --namespace $p --wait
}

# Verify all are registered:
foreach ($p in $providers) {
    $state = az provider show --namespace $p --query "registrationState" -o tsv
    Write-Host "$p : $state"
}
```

All providers should show `Registered`. Some take a few minutes to transition from `Registering` to `Registered`.

### 2.3 Create a Resource Group

A resource group is a logical container for related Azure resources. Everything for one deployment goes in one resource group:

```powershell
$RESOURCE_GROUP = "rg-glsreplica-staging"
$LOCATION = "australiaeast"  # Change to your preferred region

az group create --name $RESOURCE_GROUP --location $LOCATION

# Verify:
az group show --name $RESOURCE_GROUP --query "{Name:name, Location:location, State:properties.provisioningState}" --output table
```

---

## 3. Infrastructure Provisioning (Standalone)

The standalone model creates a complete, isolated environment for a single tenant. This is the right starting point. You will run `provision-staging.ps1`, which deploys the `staging-core.bicep` template.

### 3.1 What Gets Created

The provisioning script creates these Azure resources:

| # | Resource | Type | Purpose |
|---|----------|------|---------|
| 1 | **Virtual Network** | 10.40.0.0/16 | Private network for all resources |
|   | └ Subnet: app | 10.40.0.0/24 | App Service VNet integration |
|   | └ Subnet: postgres | 10.40.1.0/24 | PostgreSQL private subnet |
|   | └ Subnet: private-endpoints | 10.40.2.0/24 | Blob + Key Vault private endpoints |
| 2 | **PostgreSQL Flexible Server** | v16, Burstable B1ms | Database server (private, no public access) |
|   | └ Database | `gls_replica_staging` | Your app's database |
|   | └ Runtime Login | `app_staging` | Restricted SQL role for the app |
| 3 | **App Service Plan** | Linux, B1 | Hosting plan |
|   | └ App Service | Node 22 | Your web app |
| 4 | **Storage Account** | Standard_LRS | File storage |
|   | └ Blob Container | `files` | Your app's file container |
|   | └ Private Endpoint | In VNet | No public access to storage |
| 5 | **Key Vault** | Standard, RBAC | Secrets storage |
|   | └ Private Endpoint | In VNet | No public access to Key Vault |
| 6 | **Front Door** | Standard | CDN/WAF/TLS termination |
|   | └ Endpoint | Public URL | Your app's public address |
| 7 | **Log Analytics** | 30-day retention | Centralized logging |
|   | └ Application Insights | Web type | App telemetry |
| 8 | **Logic Apps** | Consumption tier | Scheduled cron jobs (disabled by default) |
| 9 | **Metric Alerts** | 5 alerts | Health, errors, DB failures |
| 10 | **Managed Identity** | System-assigned | App Service's Azure identity |
| 11 | **Private DNS Zones** | 3 zones | postgres, blob, keyvault DNS resolution |

### 3.2 Run the Provisioning Script

```powershell
cd D:\Practice\gls-replica

# Run provisioning (interactive — will ask for confirmation):
.\infra\azure\provision-staging.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -Location "australiaeast" `
    -ProjectPrefix "glsrep" `
    -DeploymentName "glsrep-staging"
```

**What the script does step by step:**

1. **Pre-flight checks**: Verifies Azure CLI ≥2.90.0, correct subscription, resource group exists.
2. **What-if preview**: Runs `az deployment group what-if` to show what will be created. Review this carefully.
3. **Confirmation prompt**: You must type `CREATE STAGING` exactly to proceed.
4. **Secret generation**: Generates all secrets locally using `crypto.randomBytes`:
   - `AUTH_SECRET`: 48 random bytes, base64-encoded
   - `GLS_MFA_ENCRYPTION_KEY`: 32 random bytes, base64-encoded
   - `CRON_SECRET`: 32 random bytes, base64-encoded
   - PostgreSQL admin password: 32 random bytes, base64-encoded
   - PostgreSQL app password: 32 random bytes, base64-encoded
5. **Bicep deployment**: Creates all resources.
6. **Post-deployment**: Stores secrets in Key Vault, configures App Service settings, sets up managed identity RBAC.

**Expected duration:** 10-20 minutes (PostgreSQL and VNet are the slowest).

### 3.3 Verify the Provisioned Resources

After provisioning, verify everything was created:

```powershell
# List all resources in the resource group:
az resource list --resource-group "rg-glsreplica-staging" --output table

# Check the VNet:
az network vnet show -g "rg-glsreplica-staging" -n "vnet-glsrep-staging" --query "{Name:name, AddressSpace:addressSpace.addressPrefixes}" -o table

# Check PostgreSQL:
az postgres flexible-server show -g "rg-glsreplica-staging" -n "psql-glsrep-staging" --query "{Name:name, State:state, PublicAccess:network.publicNetworkAccess}" -o table

# Check App Service:
az webapp show -g "rg-glsreplica-staging" -n "app-glsrep-staging" --query "{Name:name, State:state, DefaultHostName:defaultHostName}" -o table

# Check Key Vault:
az keyvault show -g "rg-glsreplica-staging" -n "kv-glsrep-staging" --query "{Name:name, PublicAccess:properties.publicNetworkAccess, PurgeProtection:properties.enablePurgeProtection}" -o table

# Check Front Door:
az afd profile show -g "rg-glsreplica-staging" --profile-name "fd-glsrep-staging" --query "{Name:name, State:provisioningState}" -o table
```

### 3.4 Troubleshooting Common Provisioning Errors

| Error | Cause | Fix |
|-------|-------|-----|
| `The subscription is not registered to use namespace 'Microsoft.Cdn'` | Resource provider not registered | Run the provider registration commands from Section 2.2 |
| `Conflict: Server name already exists` | PostgreSQL server name is globally unique | Change `ProjectPrefix` to something unique |
| `Quota exceeded` | Your subscription has hit a resource limit | Go to Azure Portal → Subscriptions → Usage + quotas and request an increase, or use a different region |
| `The resource group could not be found` | Resource group doesn't exist or is in a different subscription | Verify with `az group show -n <name>` and check your subscription with `az account show` |
| `InternalServerError during PostgreSQL creation` | Transient Azure failure | Wait 5 minutes and re-run the script (Bicep is idempotent — it won't duplicate resources) |
| `Key Vault name already exists` | Key Vault names are globally unique, and soft-deleted vaults reserve the name for 90 days | Change `ProjectPrefix` or purge the old vault: `az keyvault purge --name <name>` |

---

## 4. Infrastructure Provisioning (Multi-Tenant)

### 4.1 When to Use Shared Foundation

Use the shared foundation when you want to run **multiple isolated tenants** (businesses) on shared infrastructure. This saves money because expensive resources (VNet, PostgreSQL server, App Service Plan, Front Door profile) are shared, while each tenant gets its own database, storage, secrets, and web app.

**Cost comparison:**
- Standalone: ~$65/month per tenant (each gets its own PostgreSQL server, App Service Plan, etc.)
- Shared foundation: ~$65/month base + ~$18/month per additional tenant

### 4.2 Provision the Foundation

```powershell
.\infra\azure\provision-foundation.ps1 `
    -ResourceGroup "rg-glsrep-shared" `
    -Location "australiaeast" `
    -ProjectPrefix "glsrep"
```

This creates:
- VNet with 3 subnets
- PostgreSQL Flexible Server (shared, with admin credentials in an operator Key Vault)
- App Service Plan (shared)
- Front Door Profile (shared)
- Log Analytics Workspace (shared)
- Operator Key Vault (`kv-glsrep-ops`) — holds the shared PostgreSQL admin password

**Confirmation prompt:** Type `CREATE SHARED FOUNDATION` to proceed.

### 4.3 Add the First Business

```powershell
.\infra\azure\provision-business.ps1 `
    -ResourceGroup "rg-glsrep-shared" `
    -FoundationDeployment "glsrep-foundation" `
    -BusinessPrefix "acme" `
    -DeploymentName "glsrep-business-acme"
```

This creates for the "acme" business:
- PostgreSQL database `gls_client_acme_staging` on the shared server
- Restricted runtime login `gls_app_acme_staging`
- App Service `app-glsrep-acme`
- Storage account + blob container
- Key Vault `kv-glsrep-acme` with all secrets
- Front Door endpoint
- Application Insights
- Logic Apps (disabled)
- Metric alerts

### 4.4 Add a Second Business

```powershell
.\infra\azure\provision-business.ps1 `
    -ResourceGroup "rg-glsrep-shared" `
    -FoundationDeployment "glsrep-foundation" `
    -BusinessPrefix "beta" `
    -DeploymentName "glsrep-business-beta"
```

The second business gets completely isolated resources while sharing the underlying infrastructure. The runtime login for "beta" cannot access the "acme" database, and vice versa.

### 4.5 Verify Isolation Between Businesses

```powershell
.\infra\azure\verify-isolation.ps1 `
    -ResourceGroup "rg-glsrep-shared" `
    -DeploymentA "glsrep-business-acme" `
    -DeploymentB "glsrep-business-beta"
```

This checks that for every resource type (database, storage, Key Vault, Front Door endpoint, App Service), the two businesses have different resources. It also verifies that each business's app settings point to its own database, its own storage, and its own Key Vault.

---

## 5. GitHub Repository Setup

### 5.1 Create the Repository

```powershell
cd D:\Practice\gls-replica

# Initialize git:
git init
git add .
git commit -m "Initial project setup"

# Create the GitHub repo (private):
gh repo create gls-replica --private --source . --push
```

### 5.2 Understanding the CI Pipeline

The project uses a **single GitHub Actions workflow** (`.github/workflows/source-checks.yml`) that:
- Tests, builds, and packages your code
- **Never deploys** — deployment is a separate, manual process
- Has **read-only permissions** — it cannot modify your repo
- Uses **no cloud credentials** — it cannot reach Azure

This separation is intentional: even if someone compromises your GitHub Actions, they cannot deploy to your Azure environment.

#### CI Jobs

The workflow runs 3 jobs:

1. **Source checks** (`verify` job, 20-minute timeout):
   - Dependency-free setup tests (run before `npm ci`)
   - Security audit scripts (API route guards, SQL injection checks, sensitive logging, etc.)
   - Full unit test suite (vitest)
   - TypeScript type checking
   - Production build (without live credentials)
   - Azure Bicep template compilation
   - PowerShell script syntax check
   - `npm audit --audit-level=high` (dependency vulnerability scan)
   - Standalone packaging with SHA256 hash

2. **Database checks** (`database` job, 15-minute timeout):
   - Uses a real PostgreSQL 17 service container + Azurite (Azure Storage emulator)
   - Real database migration tests
   - Multi-tenant isolation tests
   - MFA tests with real JWT + bcrypt
   - Package smoke tests (starts the actual server and probes it)

3. **Required checks** (`required` job):
   - Gate job — passes only if both jobs above succeed
   - This is the status check for branch protection

### 5.3 Verify CI Passes

After pushing your code, CI runs automatically:

```powershell
# Check the latest CI run status:
gh run list --limit 5

# Watch a run in progress:
gh run watch

# View a specific run:
gh run view <run-id>
```

Go to https://github.com/YOUR-USERNAME/gls-replica/actions to see the workflow runs in the browser.

### 5.4 Branch Protection (GitHub Free Plan)

GitHub Free does **not** enforce branch protection on private repos. Here's what you CAN do:

**On a public repo (Free plan):**
- Require pull requests before merging
- Require status checks to pass
- Require conversation resolution
- Block force pushes

**On a private repo (Free plan):**
- Branch protection rules can be **set** but are advisory only — admins can bypass them
- To enforce them, you need GitHub Team ($4/user/month) or Enterprise

**What to set up regardless (they serve as documentation of intent):**

```powershell
# Set branch protection on main (even if advisory on Free/private):
gh api repos/{owner}/{repo}/branches/main/protection --method PUT --input - <<'EOF'
{
  "required_status_checks": {
    "strict": true,
    "contexts": ["Required checks"]
  },
  "enforce_admins": true,
  "required_pull_request_reviews": {
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false,
    "required_approving_review_count": 1,
    "require_last_push_approval": true
  },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "required_conversation_resolution": true
}
EOF
```

**Alternative:** Make the repo public (branch protection is free on public repos) or upgrade to GitHub Team when you need enforced protection.

The `hardening/github-main-protection.example.json` file in this project documents the intended protection rules as a reference.

---

## 6. First Deployment

Deployment is a manual, evidence-based process. You never deploy directly from your machine — you deploy a CI-verified artifact.

### 6.1 Trigger a Release-Evidence Build

The CI pipeline creates a deployable archive only when you include `[release-evidence]` in your commit message on a `release/**` branch:

```powershell
# Create a release branch:
git checkout -b release/staging

# Commit with the release-evidence marker:
git commit --allow-empty -m "[release-evidence] First staging deployment"
git push origin release/staging
```

Wait for the CI run to complete. The workflow will:
1. Run all tests and checks
2. Build the standalone package
3. Create an archive: `gls-package-<commitSHA>.tar.gz`
4. Record the SHA256 hash in the job log
5. Upload the archive as a GitHub Actions artifact (kept for 7 days)

### 6.2 Find the Deployment Details

You need three things from the CI run:

```powershell
# List recent runs:
gh run list --branch release/staging --limit 5

# Note the Run ID (first column, e.g., 12345678)
```

**To find the commit SHA:**

```powershell
git rev-parse HEAD
# Output: e.g., a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2
```

**To find the package SHA256:**

```powershell
# View the CI run log — look for the SHA256 line:
gh run view <RUN_ID> --log | Select-String "SHA256"

# Or open the run in browser:
gh run view <RUN_ID> --web
# Navigate to the "Source checks" job → look for the "Package and record SHA256" step
```

The SHA256 line looks like:
```
SHA256: a1b2c3d4e5f6...64 hex chars...  gls-package-<sha>.tar.gz
```

### 6.3 Run the Deploy Script

```powershell
.\infra\azure\deploy-staging.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging" `
    -RunId 12345678 `
    -CommitSha "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2" `
    -PackageSha256 "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890ab"
```

**What the deploy script does:**

1. **Validates inputs**: CommitSha is 40 hex chars, PackageSha256 is 64 hex chars.
2. **Checks the CI run**: Verifies it was a push event (not a PR), it succeeded, and the commit matches.
3. **Downloads the artifact**: From the specific CI run.
4. **Verifies SHA256**: The downloaded archive must match the hash you provided.
5. **Checks the package**: BUILD-INFO.json exists, server.js exists, start-production.mjs exists.
6. **Deploys**: Creates a ZIP and runs `az webapp deploy --type zip --clean true --restart true`.
7. **Confirms**: Polls the Front Door `/api/health` endpoint up to 60 times (5-second intervals) until it reports the correct commit SHA.

**Expected output:**

```
✓ Azure CLI version 2.x.x
✓ Subscription: <your subscription name>
✓ GitHub CLI authenticated
✓ Fetching run 12345678...
✓ Run repository: YOUR-USERNAME/gls-replica
✓ Run event: push
✓ Run conclusion: success
✓ Run head_sha matches commit
✓ Downloading artifact gls-build-a1b2c3d4...
✓ Archive SHA256 verified
✓ BUILD-INFO.json commit matches
✓ Deploying to app-glsrep-staging...
✓ Deployment started
  Waiting for health check... attempt 1/60
  Waiting for health check... attempt 2/60
  ...
✓ Health check passed — commit a1b2c3d4 is live
```

### 6.4 Verify via Health Endpoint

After deployment, check the health endpoint directly:

```powershell
# Via Front Door (this is what the deploy script polls):
$frontDoorUrl = az afd endpoint show -g "rg-glsreplica-staging" --profile-name "fd-glsrep-staging" --endpoint-name "ep-glsrep-staging" --query "hostName" -o tsv
curl "https://$frontDoorUrl/api/health"
```

Expected response:

```json
{
  "status": "alive",
  "buildCommit": "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2"
}
```

---

## 7. Database Bootstrap

After deploying the code, you need to run database migrations. This uses a separate script that grants **temporary** Key Vault access to the migration database URL, then revokes it when done.

### 7.1 Run the Bootstrap Script

```powershell
.\infra\azure\bootstrap-staging.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging"
```

### 7.2 What Happens Step by Step

1. **Finds the App Service** and its managed identity from the deployment outputs.
2. **Checks access**: Verifies the app identity does NOT already have access to the migration secret. If it does, the script refuses (prevents accidental double-grant).
3. **Grants temporary access**: Assigns `Key Vault Secrets User` role to the app identity, scoped to the `migration-database-url` secret only.
4. **Triggers migration**: Calls the app's internal migration endpoint. Because the app runs inside the VNet, it can reach the private PostgreSQL server.
5. **Polls readiness**: Calls `/api/readiness` up to 3 times until the app reports "ready" (meaning all tables and indexes exist).
6. **Revokes access** (in a `finally` block — runs even if the migration fails): Removes the `Key Vault Secrets User` role from the migration secret.
7. **Verifies revocation**: Confirms the app identity no longer has access to the migration secret.
8. **Runs boundary checks**: Tests the hosted boundary (health endpoint, headers, security controls).

### 7.3 Verify via Readiness Endpoint

```powershell
curl "https://$frontDoorUrl/api/readiness"
```

Expected response:

```json
{
  "status": "ready",
  "database": "connected",
  "schema": "valid"
}
```

### 7.4 Troubleshooting Migration Failures

| Issue | Cause | Fix |
|-------|-------|-----|
| `Key Vault access denied` | The managed identity doesn't have access to the Key Vault | Check that the identity has `Key Vault Secrets User` on the runtime secrets (not just migration) |
| `Cannot connect to database` | PostgreSQL is private — the app must be in the VNet | Verify the App Service has VNet integration: `az webapp show -g <rg> -n <app> --query "virtualNetworkSubnetId"` |
| `Migration failed` | SQL error in migration files | Check the app logs: `az webapp log tail -g <rg> -n <app>` |
| `Access not revoked` | Script crashed before cleanup | Manually revoke: `az role assignment delete --assignee <identity-id> --role "Key Vault Secrets User" --scope <secret-resource-id>` |

---

## 8. First Admin Creation

The first admin cannot be created through the web interface (public signup never creates administrators). Instead, use the controlled operator bootstrap.

### 8.1 Create the First Admin

```powershell
.\infra\azure\create-admin-azure.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -Email "your-email@example.com" `
    -Name "Your Name"
# -DeploymentName is optional; it defaults to the latest provision-* deployment in the resource group.
```

**What happens:**
1. Refuses if the App Service identity already has access to `migration-database-url`.
2. Temporarily grants the identity `Key Vault Secrets User` on that one secret.
3. Runs `scripts/azure-admin.mjs` inside the App Service (`az webapp exec`). It reads the operator login from Key Vault with the managed identity, checks the schema is migrated and that `users` and `sessions_log` are empty, then creates the admin and a `bootstrap_admin` record in one transaction. It never promotes or resets an existing account.
4. Generates a **random password** (never displayed to anyone).
5. The admin must use "Forgot Password" to set their own password.
6. Revokes the temporary access in a `finally` block, even if the setup fails.

### 8.2 Set Your Password

1. Go to your app's URL (the Front Door hostname).
2. Click "Sign In" → "Forgot Password".
3. Enter the email you used in the creation step.
4. Check your email for the password reset link (requires email provider to be configured; see Section 10 for adding an email provider secret to Key Vault).
5. Set a strong password (minimum 10 characters).
6. Log in. You will be prompted to set up MFA.

### 8.3 If Email Is Not Yet Configured

If you haven't set up an email provider yet, you can retrieve the reset token from the database. This requires temporary database access:

```powershell
# From the App Service console:
az webapp ssh -g "rg-glsreplica-staging" -n "app-glsrep-staging"

# In the SSH session, check the logs for the reset token
# Or query the database directly if you have temporary admin access
```

**Better approach:** Configure your email provider (see Key Vault section) before creating the first admin.

---

## 9. Custom Domain Setup

### 9.1 Prerequisites

You need:
- A domain you control (from any registrar: Namecheap, Cloudflare, GoDaddy, Squarespace, etc.)
- Access to the domain's DNS settings
- The Front Door endpoint hostname (from Azure)

### 9.2 Get Your Front Door Hostname

```powershell
$frontDoorHostname = az afd endpoint show `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --endpoint-name "ep-glsrep-staging" `
    --query "hostName" -o tsv

Write-Host "Your Front Door hostname: $frontDoorHostname"
# Example output: ep-glsrep-staging-abc123.z01.azurefd.net
```

### 9.3 DNS Configuration

#### For a subdomain (e.g., `app.yourdomain.com`) — RECOMMENDED to start:

Add a CNAME record at your DNS provider:

| Type | Name | Value | TTL |
|------|------|-------|-----|
| CNAME | `app` | `ep-glsrep-staging-abc123.z01.azurefd.net` | 300 |

#### For an apex domain (e.g., `yourdomain.com`):

Apex domains (no subdomain) cannot use CNAME records. You have two options:

**Option A: ALIAS/ANAME record** (if your DNS provider supports it — Cloudflare, Route53, DNSimple do):

| Type | Name | Value |
|------|------|-------|
| ALIAS | `@` | `ep-glsrep-staging-abc123.z01.azurefd.net` |

**Option B: CNAME flattening** (Cloudflare calls this "CNAME at apex"):
Works the same as Option A, just implemented differently.

### 9.4 Domain Validation

Before Azure issues a TLS certificate, it needs to verify you own the domain. Add this TXT record:

| Type | Name | Value |
|------|------|-------|
| TXT | `_dnsauth.app` | (Azure will tell you the value — see step 9.5) |

### 9.5 Add Custom Domain to Front Door

```powershell
# Add the custom domain:
az afd custom-domain create `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --custom-domain-name "app-yourdomain" `
    --host-name "app.yourdomain.com" `
    --certificate-type "ManagedCertificate" `
    --minimum-tls-version "TLS12"

# Get the validation token:
az afd custom-domain show `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --custom-domain-name "app-yourdomain" `
    --query "validationProperties.validationToken" -o tsv
```

Add the validation token as a TXT record (see 9.4), then wait for validation:

```powershell
# Check validation status (may take 5-30 minutes):
az afd custom-domain show `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --custom-domain-name "app-yourdomain" `
    --query "{DomainValidation:domainValidationState, Certificate:tlsSettings.certificateType}" -o table
```

States: `Pending` → `Approved` → `InternalApproved`.

### 9.6 Associate Domain with Endpoint Route

```powershell
# Update the route to include your custom domain:
az afd route update `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --endpoint-name "ep-glsrep-staging" `
    --route-name "default-route" `
    --custom-domains "app-yourdomain"
```

### 9.7 Verify HTTPS

Wait for the managed TLS certificate to be provisioned (can take up to 1 hour on first setup):

```powershell
# Check certificate status:
az afd custom-domain show `
    -g "rg-glsreplica-staging" `
    --profile-name "fd-glsrep-staging" `
    --custom-domain-name "app-yourdomain" `
    --query "{ValidationState:domainValidationState, CertificateState:deploymentStatus}" -o table
```

Then test:

```powershell
curl https://app.yourdomain.com/api/health
```

### 9.8 Update SITE_URL

After your custom domain is working, update the `SITE_URL` environment variable on the App Service:

```powershell
az webapp config appsettings set `
    -g "rg-glsreplica-staging" `
    -n "app-glsrep-staging" `
    --settings SITE_URL="https://app.yourdomain.com"
```

**Important:** Also update the `GLS_FRONT_DOOR_ID` if you haven't already. This is the Front Door profile ID (not endpoint ID):

```powershell
$fdId = az afd profile show -g "rg-glsreplica-staging" --profile-name "fd-glsrep-staging" --query "frontDoorId" -o tsv
az webapp config appsettings set -g "rg-glsreplica-staging" -n "app-glsrep-staging" --settings GLS_FRONT_DOOR_ID="$fdId"
```

---

## 10. Key Vault & Secrets Management

### 10.1 Understanding the Secret Model

There are three categories of secrets, each with different access rules:

| Category | Example | Who Can Read | Stored Where |
|----------|---------|-------------|--------------|
| **Runtime** | `database-url`, `auth-secret`, `mfa-encryption-key`, `cron-secret`, `azure-storage-connection-string` | App (managed identity) | Client Key Vault |
| **Provider** | `resend-api-key`, `stripe-secret-key` | App (managed identity, only if explicitly granted) | Client Key Vault |
| **Migration** | `migration-database-url` | Operator only (temporary access during bootstrap) | Client Key Vault |
| **Operational** | `ops-google-workspace-password`, `ops-stripe-recovery-codes` | Humans only (never the app) | Client Key Vault (ops- prefix) |
| **Shared Admin** | PostgreSQL admin password | Azure Resource Manager only (during Bicep deployments) | Operator Key Vault |

**Key principle:** The app identity gets `Key Vault Secrets User` scoped to **individual secrets**, never to the whole Key Vault. The migration secret is explicitly excluded from permanent app access.

### 10.2 How App Service Reads Secrets

App Service settings reference Key Vault via the `@Microsoft.KeyVault(...)` syntax:

```
DATABASE_URL = @Microsoft.KeyVault(VaultName=kv-glsrep-staging;SecretName=database-url)
AUTH_SECRET  = @Microsoft.KeyVault(VaultName=kv-glsrep-staging;SecretName=auth-secret)
```

Azure resolves these references at runtime using the App Service's managed identity. The actual secret values never appear in App Service configuration — only the Key Vault reference.

### 10.3 View Secrets (Safely)

```powershell
# List secret names (not values):
az keyvault secret list --vault-name "kv-glsrep-staging" --query "[].{Name:name, Enabled:attributes.enabled}" -o table

# View a specific secret value (operator access required):
az keyvault secret show --vault-name "kv-glsrep-staging" -n "auth-secret" --query "value" -o tsv
```

**Warning:** Never display secrets in shared terminals or log files. Use `--query "value" -o tsv` to get the value without additional metadata.

### 10.4 Add a Provider Secret

To add a new provider secret (e.g., Resend email API key):

```powershell
# 1. Store the secret in Key Vault:
az keyvault secret set --vault-name "kv-glsrep-staging" -n "resend-api-key" --value "re_YOUR_API_KEY"

# 2. Grant the app identity access to this specific secret:
$identityId = az webapp identity show -g "rg-glsreplica-staging" -n "app-glsrep-staging" --query "principalId" -o tsv
$secretId = az keyvault secret show --vault-name "kv-glsrep-staging" -n "resend-api-key" --query "id" -o tsv

az role assignment create `
    --assignee $identityId `
    --role "Key Vault Secrets User" `
    --scope $secretId

# 3. Add the Key Vault reference to App Service:
az webapp config appsettings set `
    -g "rg-glsreplica-staging" `
    -n "app-glsrep-staging" `
    --settings RESEND_API_KEY="@Microsoft.KeyVault(VaultName=kv-glsrep-staging;SecretName=resend-api-key)"
```

### 10.5 Rotate Secrets

To rotate a secret (e.g., `auth-secret`):

```powershell
# 1. Generate a new value:
$newSecret = [Convert]::ToBase64String((1..48 | ForEach-Object { Get-Random -Maximum 256 }) -as [byte[]])

# 2. Update in Key Vault:
az keyvault secret set --vault-name "kv-glsrep-staging" -n "auth-secret" --value $newSecret

# 3. Restart the App Service to pick up the new value:
az webapp restart -g "rg-glsreplica-staging" -n "app-glsrep-staging"
```

**Warning:** Rotating `auth-secret` invalidates all existing sessions (everyone gets signed out). Rotating `mfa-encryption-key` without re-encrypting MFA seeds will lock out all MFA users.

### 10.6 Using migrate-secrets.ps1 for Operational Secrets

For secrets that need to be entered manually (like a third-party password), use the migrate-secrets script. It temporarily opens Key Vault to your IP, accepts the secret via a masked prompt, stores it, and closes access:

```powershell
.\infra\azure\migrate-secrets.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -VaultName "kv-glsrep-staging" `
    -SecretNames @("ops-google-workspace-password", "ops-stripe-recovery-codes")
```

---

## 11. Security Verification

### 11.1 Verify Operational Security

```powershell
.\infra\azure\verify-security.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging"
```

**What it checks:**

| Check | Expected Result |
|-------|-----------------|
| Key Vault public access | Disabled |
| Key Vault RBAC enabled | Yes |
| Key Vault purge protection | Enabled |
| All required secrets exist | ✓ |
| App Service does NOT reference `ops-` secrets | ✓ |
| App identity does NOT have broad Key Vault roles | ✓ (only per-secret access) |
| App identity does NOT have migration-database-url access | ✓ |
| Human operators have correct roles | ✓ |

### 11.2 Verify Recovery Readiness

```powershell
.\infra\azure\verify-recovery.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging"
```

**What it checks:**

| Check | Expected Result |
|-------|-----------------|
| PostgreSQL backup retention | ≥7 days |
| Blob soft delete | ≥7 days |
| Container soft delete | ≥7 days |
| Key Vault soft delete | ≥90 days |
| Key Vault purge protection | Enabled |
| PostgreSQL public access | Disabled |
| Blob public access | Disabled |
| Key Vault public access | Disabled |
| Metric alerts exist | ≥4 alerts |
| Front Door health | Healthy |
| Running commit | Matches expected |

### 11.3 Manual Security Checks

#### Test that direct origin access is blocked:

```powershell
# Get the App Service direct URL (not Front Door):
$appUrl = az webapp show -g "rg-glsreplica-staging" -n "app-glsrep-staging" --query "defaultHostName" -o tsv

# Try to access directly — should be BLOCKED:
curl "https://$appUrl/api/health"
# Expected: 403 Forbidden
```

#### Test security headers:

```powershell
# Check response headers from Front Door:
curl -I "https://your-frontdoor-hostname/api/health"
```

Expected headers:

```
Strict-Transport-Security: max-age=63072000; includeSubDomains; preload
X-Frame-Options: DENY
X-Content-Type-Options: nosniff
Content-Security-Policy: default-src 'self'; frame-ancestors 'none'; ...
Cache-Control: private, no-store
```

#### Test that FTP is disabled:

```powershell
az webapp show -g "rg-glsreplica-staging" -n "app-glsrep-staging" --query "siteConfig.ftpsState" -o tsv
# Expected: Disabled
```

#### Test that SCM basic auth is disabled:

```powershell
az webapp show -g "rg-glsreplica-staging" -n "app-glsrep-staging" --query "siteConfig.scmMinTlsVersion" -o tsv
# Expected: 1.2 (and basic auth is off)
```

---

## 12. Monitoring & Alerting

### 12.1 Application Insights Overview

Application Insights collects:
- Request logs (URL, response time, status code)
- Dependency calls (database, storage, external APIs)
- Exceptions and stack traces
- Custom events and metrics
- Performance counters

Access it in the Azure Portal:
1. Go to your resource group
2. Click the Application Insights resource (`appi-glsrep-staging`)
3. Use the "Overview" blade for quick health metrics
4. Use "Logs" for Kusto Query Language (KQL) queries
5. Use "Live Metrics" for real-time monitoring

### 12.2 Setting Up Action Groups (Email/SMS Alerts)

Before alerts can notify you, you need an **action group**:

```powershell
# Create an action group with email notification:
az monitor action-group create `
    -g "rg-glsreplica-staging" `
    -n "ag-glsrep-email" `
    --short-name "glsrep" `
    --action email owner your-email@example.com

# If you also want SMS (Azure charges ~$0.05/SMS):
az monitor action-group create `
    -g "rg-glsreplica-staging" `
    -n "ag-glsrep-sms" `
    --short-name "glsrep" `
    --action email owner your-email@example.com `
    --action sms owner "+1" "1234567890"
```

Then connect the action group to your metric alerts. The Bicep template creates alerts but only connects them when an action group ID is provided. Re-run the provisioning script with the `-ActionGroupId` parameter:

```powershell
$actionGroupId = az monitor action-group show -g "rg-glsreplica-staging" -n "ag-glsrep-email" --query "id" -o tsv

# Re-provision to connect alerts (idempotent):
.\infra\azure\provision-staging.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -ActionGroupId $actionGroupId
```

### 12.3 Understanding Metric Alerts

| Alert | Metric | Condition | Severity | What It Means |
|-------|--------|-----------|----------|---------------|
| Front Door origin health | OriginHealthPercentage | < 90% over 5 min | Sev 1 | Your app is not responding to health probes |
| Front Door 5xx | Percentage5XX | > 5% over 5 min | Sev 1 | Lots of server errors |
| App Service 5xx | Http5xx | > 5 total in 5 min | Sev 2 | Server errors on the app itself |
| PostgreSQL failed connections | connections_failed | > 5 in 5 min | Sev 2 | Database connectivity issues |
| Scheduled job failures | RunsFailed | > 0 in 1 hour | Sev 2 | A cron job failed |

### 12.4 Useful Log Analytics Queries

Access Log Analytics: Azure Portal → Log Analytics Workspace → Logs.

**Recent errors:**
```kusto
AppServiceHTTPLogs
| where ScStatus >= 500
| order by TimeGenerated desc
| take 50
```

**Slow requests (>2 seconds):**
```kusto
AppServiceHTTPLogs
| where TimeTaken > 2000
| order by TimeGenerated desc
| take 50
```

**Failed database connections:**
```kusto
AzureDiagnostics
| where ResourceType == "FLEXIBLESERVERS"
| where Category == "PostgreSQLLogs"
| where Message contains "connection"
| order by TimeGenerated desc
| take 50
```

**Application Insights — failed requests:**
```kusto
requests
| where success == false
| order by timestamp desc
| take 50
```

### 12.5 Create a Dashboard

In the Azure Portal:
1. Go to "Dashboards" (top of portal)
2. Click "New dashboard" → "Blank dashboard"
3. Add tiles:
   - Application Insights → Overview metrics
   - Front Door → Origin health
   - App Service → HTTP errors
   - PostgreSQL → Active connections
4. Save and pin for quick access

---

## 13. Multi-Tenant Isolation

### 13.1 The Isolation Model

Each tenant (business) gets completely separate:

| Resource | Isolation |
|----------|-----------|
| PostgreSQL database | Own database on shared server, own restricted login |
| Storage | Own storage account, own blob container |
| Key Vault | Own Key Vault, own secrets |
| App Service | Own App Service (on shared plan) |
| Front Door endpoint | Own endpoint, own custom domain |
| Application Insights | Own telemetry |
| Scheduled jobs | Own Logic Apps |

What's shared (cost-saving only — no data crosses):
- VNet and subnets
- PostgreSQL server (but each tenant has its own database and login)
- App Service plan (but each tenant has its own app)
- Front Door profile (but each tenant has its own endpoint)

### 13.2 Database Isolation

The runtime login for each tenant:
- **Cannot** create databases, roles, or schemas
- **Cannot** TRUNCATE, DROP, or use DDL
- **Cannot** bypass row-level security
- Has DML (SELECT, INSERT, UPDATE, DELETE) only on its own database's tables
- **Cannot** connect to another tenant's database (proven in CI with real PostgreSQL)

The app validates on every request:
- The actual database name matches `GLS_DATABASE_NAME`
- The actual role matches `GLS_DATABASE_ROLE`
- The stored client binding matches `GLS_CLIENT_ID`
- The runtime role does not have admin capabilities

### 13.3 Session Isolation

JWT tokens are **client-bound**: the audience claim is `gls:<CLIENT_ID>`. A token signed for tenant A cannot be used in tenant B's deployment, even if the same `AUTH_SECRET` were accidentally shared (the audience check would reject it).

### 13.4 Verify Isolation

```powershell
.\infra\azure\verify-isolation.ps1 `
    -ResourceGroup "rg-glsrep-shared" `
    -DeploymentA "glsrep-business-acme" `
    -DeploymentB "glsrep-business-beta"
```

This verifies:
- Different App Service names
- Different database names
- Different database logins
- Different storage accounts
- Different Key Vault names
- Different Front Door endpoints
- Different Application Insights instances
- Each app's settings point to its own resources (not the other's)

---

## 14. CI/CD Pipeline Deep Dive

### 14.1 Why CI Never Deploys

This is the most important architectural decision:

1. **GitHub Actions has read-only permissions** (`permissions: contents: read`). It cannot write to the repo, cannot trigger deployments, cannot access Azure credentials.
2. **No cloud credentials in CI.** There are no Azure secrets in GitHub Actions. The CI workflow doesn't even log in to Azure.
3. **Deployment requires a human operator** with Azure access to run the deploy script from their machine.

This means: even if someone compromises your GitHub Actions (supply-chain attack on a dependency, compromised action), they **cannot** deploy to your Azure environment. The worst they can do is fail your CI.

### 14.2 Commit Markers

| Marker | Effect |
|--------|--------|
| `[release-evidence]` | Full CI + uploads the deployment archive (7-day retention). Only on `release/**` branches. |
| `[full-ci]` | Forces full CI (normally some branches skip expensive jobs) |
| `[hosted-load]` | Full CI + read-only load test against the live staging environment |
| `[hosted-boundary]` | Full CI + hosted boundary verification (health, headers, security) |

### 14.3 The SHA256 Verification Chain

The chain of trust from code to deployment:

```
1. Developer pushes commit abc123 to release/staging
2. CI runs on commit abc123
   → Builds Next.js standalone package
   → Creates gls-package-abc123.tar.gz
   → Prints SHA256: def456...
   → Uploads as artifact "gls-build-abc123"
3. Operator reviews CI results, notes:
   - Run ID: 12345678
   - Commit SHA: abc123...
   - Package SHA256: def456...
4. Operator runs deploy-staging.ps1 with all three values
   → Script downloads artifact from run 12345678
   → Verifies run was successful, correct repo, correct commit
   → Verifies downloaded file SHA256 matches def456...
   → Deploys the exact verified archive
   → Confirms /api/health reports commit abc123
```

No bytes are modified between CI and deployment. Build once, deploy the same bytes.

### 14.4 GitHub Actions Pinning

All third-party actions are pinned to exact commit SHAs:

```yaml
# GOOD — pinned to exact commit:
- uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262

# BAD — pinned to tag (can be moved by the action maintainer):
- uses: actions/checkout@v4
```

This prevents supply-chain attacks where an action maintainer (or attacker) pushes malicious code to an existing tag. The tag `v4` can point to different code over time; a commit SHA is immutable.

### 14.5 Artifact Retention

GitHub Actions artifacts are kept for **7 days** (configurable). This means:
- You have 7 days after a release-evidence build to deploy it
- After 7 days, the artifact is gone — you must create a new one
- Rollback to an older version requires that version's artifact to still exist
- **Plan deployments within the 7-day window**

GitHub Free has a **0.5 GB** storage limit for artifacts. If you hit this, delete old artifacts:

```powershell
# List artifacts:
gh api repos/{owner}/{repo}/actions/artifacts --paginate | ConvertFrom-Json | Select-Object -ExpandProperty artifacts | Format-Table name,size_in_bytes,created_at

# Delete an artifact:
gh api repos/{owner}/{repo}/actions/artifacts/{artifact_id} --method DELETE
```

---

## 15. Scheduled Jobs (Cron)

### 15.1 How They Work

Scheduled jobs use **Azure Logic Apps** (Consumption tier — pay per execution):
- Each Logic App calls an API route on your app via Front Door
- Authenticated with a bearer token (`CRON_SECRET` from Key Vault)
- Inputs and outputs are hidden from Logic Apps run history (security)
- Disabled by default

### 15.2 Enable Scheduled Jobs

```powershell
# Enable the cleanup cron (runs daily):
az logic workflow update `
    -g "rg-glsreplica-staging" `
    -n "logic-glsrep-daily-cleanup" `
    --state Enabled

# Enable the hourly processing cron:
az logic workflow update `
    -g "rg-glsreplica-staging" `
    -n "logic-glsrep-hourly-process" `
    --state Enabled
```

### 15.3 Monitor Job Runs

```powershell
# Check recent runs of a Logic App:
az logic workflow-run list `
    -g "rg-glsreplica-staging" `
    --workflow-name "logic-glsrep-daily-cleanup" `
    --top 5 `
    --query "[].{StartTime:startTime, Status:status, Duration:correlation.clientTrackingId}" `
    -o table
```

Or in the Azure Portal: Logic Apps → your logic app → Run history.

### 15.4 Cron Secret Rotation

```powershell
# Generate new cron secret:
$newCronSecret = [Convert]::ToBase64String((1..32 | ForEach-Object { Get-Random -Maximum 256 }) -as [byte[]])

# Update in Key Vault:
az keyvault secret set --vault-name "kv-glsrep-staging" -n "cron-secret" --value $newCronSecret

# Update the Logic App parameter:
# This requires re-running provision with the new secret, or manually updating the Logic App's HTTP action bearer token

# Restart the app to pick up the new secret:
az webapp restart -g "rg-glsreplica-staging" -n "app-glsrep-staging"
```

---

## 16. Backup & Recovery

### 16.1 PostgreSQL Backups

Azure PostgreSQL Flexible Server automatically takes backups:

| Setting | Value |
|---------|-------|
| Backup type | Full daily + incremental |
| Retention | 7 days (configurable to 35) |
| Point-in-time restore | Any point in the last 7 days |
| Geographic redundancy | Disabled (can be enabled for production) |

**To restore to a point in time:**

```powershell
# Restore to a specific point in time (creates a NEW server):
az postgres flexible-server restore `
    -g "rg-glsreplica-staging" `
    --name "psql-glsrep-staging-restored" `
    --source-server "psql-glsrep-staging" `
    --restore-time "2026-12-07T10:00:00Z"
```

**Important:** This creates a **new** PostgreSQL server. You need to:
1. Update the `database-url` secret in Key Vault to point to the new server
2. Restart the App Service
3. Eventually delete the old server or the restored server

### 16.2 Blob Storage Soft Delete

Blob soft delete is enabled with 7-day retention:

```powershell
# Check soft delete settings:
az storage account blob-service-properties show `
    --account-name "stglsrepstaging" `
    --query "{BlobSoftDelete:deleteRetentionPolicy.enabled, BlobRetentionDays:deleteRetentionPolicy.days, ContainerSoftDelete:containerDeleteRetentionPolicy.enabled, ContainerRetentionDays:containerDeleteRetentionPolicy.days}" `
    -o table
```

**To recover a deleted blob:**

```powershell
# List soft-deleted blobs:
az storage blob list `
    --account-name "stglsrepstaging" `
    --container-name "files" `
    --include d `
    --query "[?deleted].{Name:name, DeletedTime:properties.deletedTime}" `
    -o table

# Undelete a blob:
az storage blob undelete `
    --account-name "stglsrepstaging" `
    --container-name "files" `
    --name "path/to/file.pdf"
```

### 16.3 Key Vault Protection

| Protection | Setting |
|------------|---------|
| Soft delete | 90 days (cannot be disabled once enabled) |
| Purge protection | Enabled (deleted secrets are recoverable for 90 days, cannot be force-purged) |

**To recover a deleted secret:**

```powershell
# List deleted secrets:
az keyvault secret list-deleted --vault-name "kv-glsrep-staging" -o table

# Recover a deleted secret:
az keyvault secret recover --vault-name "kv-glsrep-staging" -n "auth-secret"
```

### 16.4 Application Rollback

To roll back to a previous version, deploy an older CI artifact:

```powershell
# 1. Find the older artifact:
gh run list --branch release/staging --limit 10

# 2. Get the commit SHA and package SHA256 from the older run

# 3. Deploy the older artifact (same script, older values):
.\infra\azure\deploy-staging.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging" `
    -RunId <OLDER_RUN_ID> `
    -CommitSha "<OLDER_COMMIT_SHA>" `
    -PackageSha256 "<OLDER_PACKAGE_SHA256>"
```

**Warning:** The older artifact must still exist (7-day retention). Database migrations only go forward — make sure the older code is compatible with the current database schema.

### 16.5 Key Vault Failure Handling

If Key Vault is inaccessible:
- The app cannot start (all secrets are Key Vault references)
- Recovery: Check Key Vault status, network rules, and managed identity RBAC
- Key Vault itself has no "restore from backup" — it's always available as long as the resource exists

---

## 17. Operational Runbook

### 17.1 Day-to-Day Operations

| Task | How Often | Command |
|------|-----------|---------|
| Check health | As needed | `curl https://your-domain/api/health` |
| Check readiness | After deployment | `curl https://your-domain/api/readiness` |
| View app logs | As needed | `az webapp log tail -g <rg> -n <app>` |
| Check CI status | Per PR | `gh run list --limit 5` |
| Review alerts | Daily | Azure Portal → Monitor → Alerts |

### 17.2 Deploying Updates

```powershell
# 1. Work on a branch, merge to main via PR
# 2. Create release-evidence build:
git checkout release/staging
git merge main -m "[release-evidence] What changed"
git push origin release/staging

# 3. Wait for CI to pass, note Run ID + commit SHA + package SHA256

# 4. Deploy:
.\infra\azure\deploy-staging.ps1 -ResourceGroup <rg> -DeploymentName <dep> -RunId <id> -CommitSha <sha> -PackageSha256 <hash>

# 5. Bootstrap (if database migrations):
.\infra\azure\bootstrap-staging.ps1 -ResourceGroup <rg> -DeploymentName <dep>

# 6. Verify:
curl https://your-domain/api/health
curl https://your-domain/api/readiness
```

### 17.3 Rolling Back

```powershell
# Deploy the previous known-good artifact:
.\infra\azure\deploy-staging.ps1 -ResourceGroup <rg> -DeploymentName <dep> -RunId <previous-id> -CommitSha <previous-sha> -PackageSha256 <previous-hash>

# Note: Database migrations cannot be rolled back automatically.
# If the rollback requires a database schema change, you'll need to handle it manually.
```

### 17.4 Rotating Secrets

| Secret | Impact of Rotation | Recovery |
|--------|-------------------|----------|
| `auth-secret` | All users signed out | Users sign in again |
| `mfa-encryption-key` | All MFA seeds corrupted if not re-encrypted | Must re-encrypt or re-enroll MFA |
| `database-url` | App cannot connect | Restart app after update |
| `cron-secret` | Cron jobs fail | Update Logic Apps and restart app |
| `azure-storage-connection-string` | File access fails | Update and restart |

### 17.5 Adding New Operators

```powershell
.\infra\azure\configure-access.ps1 `
    -ResourceGroup "rg-glsreplica-staging" `
    -DeploymentName "glsrep-staging" `
    -OperatorEmail "new-operator@example.com" `
    -OperatorName "New Operator" `
    -Role "Contributor"
```

### 17.6 Decommissioning

To completely remove a deployment:

```powershell
# Delete the entire resource group (IRREVERSIBLE after purge protection expires):
az group delete --name "rg-glsreplica-staging" --yes

# Note: Key Vaults with purge protection will be soft-deleted for 90 days.
# To purge immediately (if you have permission):
az keyvault purge --name "kv-glsrep-staging"
```

---

## 18. Cost Estimation

### 18.1 Standalone Deployment (One Tenant)

| Resource | SKU | Estimated Monthly Cost |
|----------|-----|----------------------|
| **App Service Plan** | B1 (1 core, 1.75 GB RAM) | ~$13 |
| **PostgreSQL Flexible Server** | Burstable B1ms (1 vCore, 2 GB RAM) | ~$12 |
| **Azure Front Door** | Standard tier | ~$35 base + ~$0.01/10K requests |
| **Storage Account** | Standard LRS, <1 GB | ~$0.02 |
| **Key Vault** | Standard, ~100 operations/day | ~$0.03 |
| **Application Insights** | <1 GB/month ingestion | ~$2.76/GB (first 5 GB free) |
| **Log Analytics** | <1 GB/month | ~$2.76/GB (first 5 GB/month free for 31 days) |
| **Logic Apps** | Consumption, 2 jobs | ~$0.01/month |
| **VNet** | No direct cost | $0 |
| **Private DNS Zones** | 3 zones | ~$0.50/zone = $1.50 |
| **Private Endpoints** | 2 endpoints | ~$7.30 each = $14.60 |
| **Metric Alerts** | 5 alerts | Free (first 10 signal dimensions) |
| **Managed Identity** | System-assigned | $0 |
| | | |
| **TOTAL (estimated)** | | **~$80-85/month** |

### 18.2 Shared Foundation + 2 Tenants

| Resource | SKU | Estimated Monthly Cost |
|----------|-----|----------------------|
| **Foundation** (VNet, PostgreSQL, ASP, FD, logging) | | ~$62 |
| **Tenant 1** (App, storage, Key Vault, endpoints, alerts) | | ~$18 |
| **Tenant 2** (App, storage, Key Vault, endpoints, alerts) | | ~$18 |
| **TOTAL** | | **~$98/month** |

Each additional tenant adds ~$18/month.

### 18.3 Tips to Reduce Costs

1. **Dev/Test pricing**: Enable Dev/Test on your subscription (Azure Portal → Subscriptions → your sub → Dev/Test) for discounted App Service and other rates. Requires Visual Studio subscription.

2. **Free tier App Service**: Use F1 (free) for development. Limitations: no custom domain, no SSL, no always-on, 60 min/day compute. Not suitable for production.

3. **Reduce Front Door costs**: Front Door Standard is ~$35/month minimum. For development, you can skip Front Door and access the App Service directly (losing the security of Front Door IP restriction). **Not recommended for production.**

4. **Reduce PostgreSQL costs**: B1ms is the cheapest. For even lower costs, consider:
   - Stop the server when not in use: `az postgres flexible-server stop -g <rg> -n <server>`
   - Resume when needed: `az postgres flexible-server start -g <rg> -n <server>`

5. **Reserved instances**: For production, 1-year or 3-year reserved instances save 25-50% on App Service and PostgreSQL.

6. **Spot instances**: Not available for App Service or PostgreSQL.

7. **Budget alerts**: Set up a cost alert to avoid surprises:
   ```powershell
   az consumption budget create `
       --budget-name "glsrep-monthly" `
       --amount 100 `
       --time-grain Monthly `
       --category Cost `
       --resource-group "rg-glsreplica-staging" `
       --notifications "{\"Actual_GreaterThan_80\":{\"enabled\":true,\"operator\":\"GreaterThan\",\"threshold\":80,\"contactEmails\":[\"your-email@example.com\"]}}"
   ```

---

## 19. Troubleshooting

### 19.1 Common Deployment Failures

| Symptom | Cause | Fix |
|---------|-------|-----|
| `deploy-staging.ps1` says "Run not found" | Wrong Run ID | Copy the Run ID from `gh run list`, not the check ID |
| `deploy-staging.ps1` says "SHA256 mismatch" | Wrong SHA256 or corrupted download | Re-download: `gh run download <id>` and manually check SHA256 |
| `deploy-staging.ps1` says "Run event is pull_request, expected push" | The build ran on a PR, not a push | Only `[release-evidence]` pushes to `release/**` branches produce deployable artifacts |
| Health check never passes | App is crashing on startup | Check logs: `az webapp log tail -g <rg> -n <app>` |
| Health check times out | Front Door hasn't routed to new app yet | Wait longer (can take up to 5 minutes for Front Door cache), or check Front Door health probe status |

### 19.2 Key Vault Access Denied

```
Error: The user, group or application ... does not have secrets get permission on key vault ...
```

**Causes:**
1. The managed identity doesn't have `Key Vault Secrets User` on the specific secret
2. Key Vault's public network access is disabled and the request isn't coming from the VNet

**Fix:**
```powershell
# Check current role assignments:
$identityId = az webapp identity show -g <rg> -n <app> --query "principalId" -o tsv
az role assignment list --assignee $identityId --scope "/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.KeyVault/vaults/<vault>" -o table

# Grant access to a specific secret:
$secretId = az keyvault secret show --vault-name <vault> -n <secret-name> --query "id" -o tsv
az role assignment create --assignee $identityId --role "Key Vault Secrets User" --scope $secretId
```

### 19.3 Front Door Health Probe Failures

**Symptoms:** Front Door shows origin health < 100%, or returns 503 errors.

**Diagnosis:**
```powershell
# Check origin health:
az afd origin show -g <rg> --profile-name <fd-profile> --origin-group-name <group> --origin-name <origin> --query "{Health:enabledState, HostName:hostName}" -o table

# Check the App Service directly (from Azure Cloud Shell or VNet):
curl https://<app>.azurewebsites.net/api/health
```

**Common causes:**
1. App is down (check App Service logs)
2. App Service IP restrictions are blocking Front Door (check the Front Door ID header match)
3. Health probe path is wrong (should be `/api/health`)
4. App Service is restarting (wait for restart to complete)

### 19.4 Database Connection Issues

**Symptoms:** App returns 500 errors, logs show "connection refused" or "timeout".

**Diagnosis:**
```powershell
# Check PostgreSQL status:
az postgres flexible-server show -g <rg> -n <server> --query "{State:state, PublicAccess:network.publicNetworkAccess}" -o table

# Check if the server is running:
az postgres flexible-server show -g <rg> -n <server> --query "state" -o tsv
# Should be "Ready"
```

**Common causes:**
1. PostgreSQL server is stopped: `az postgres flexible-server start -g <rg> -n <server>`
2. Database doesn't exist yet (run bootstrap)
3. Connection string in Key Vault is wrong
4. VNet integration is broken (check App Service networking)

### 19.5 SSL Certificate Issues

**Symptoms:** Browser shows certificate error on custom domain.

**Diagnosis:**
```powershell
az afd custom-domain show -g <rg> --profile-name <fd> --custom-domain-name <domain> --query "{ValidationState:domainValidationState, DeploymentStatus:deploymentStatus}" -o table
```

**Common causes:**
1. DNS validation TXT record not set or not propagated (wait up to 48 hours)
2. CNAME record not pointing to Front Door endpoint
3. Certificate provisioning takes up to 1 hour on first setup
4. Domain validation expired (re-create the custom domain)

### 19.6 CI Pipeline Failures

| Failure | Cause | Fix |
|---------|-------|-----|
| "npm audit" fails | High-severity vulnerability in a dependency | Run `npm audit fix` or update the specific package |
| "typecheck" fails | TypeScript error | Fix the type error in your code |
| "audit-api-routes" fails | Unclassified API route | Add a guard (`requireUser`) or classification (explicit-public) |
| "audit-sensitive-logging" fails | `console.log` with sensitive keyword | Remove the log or add it to the known-safe list |
| "Bicep compilation" fails | Syntax error in .bicep file | Fix the Bicep template |
| Integration tests fail | Database test failure | Check the test, may need to update migration files |

---

## 20. Security Checklist

### 20.1 Pre-Launch Security Checklist

#### Infrastructure
- [ ] VNet created with 3 subnets (app, postgres, private-endpoints)
- [ ] PostgreSQL public access: **Disabled**
- [ ] PostgreSQL SSL: **verify-full** required
- [ ] Blob Storage public access: **Disabled**
- [ ] Blob Storage minimum TLS: **1.2**
- [ ] Key Vault public access: **Disabled**
- [ ] Key Vault RBAC authorization: **Enabled**
- [ ] Key Vault purge protection: **Enabled**
- [ ] Key Vault soft delete: **90 days**
- [ ] App Service: HTTPS only
- [ ] App Service: FTP **Disabled**
- [ ] App Service: SCM basic auth **Disabled**
- [ ] App Service: Minimum TLS **1.2**
- [ ] App Service: IP restrictions — **default deny, only Front Door allowed**
- [ ] App Service: VNet integration enabled, all traffic routed through VNet
- [ ] Front Door: HTTPS redirect enabled
- [ ] Front Door: TLS 1.2 minimum
- [ ] Front Door: Certificate name check enforced

#### Secrets
- [ ] All secrets in Key Vault (none in app settings as plain text)
- [ ] App identity has per-secret RBAC only (not vault-level access)
- [ ] App identity does NOT have access to migration-database-url
- [ ] `AUTH_SECRET` is ≥32 characters, randomly generated
- [ ] `GLS_MFA_ENCRYPTION_KEY` is 32 bytes, different from AUTH_SECRET
- [ ] No secrets in environment variables or code
- [ ] `.env*` files in .gitignore
- [ ] No `NEXT_PUBLIC_` secrets
- [ ] `ops-` prefixed secrets are not referenced by the app

#### Application
- [ ] Security headers: HSTS, X-Frame-Options: DENY, nosniff, CSP
- [ ] API responses: Cache-Control: private, no-store
- [ ] CSRF: Origin header validation on all mutating requests
- [ ] Authentication: JWT with pinned algorithm (HS256), audience-bound to client
- [ ] Passwords: bcrypt with cost ≥10
- [ ] Rate limiting: Per-email and per-IP lockout on login
- [ ] MFA: AES-256-GCM sealed TOTP seeds, replay prevention
- [ ] SQL: All queries parameterized ($1, $2, ...)
- [ ] Input validation: Zod schemas on all user input
- [ ] HTML sanitization: sanitize-html on user-generated HTML
- [ ] No test-mode flags in production (TUTOR_MOCK, ALLOW_BROWSER_DEMO, etc.)
- [ ] Production startup fails closed on missing required config
- [ ] Server-only modules use `"server-only"` import

#### CI/CD
- [ ] GitHub Actions: `permissions: contents: read` only
- [ ] GitHub Actions: `persist-credentials: false` on checkout
- [ ] All third-party actions pinned to commit SHAs
- [ ] No cloud credentials in CI
- [ ] CI runs all audit scripts (API routes, SQL, origins, logging, boundaries)
- [ ] CI runs `npm audit --audit-level=high`
- [ ] CI compiles Bicep templates
- [ ] CI parses PowerShell scripts
- [ ] Deploy script verifies SHA256 of archive
- [ ] Deploy script verifies CI run was successful + correct repo + correct commit
- [ ] Dependabot enabled for npm and GitHub Actions

#### Branch Protection (GitHub Team/Enterprise or public repo)
- [ ] PRs required into main
- [ ] Required status checks: "Required checks" must pass
- [ ] Required reviews (1-2 approvals)
- [ ] Stale approvals dismissed
- [ ] Force pushes blocked
- [ ] Branch deletion blocked
- [ ] Admins subject to same rules

### 20.2 Post-Launch Monitoring Checklist

- [ ] Application Insights connected and receiving data
- [ ] Log Analytics workspace receiving logs
- [ ] Action group created with email/SMS notifications
- [ ] Metric alerts connected to action group:
  - [ ] Front Door origin health < 90%
  - [ ] Front Door 5xx > 5%
  - [ ] App Service 5xx > 5 count
  - [ ] PostgreSQL failed connections > 5
  - [ ] Scheduled job failures
- [ ] Budget alert set to notify at 80% of monthly budget
- [ ] Regular review schedule:
  - Daily: Check alert dashboard
  - Weekly: Review Application Insights error rates
  - Monthly: Review costs, check for security advisory emails
  - Quarterly: Rotate secrets, review RBAC assignments, audit access logs

### 20.3 Incident Response Checklist

If you discover a security incident:

1. **Assess**: Determine what was exposed (credentials, data, access)
2. **Contain**: Disable compromised credentials, block suspicious IPs
3. **Rotate**: 
   - Rotate all potentially compromised secrets in Key Vault
   - Restart App Service to pick up new secrets
   - If database credentials compromised: change PostgreSQL passwords, update Key Vault
4. **Investigate**: Check Application Insights and Log Analytics for unauthorized access
5. **Notify**: Inform affected users if personal data was exposed
6. **Document**: Record the incident, timeline, and remediation steps
7. **Improve**: Update security controls to prevent recurrence
8. **Verify**: Run `verify-security.ps1` and `verify-recovery.ps1` to confirm everything is locked down

---

## Appendix A: Architecture Diagram

```
                            ┌─────────────────────────────────┐
                            │           INTERNET              │
                            └────────────┬────────────────────┘
                                         │
                            ┌────────────▼────────────────────┐
                            │   Azure Front Door (Standard)   │
                            │   - TLS 1.2+, managed cert      │
                            │   - Custom domain                │
                            │   - Health probes (/api/health)  │
                            │   - HTTPS redirect               │
                            └────────────┬────────────────────┘
                                         │ X-Azure-FDID header
                            ┌────────────▼────────────────────┐
                            │  VNet 10.40.0.0/16              │
                            │                                  │
                            │  ┌──────────────────────────┐   │
                            │  │ Subnet: app              │   │
                            │  │ 10.40.0.0/24             │   │
                            │  │                          │   │
                            │  │ ┌──────────────────────┐ │   │
                            │  │ │ App Service (Linux)  │ │   │
                            │  │ │ - Node 22            │ │   │
                            │  │ │ - IP deny all        │ │   │
                            │  │ │   except Front Door  │ │   │
                            │  │ │ - HTTPS only         │ │   │
                            │  │ │ - FTP disabled       │ │   │
                            │  │ │ - Managed identity   │ │   │
                            │  │ └──────────┬───────────┘ │   │
                            │  └────────────┼─────────────┘   │
                            │               │                  │
                            │  ┌────────────▼─────────────┐   │
                            │  │ Subnet: postgres         │   │
                            │  │ 10.40.1.0/24             │   │
                            │  │                          │   │
                            │  │ ┌──────────────────────┐ │   │
                            │  │ │ PostgreSQL Flexible  │ │   │
                            │  │ │ - v16, B1ms          │ │   │
                            │  │ │ - Public access: OFF │ │   │
                            │  │ │ - SSL verify-full    │ │   │
                            │  │ │ - 7-day backups      │ │   │
                            │  │ └──────────────────────┘ │   │
                            │  └──────────────────────────┘   │
                            │                                  │
                            │  ┌──────────────────────────┐   │
                            │  │ Subnet: private-endpoints│   │
                            │  │ 10.40.2.0/24             │   │
                            │  │                          │   │
                            │  │ ┌──────────────────────┐ │   │
                            │  │ │ Blob Storage (PE)    │ │   │
                            │  │ │ - Public access: OFF │ │   │
                            │  │ │ - TLS 1.2            │ │   │
                            │  │ │ - Soft delete 7d     │ │   │
                            │  │ └──────────────────────┘ │   │
                            │  │                          │   │
                            │  │ ┌──────────────────────┐ │   │
                            │  │ │ Key Vault (PE)       │ │   │
                            │  │ │ - Public access: OFF │ │   │
                            │  │ │ - RBAC enabled       │ │   │
                            │  │ │ - Purge protection   │ │   │
                            │  │ │ - Soft delete 90d    │ │   │
                            │  │ └──────────────────────┘ │   │
                            │  └──────────────────────────┘   │
                            └─────────────────────────────────┘

Monitoring:                              Scheduled Jobs:
  Application Insights ◄──── App          Logic Apps (Consumption)
  Log Analytics ◄──── All resources         ├─ daily-cleanup
  Metric Alerts → Action Group → Email      └─ hourly-process
```

---

## Appendix B: Environment Variables Reference

### Required in Production

| Variable | Source | Description |
|----------|--------|-------------|
| `NODE_ENV` | App Setting | `production` |
| `AUTH_SECRET` | Key Vault | JWT signing secret (≥32 chars) |
| `GLS_MFA_ENCRYPTION_KEY` | Key Vault | MFA seed encryption key (32 bytes, base64) |
| `DATABASE_URL` | Key Vault | PostgreSQL connection string (sslmode=verify-full) |
| `GLS_CLIENT_ID` | App Setting | Tenant UUID |
| `GLS_DATABASE_NAME` | App Setting | Expected database name |
| `GLS_DATABASE_ROLE` | App Setting | Expected runtime role name |
| `GLS_FRONT_DOOR_ID` | App Setting | Front Door profile ID (UUID) |
| `SITE_URL` | App Setting | Public HTTPS URL (no path/query) |
| `AZURE_STORAGE_CONNECTION_STRING` | Key Vault | Blob storage connection string |
| `AZURE_STORAGE_CONTAINER` | App Setting | Blob container name |
| `CRON_SECRET` | Key Vault | Bearer token for cron endpoints |
| `SCM_DO_BUILD_DURING_DEPLOYMENT` | App Setting | `false` (never rebuild on deploy) |

### Optional Provider Secrets

| Variable | Source | Description |
|----------|--------|-------------|
| `RESEND_API_KEY` | Key Vault | Email provider API key |
| `EMAIL_FROM` | App Setting | Sender email address |
| `STRIPE_SECRET_KEY` | Key Vault | Stripe payment API key |
| `STRIPE_WEBHOOK_SECRET` | Key Vault | Stripe webhook signing secret |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` | App Setting | App Insights connection |

### Blocked in Production

These env vars cause the app to refuse to start:
- `TUTOR_MOCK` — test-mode AI flag
- `ALLOW_BROWSER_DEMO` — demo mode flag
- `MIGRATION_DATABASE_URL` — must not be a permanent app setting
- `GLS_ALLOW_SCHEMA_MIGRATION` — prevents accidental migration in web process
- `ADMIN_EMAILS` — legacy bootstrap method, not allowed

---

## Appendix C: Script Reference

| Script | Purpose | Safety |
|--------|---------|--------|
| `provision-staging.ps1` | Create standalone Azure environment | What-if preview + typed confirmation |
| `provision-foundation.ps1` | Create shared multi-tenant foundation | What-if preview + typed confirmation |
| `provision-business.ps1` | Add business to shared foundation | What-if preview + typed confirmation |
| `deploy-staging.ps1` | Deploy verified CI artifact | SHA256 verification chain |
| `bootstrap-staging.ps1` | Run database migrations | Temporary access, auto-revoked |
| `create-admin-azure.ps1` | Create first admin user | Temporary access, auto-revoked |
| `configure-access.ps1` | Set up operator RBAC | Dry run default, typed confirmation |
| `migrate-secrets.ps1` | Store secrets in Key Vault | Temporary network access, auto-cleaned |
| `verify-security.ps1` | Verify security posture | Read-only |
| `verify-recovery.ps1` | Verify backup/recovery readiness | Read-only |
| `verify-isolation.ps1` | Verify multi-tenant isolation | Read-only |

All scripts: fail fast (`$ErrorActionPreference = "Stop"`), verify Azure CLI version, check subscription, clean up in `finally` blocks.
