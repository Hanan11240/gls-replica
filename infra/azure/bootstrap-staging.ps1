#Requires -Version 7.0
<#
.SYNOPSIS
    Runs database migrations with temporary Key Vault access, then revokes.
.DESCRIPTION
    Grants the App Service identity temporary access to the migration-database-url
    secret, runs migrations via the app's /api/readiness endpoint, then revokes
    access in a finally block. Verifies access was actually removed.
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
$tempAssignment = $null

try {
    Write-Host "`n=== Bootstrap Database ===" -ForegroundColor Cyan

    if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
    $currentSub = (az account show 2>$null | ConvertFrom-Json)
    if (-not $currentSub) { throw "Not signed in to Azure CLI." }
    Write-Host "Subscription: $($currentSub.name)" -ForegroundColor Yellow

    $webAppName = "app-$($AppName.ToLower())"

    # Get web app managed identity
    $identity = (az webapp identity show --resource-group $ResourceGroup --name $webAppName 2>$null | ConvertFrom-Json)
    if (-not $identity -or -not $identity.principalId) {
        throw "App Service '$webAppName' has no managed identity"
    }
    $principalId = $identity.principalId
    Write-Host "App identity: $principalId" -ForegroundColor Yellow

    # Find Key Vault
    $kvList = az keyvault list --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null
    $kvName = ($kvList -split "`n" | Where-Object { $_ -notmatch 'ops' } | Select-Object -First 1).Trim()
    if (-not $kvName) { throw "No Key Vault found in $ResourceGroup" }
    Write-Host "Key Vault: $kvName" -ForegroundColor Yellow

    # Get migration-database-url secret resource ID
    $migrationSecretId = (az keyvault secret show --vault-name $kvName --name "migration-database-url" --query id -o tsv 2>$null)
    if (-not $migrationSecretId) { throw "Secret 'migration-database-url' not found in $kvName" }

    # Check if access already exists (refuse if so)
    $kvSecretsUserRole = "4633458b-17de-408a-b874-0445c86b69e6"
    $existing = az role assignment list --scope $migrationSecretId --assignee $principalId --role $kvSecretsUserRole 2>$null | ConvertFrom-Json
    if ($existing -and $existing.Count -gt 0) {
        throw "App identity ALREADY has access to migration-database-url. This should be temporary only. Revoke it first."
    }

    # Grant temporary access
    Write-Host "`nGranting temporary Key Vault Secrets User access..." -ForegroundColor Cyan
    $tempAssignment = az role assignment create `
        --scope $migrationSecretId `
        --assignee $principalId `
        --role $kvSecretsUserRole `
        --description "Temporary bootstrap access — will be revoked" `
        2>$null | ConvertFrom-Json

    if (-not $tempAssignment) { throw "Failed to create role assignment" }
    Write-Host "Temporary access granted. Assignment: $($tempAssignment.id)" -ForegroundColor Yellow

    # Wait for RBAC propagation
    Write-Host "Waiting for RBAC propagation (30s)..." -ForegroundColor Gray
    Start-Sleep -Seconds 30

    # Restart app to pick up new secret access
    Write-Host "Restarting app to pick up migration secret..." -ForegroundColor Cyan
    az webapp restart --resource-group $ResourceGroup --name $webAppName 2>$null

    # Poll /api/readiness
    $latestDeploy = az deployment group list --resource-group $ResourceGroup `
        --query "[?starts_with(name, 'provision-')].name | [-1:]" -o tsv 2>$null
    $outputs = $null
    if ($latestDeploy) {
        $outputs = (az deployment group show --resource-group $ResourceGroup --name $latestDeploy 2>$null | ConvertFrom-Json).properties.outputs
    }

    $readinessUrl = if ($outputs -and $outputs.frontDoorEndpoint) {
        "https://$($outputs.frontDoorEndpoint.value)/api/readiness"
    } else {
        $appHost = (az webapp show --resource-group $ResourceGroup --name $webAppName --query defaultHostName -o tsv 2>$null)
        "https://$appHost/api/readiness"
    }

    Write-Host "Polling $readinessUrl..." -ForegroundColor Cyan
    $maxAttempts = 36  # 3 minutes at 5s intervals
    $ready = $false

    for ($i = 1; $i -le $maxAttempts; $i++) {
        Start-Sleep -Seconds 5
        try {
            $resp = Invoke-RestMethod -Uri $readinessUrl -TimeoutSec 10 -ErrorAction SilentlyContinue
            if ($resp.ready -eq $true) {
                $ready = $true
                break
            }
            Write-Host "  Attempt $i/$maxAttempts — ready=$($resp.ready)" -ForegroundColor Gray
        } catch {
            Write-Host "  Attempt $i/$maxAttempts — not responding" -ForegroundColor Gray
        }
    }

    if (-not $ready) {
        Write-Host "WARNING: Readiness not confirmed after $maxAttempts attempts." -ForegroundColor Yellow
    } else {
        Write-Host "Database bootstrap complete." -ForegroundColor Green
    }

} finally {
    # ALWAYS revoke temporary access
    if ($tempAssignment) {
        Write-Host "`nRevoking temporary access..." -ForegroundColor Cyan
        az role assignment delete --ids $tempAssignment.id 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Temporary access revoked." -ForegroundColor Green
        } else {
            Write-Host "WARNING: Failed to revoke access. Manual cleanup needed!" -ForegroundColor Red
            Write-Host "  az role assignment delete --ids $($tempAssignment.id)" -ForegroundColor Red
        }

        # Verify revocation
        Start-Sleep -Seconds 5
        $remaining = az role assignment list --scope $migrationSecretId --assignee $principalId --role $kvSecretsUserRole 2>$null | ConvertFrom-Json
        if ($remaining -and $remaining.Count -gt 0) {
            Write-Host "CRITICAL: Access was NOT revoked. Manual intervention required!" -ForegroundColor Red
        } else {
            Write-Host "Verified: no access to migration-database-url." -ForegroundColor Green
        }
    }
}
