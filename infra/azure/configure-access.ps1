#Requires -Version 7.0
<#
.SYNOPSIS
    Assigns Azure RBAC roles to named operators (least privilege).
.DESCRIPTION
    Dry run by default. Type "APPLY ACCESS" to apply the assignments.
    Assigns: Contributor on resource group + Key Vault Secrets Officer on Key Vault.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string[]]$OperatorObjectIds,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Configure Operational Access ===" -ForegroundColor Cyan

if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in." }
Write-Host "Subscription: $($currentSub.name)" -ForegroundColor Yellow

# Find Key Vault(s)
$kvNames = az keyvault list --resource-group $ResourceGroup --query "[].name" -o tsv 2>$null
if (-not $kvNames) { throw "No Key Vaults found in $ResourceGroup" }

$rgScope = "/subscriptions/$($currentSub.id)/resourceGroups/$ResourceGroup"
$contributorRole = "b24988ac-6180-42a0-ab88-20f7382dd24c"
$kvSecretsOfficerRole = "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"

# Dry run: show what would be assigned
Write-Host "`n--- Planned Assignments ---" -ForegroundColor Yellow
foreach ($opId in $OperatorObjectIds) {
    Write-Host "  Operator: $opId"
    Write-Host "    + Contributor on $ResourceGroup"
    foreach ($kv in ($kvNames -split "`n")) {
        $kv = $kv.Trim()
        if ($kv) { Write-Host "    + Key Vault Secrets Officer on $kv" }
    }
}

$confirm = Read-Host "`nType APPLY ACCESS to proceed (or anything else to abort)"
if ($confirm -ne "APPLY ACCESS") {
    Write-Host "Dry run only. No changes made." -ForegroundColor Yellow
    exit 0
}

# Apply
foreach ($opId in $OperatorObjectIds) {
    Write-Host "`nAssigning roles for $opId..." -ForegroundColor Cyan

    # Contributor on resource group
    az role assignment create --scope $rgScope --assignee-object-id $opId --role $contributorRole --assignee-principal-type User 2>$null | Out-Null
    Write-Host "  Contributor on $ResourceGroup" -ForegroundColor Green

    # Key Vault Secrets Officer on each vault
    foreach ($kv in ($kvNames -split "`n")) {
        $kv = $kv.Trim()
        if (-not $kv) { continue }
        $kvId = (az keyvault show --name $kv --query id -o tsv 2>$null)
        if ($kvId) {
            az role assignment create --scope $kvId --assignee-object-id $opId --role $kvSecretsOfficerRole --assignee-principal-type User 2>$null | Out-Null
            Write-Host "  Key Vault Secrets Officer on $kv" -ForegroundColor Green
        }
    }
}

# Verify
Write-Host "`nVerifying assignments..." -ForegroundColor Cyan
foreach ($opId in $OperatorObjectIds) {
    $assignments = az role assignment list --assignee $opId --resource-group $ResourceGroup 2>$null | ConvertFrom-Json
    Write-Host "  $opId has $($assignments.Count) role(s) in $ResourceGroup" -ForegroundColor Green
}

Write-Host "`n=== Access Configured ===" -ForegroundColor Green
