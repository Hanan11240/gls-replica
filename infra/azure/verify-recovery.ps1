#Requires -Version 7.0
<#
.SYNOPSIS
    Verifies recovery readiness of the deployment (read-only).
.DESCRIPTION
    Checks: PostgreSQL backup retention, blob soft delete, Key Vault purge
    protection, metric alerts exist, Front Door is healthy.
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

Write-Host "`n=== Verify Recovery Readiness ===" -ForegroundColor Cyan

if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in." }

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

# ─── PostgreSQL Backup ──────────────────────────────────────────────────────

Write-Host "`n--- PostgreSQL ---" -ForegroundColor Yellow
$pgServers = az postgres flexible-server list --resource-group $ResourceGroup 2>$null | ConvertFrom-Json
foreach ($pg in $pgServers) {
    Test-Check "PostgreSQL '$($pg.name)' backup retention >= 7 days" ($pg.backup.backupRetentionDays -ge 7)
    Test-Check "PostgreSQL '$($pg.name)' public access disabled" ($pg.network.publicNetworkAccess -eq 'Disabled')
}

# ─── Blob Storage ───────────────────────────────────────────────────────────

Write-Host "`n--- Blob Storage ---" -ForegroundColor Yellow
$storageAccounts = az storage account list --resource-group $ResourceGroup 2>$null | ConvertFrom-Json
foreach ($sa in $storageAccounts) {
    $blobProps = az storage account blob-service-properties show --account-name $sa.name 2>$null | ConvertFrom-Json
    if ($blobProps) {
        Test-Check "Storage '$($sa.name)' blob delete retention >= 7 days" ($blobProps.deleteRetentionPolicy.enabled -and $blobProps.deleteRetentionPolicy.days -ge 7)
        Test-Check "Storage '$($sa.name)' container delete retention >= 7 days" ($blobProps.containerDeleteRetentionPolicy.enabled -and $blobProps.containerDeleteRetentionPolicy.days -ge 7)
    }
    Test-Check "Storage '$($sa.name)' public access disabled" ($sa.publicNetworkAccess -eq 'Disabled')
    Test-Check "Storage '$($sa.name)' TLS 1.2" ($sa.minimumTlsVersion -eq 'TLS1_2')
}

# ─── Key Vault ──────────────────────────────────────────────────────────────

Write-Host "`n--- Key Vault ---" -ForegroundColor Yellow
$kvNames = (az keyvault list --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null) -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
foreach ($kvName in $kvNames) {
    $kv = az keyvault show --name $kvName 2>$null | ConvertFrom-Json
    Test-Check "Key Vault '$kvName' purge protection" ($kv.properties.enablePurgeProtection -eq $true)
    Test-Check "Key Vault '$kvName' soft delete >= 90 days" ($kv.properties.softDeleteRetentionInDays -ge 90)
    Test-Check "Key Vault '$kvName' public access disabled" ($kv.properties.publicNetworkAccess -eq 'Disabled')
}

# ─── Metric Alerts ──────────────────────────────────────────────────────────

Write-Host "`n--- Metric Alerts ---" -ForegroundColor Yellow
$alerts = az monitor metrics alert list --resource-group $ResourceGroup 2>$null | ConvertFrom-Json
$alertCount = if ($alerts) { $alerts.Count } else { 0 }
Test-Check "At least 4 metric alerts configured" ($alertCount -ge 4)
if ($alerts) {
    foreach ($a in $alerts) {
        Write-Host "    Alert: $($a.name) (severity $($a.severity))" -ForegroundColor Gray
    }
}

# ─── Front Door Health ──────────────────────────────────────────────────────

Write-Host "`n--- Front Door ---" -ForegroundColor Yellow
$fdProfiles = az afd profile list --resource-group $ResourceGroup 2>$null | ConvertFrom-Json
foreach ($fd in $fdProfiles) {
    $endpoints = az afd endpoint list --resource-group $ResourceGroup --profile-name $fd.name 2>$null | ConvertFrom-Json
    foreach ($ep in $endpoints) {
        Test-Check "Front Door endpoint '$($ep.name)' enabled" ($ep.enabledState -eq 'Enabled')
        $healthUrl = "https://$($ep.hostName)/api/health"
        try {
            $resp = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 10 -ErrorAction SilentlyContinue
            Test-Check "Health check at $healthUrl responds" ($resp.status -eq 'alive')
        } catch {
            Test-Check "Health check at $healthUrl responds" $false
        }
    }
}

# ─── Summary ────────────────────────────────────────────────────────────────

Write-Host "`n=== Results ===" -ForegroundColor Cyan
Write-Host "Passed: $passed" -ForegroundColor Green
Write-Host "Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })

if ($failed -gt 0) {
    Write-Host "`nRecovery readiness check FAILED." -ForegroundColor Red
    exit 1
}
Write-Host "`nRecovery readiness VERIFIED." -ForegroundColor Green
