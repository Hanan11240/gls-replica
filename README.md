# GLS Replica

A production-grade Next.js application replicating the deployment, security, and infrastructure patterns of GLS-O (My24/7 Tutor). Uses a simple "Notes" domain to exercise every pattern.

## Architecture

```
Internet
    |
Azure Front Door (TLS 1.2+, managed cert, WAF)
    |  X-Azure-FDID header validated
    v
Azure App Service (Linux, Node 22, VNet-integrated)
    |  IP restrictions: DENY all except Front Door
    |
    +---> PostgreSQL Flexible Server (private subnet, SSL verify-full)
    +---> Azure Blob Storage (private endpoint, no public access)
    +---> Azure Key Vault (RBAC, purge-protected, private endpoint)
    +---> Application Insights + Log Analytics
```

## Security Patterns Implemented

- JWT auth with client-bound tokens (bcrypt passwords)
- Admin MFA (TOTP + AES-256-GCM sealed seeds + replay guard)
- Multi-tenant isolation (separate DB + storage + secrets per client)
- Rate limiting (per-email, per-IP)
- CSRF origin enforcement
- Security headers (CSP, HSTS, X-Frame-Options, nosniff)
- Acting-as (admin impersonation with re-validation)
- 5 CI audit scripts (API guards, origins, SQL, logging, boundaries)
- Hardening probes (source-level security verification)
- SHA256-verified deployment pipeline
- Temporary bootstrap access with automatic revocation

## Quick Start (Development)

```bash
# Prerequisites: Node 22+, PostgreSQL 16+
cp .env.example .env
# Edit .env with your local PostgreSQL credentials

npm install
npm run dev
```

## Testing

```bash
npm test              # Unit tests (vitest)
npm run typecheck     # TypeScript
npm run audit:all     # All 5 security audit scripts
node hardening/probes/run.cjs  # Hardening probes
```

## Deployment

See [docs/AZURE-DEPLOYMENT-GUIDE.md](docs/AZURE-DEPLOYMENT-GUIDE.md) for the complete Azure deployment guide.

Summary:
1. CI builds and verifies (GitHub Actions) — never deploys
2. Operator deploys with `deploy-staging.ps1` (SHA256-verified artifact)
3. Operator bootstraps database with `bootstrap-staging.ps1` (temporary access, auto-revoked)

## Infrastructure as Code

All Azure resources defined in Bicep:
- `infra/azure/staging-core.bicep` — Standalone deployment
- `infra/azure/shared-foundation.bicep` — Multi-tenant shared infrastructure
- `infra/azure/business.bicep` — Per-business resources

## CI/CD

- `.github/workflows/source-checks.yml` — Full CI pipeline (never deploys)
- `.github/dependabot.yml` — Weekly dependency updates
- `hardening/github-main-protection.example.json` — Branch protection rules
