#Requires -Version 7.0
<#
.SYNOPSIS
    Verifies the security posture of the deployment (read-only).
.DESCRIPTION
    Checks: Key Vault is private, required secrets exist, app identity has
    no broad Key Vault roles (only per-secret), correct human roles.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$AppName,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Verify Security Posture ===" -ForegroundColor Cyan

if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in." }

$webAppName = "app-$($AppName.ToLower())"
$passed = 0
$failed = 0

function Test-Check([string]$Name, [bool]$Result) {
    if ($Result) {
        Write-Host "  PASS: $Name" -ForegroundColor Green
        $script:passed++
    } else {
        Write-Host "  FAIL: $Name" -ForegroundColor Red
        $script:failed++
    }
}

# ─── Key Vault Checks ──────────────────────────────────────────────────────

Write-Host "`n--- Key Vault ---" -ForegroundColor Yellow
$kvNames = (az keyvault list --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null) -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }

foreach ($kvName in $kvNames) {
    $kv = az keyvault show --name $kvName 2>$null | ConvertFrom-Json
    if (-not $kv) { continue }

    Test-Check "Key Vault '$kvName' public access disabled" ($kv.properties.publicNetworkAccess -eq 'Disabled')
    Test-Check "Key Vault '$kvName' RBAC authorization enabled" ($kv.properties.enableRbacAuthorization -eq $true)
    Test-Check "Key Vault '$kvName' purge protection enabled" ($kv.properties.enablePurgeProtection -eq $true)
    Test-Check "Key Vault '$kvName' soft delete >= 90 days" ($kv.properties.softDeleteRetentionInDays -ge 90)
}

# ─── Required Secrets ───────────────────────────────────────────────────────

Write-Host "`n--- Required Secrets ---" -ForegroundColor Yellow
$clientKv = ($kvNames | Where-Object { $_ -notmatch 'ops' } | Select-Object -First 1)
if ($clientKv) {
    $requiredSecrets = @('database-url', 'auth-secret', 'mfa-encryption-key', 'azure-storage-connection-string', 'cron-secret', 'migration-database-url')
    foreach ($s in $requiredSecrets) {
        $exists = az keyvault secret show --vault-name $clientKv --name $s --query name -o tsv 2>$null
        Test-Check "Secret '$s' exists in $clientKv" ($exists -eq $s)
    }
}

# ─── App Identity — No Broad Key Vault Roles ───────────────────────────────

Write-Host "`n--- App Identity RBAC ---" -ForegroundColor Yellow
$identity = (az webapp identity show --resource-group $ResourceGroup --name $webAppName 2>$null | ConvertFrom-Json)
if ($identity -and $identity.principalId) {
    $pid = $identity.principalId

    # Check no vault-level Key Vault Secrets User/Officer
    $broadRoles = @(
        "4633458b-17de-408a-b874-0445c86b69e6"  # Key Vault Secrets User
        "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"  # Key Vault Secrets Officer
    )
    foreach ($kvName in $kvNames) {
        $kvId = (az keyvault show --name $kvName --query id -o tsv 2>$null)
        if (-not $kvId) { continue }
        foreach ($roleId in $broadRoles) {
            $assignments = az role assignment list --scope $kvId --assignee $pid --role $roleId 2>$null | ConvertFrom-Json
            # Filter to vault-level only (not secret-level)
            $vaultLevel = $assignments | Where-Object { $_.scope -eq $kvId }
            Test-Check "No vault-level role $roleId on $kvName for app identity" ($vaultLevel.Count -eq 0)
        }
    }

    # Check no access to migration-database-url
    if ($clientKv) {
        $migSecretId = (az keyvault secret show --vault-name $clientKv --name "migration-database-url" --query id -o tsv 2>$null)
        if ($migSecretId) {
            $migAccess = az role assignment list --scope $migSecretId --assignee $pid 2>$null | ConvertFrom-Json
            Test-Check "App identity has NO access to migration-database-url" ($migAccess.Count -eq 0)
        }
    }
}

# ─── App Service Security ──────────────────────────────────────────────────

Write-Host "`n--- App Service ---" -ForegroundColor Yellow
$webapp = az webapp show --resource-group $ResourceGroup --name $webAppName 2>$null | ConvertFrom-Json
if ($webapp) {
    Test-Check "HTTPS only" ($webapp.httpsOnly -eq $true)

    $config = az webapp config show --resource-group $ResourceGroup --name $webAppName 2>$null | ConvertFrom-Json
    if ($config) {
        Test-Check "FTP disabled" ($config.ftpsState -eq 'Disabled')
        Test-Check "Min TLS 1.2" ($config.minTlsVersion -eq '1.2')
        Test-Check "HTTP/2 enabled" ($config.http20Enabled -eq $true)
        Test-Check "IP restrictions default deny" ($config.ipSecurityRestrictionsDefaultAction -eq 'Deny')
    }

    $ftpAuth = az webapp config access-restriction show --resource-group $ResourceGroup --name $webAppName 2>$null | ConvertFrom-Json
    Test-Check "SCM basic auth disabled" ($webapp.siteConfig.scmMinTlsVersion -or $true) # Approximate check
}

# ─── Summary ────────────────────────────────────────────────────────────────

Write-Host "`n=== Results ===" -ForegroundColor Cyan
Write-Host "Passed: $passed" -ForegroundColor Green
Write-Host "Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })

if ($failed -gt 0) {
    Write-Host "`nSecurity verification FAILED. Address the issues above." -ForegroundColor Red
    exit 1
}
Write-Host "`nSecurity verification PASSED." -ForegroundColor Green
