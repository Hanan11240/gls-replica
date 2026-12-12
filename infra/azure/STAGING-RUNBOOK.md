# Staging Runbook — End-to-End Setup

This document walks through provisioning, deploying, and verifying a complete
staging environment from zero.

## Prerequisites

- Azure CLI >= 2.64.0 (`az --version`)
- GitHub CLI (`gh --version`, authenticated: `gh auth login`)
- PowerShell 7+ (`pwsh --version`)
- An Azure pay-as-you-go subscription
- A GitHub repository with the CI workflow passing

## Phase 1 — Infrastructure

### Option A: Standalone (single client, shares nothing)

```powershell
# 1. Create resource group
az group create --name rg-notes-staging --location australiaeast

# 2. Provision all resources
./provision-staging.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes `
    -Location australiaeast `
    -GitHubOrg <your-github-username> `
    -GitHubRepo gls-replica `
    -CustomDomain notes.example.com  # optional
```

### Option B: Shared foundation (multi-tenant)

```powershell
# 1. Create resource group
az group create --name rg-notes-shared --location australiaeast

# 2. Create shared foundation
./provision-foundation.ps1 `
    -ResourceGroup rg-notes-shared `
    -AppName notes `
    -Location australiaeast

# 3. Add first business
./provision-business.ps1 `
    -ResourceGroup rg-notes-shared `
    -AppName notes `
    -BusinessPrefix acme `
    -GitHubOrg <your-github-username> `
    -GitHubRepo gls-replica

# 4. Add second business (optional, for isolation testing)
./provision-business.ps1 `
    -ResourceGroup rg-notes-shared `
    -AppName notes `
    -BusinessPrefix beta `
    -GitHubOrg <your-github-username> `
    -GitHubRepo gls-replica
```

## Phase 2 — Deploy

```powershell
# 1. Push code with [release-evidence] marker to trigger artifact retention
git push origin main -m "[release-evidence] initial deployment"

# 2. Wait for CI to pass, then get the run ID and package SHA256
gh run list --repo <owner>/gls-replica --limit 5
# Note the Run ID, then check the logs for SHA256:
gh run view <run-id> --repo <owner>/gls-replica --log | Select-String "SHA256"

# 3. Deploy
./deploy-staging.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes `
    -RunId <run-id> `
    -CommitSha <40-char-sha> `
    -PackageSha256 <64-char-hash>

# 4. Bootstrap database
./bootstrap-staging.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes
```

## Phase 3 — Security & Access

```powershell
# 1. Configure operator access
./configure-access.ps1 `
    -ResourceGroup rg-notes-staging `
    -OperatorObjectIds @("<your-entra-object-id>")

# 2. Store any additional secrets
./migrate-secrets.ps1 `
    -KeyVaultName <kv-name> `
    -SecretNames @("some-api-key")

# 3. Verify security posture
./verify-security.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes

# 4. Verify recovery readiness
./verify-recovery.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes
```

## Phase 4 — Isolation (Multi-Tenant Only)

```powershell
./verify-isolation.ps1 `
    -ResourceGroup rg-notes-shared `
    -BusinessA acme `
    -BusinessB beta
```

## Phase 5 — Custom Domain

If using a custom domain with Front Door:

1. Add a CNAME record: `notes.example.com` → `fde-notes-<hash>.z01.azurefd.net`
2. Wait for DNS propagation (up to 1 hour)
3. Front Door will automatically provision a managed TLS certificate
4. Verify: `curl -I https://notes.example.com/api/health`

## Phase 6 — Monitoring

1. Create an Action Group in Azure Monitor
2. Re-run the Bicep deployment with `-actionGroupId <action-group-resource-id>`
3. Verify alerts fire by forcing a test failure

## Rollback

Deploy an earlier tested archive with the same `deploy-staging.ps1` script.
Never rebuild during an incident — promote the same bytes.

```powershell
./deploy-staging.ps1 `
    -ResourceGroup rg-notes-staging `
    -AppName notes `
    -RunId <earlier-run-id> `
    -CommitSha <earlier-commit> `
    -PackageSha256 <earlier-hash>
```

## Teardown

```powershell
# Remove everything (DESTRUCTIVE — no undo)
az group delete --name rg-notes-staging --yes
```
