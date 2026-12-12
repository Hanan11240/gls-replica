# Security Policy

## Supported Versions

| Version | Supported |
|---------|-----------|
| main    | Yes       |

## Reporting Vulnerabilities

Report security vulnerabilities privately by emailing the repository owner.
Do NOT open a public issue for security vulnerabilities.

Include:
- Description of the vulnerability
- Steps to reproduce
- Impact assessment
- Suggested fix (if any)

Response time: within 48 hours.

## Security Architecture

### Defense in Depth — 4 Independent Layers

1. **Azure Front Door ingress**: Only traffic with correct Front Door ID accepted. Direct origin access returns 403.
2. **Middleware (proxy)**: CSRF origin check, session presence, admin path enforcement, MFA proof, security headers.
3. **Route handler (`requireUser`)**: Re-reads account from database every call, checks active state, session version, role.
4. **SQL scoping**: Every query parameterized and scoped to authenticated user (`WHERE user_id = $1`).

### Authentication

- Passwords: bcrypt (cost 12)
- Sessions: JWT (HS256) in HttpOnly, SameSite=Lax, Secure cookies
- Client-bound: JWT audience = `gls:<CLIENT_ID>`
- Rate limiting: 5 per email, 20 per IP, 15-minute lockout
- MFA: TOTP with AES-256-GCM sealed seeds, replay guard, lockout

### Infrastructure

- All backend services (PostgreSQL, Blob Storage, Key Vault) on private endpoints
- App Service accepts only Azure Front Door traffic
- Key Vault uses per-secret RBAC (no broad access)
- Migration credentials never available to runtime

## Credential Exposure Response

If a secret is exposed:

1. **Identify** which secret was exposed and its scope.
2. **Revoke** the exposed secret immediately in Azure Key Vault.
3. **Generate** a new secret value with cryptographic randomness.
4. **Store** the new secret in Key Vault.
5. **Restart** the App Service to pick up the new value.
6. **Verify** the application functions correctly with the new secret.
7. **Audit** logs for unauthorized access during the exposure window.
8. **Document** the incident: what happened, when, impact, and prevention measures.

For AUTH_SECRET rotation: all users will be signed out (session tokens invalidated).
For MFA_ENCRYPTION_KEY rotation: all MFA enrollments must be re-registered.
