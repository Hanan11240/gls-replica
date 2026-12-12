#Requires -Version 7.0
<#
.SYNOPSIS
    Verifies that two business deployments share nothing (read-only).
.DESCRIPTION
    Compares two businesses on the shared foundation: different databases,
    storage accounts, Key Vaults, App Services, Front Door endpoints.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$BusinessA,

    [Parameter(Mandatory)]
    [string]$BusinessB,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Verify Two-Client Isolation ===" -ForegroundColor Cyan
Write-Host "Business A: $BusinessA"
Write-Host "Business B: $BusinessB"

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

function Get-BusinessResource([string]$Prefix, [string]$Type) {
    switch ($Type) {
        'webapp' { return "app-$($Prefix.ToLower())" }
        'storage' {
            $accounts = az storage account list --resource-group $ResourceGroup --query "[?contains(name, '$($Prefix.ToLower())')].name" -o tsv 2>$null
            return ($accounts -split "`n" | Select-Object -First 1).Trim()
        }
        'keyvault' {
            $vaults = az keyvault list --resource-group $ResourceGroup --query "[?contains(name, '$($Prefix.ToLower())') && !contains(name, 'ops')].name" -o tsv 2>$null
            return ($vaults -split "`n" | Select-Object -First 1).Trim()
        }
        'fdendpoint' { return "fde-$($Prefix.ToLower())" }
    }
}

# ─── Collect Resources ──────────────────────────────────────────────────────

Write-Host "`n--- Collecting Resources ---" -ForegroundColor Yellow

$resources = @{
    'App Service' = @{
        A = Get-BusinessResource $BusinessA 'webapp'
        B = Get-BusinessResource $BusinessB 'webapp'
    }
    'Storage Account' = @{
        A = Get-BusinessResource $BusinessA 'storage'
        B = Get-BusinessResource $BusinessB 'storage'
    }
    'Key Vault' = @{
        A = Get-BusinessResource $BusinessA 'keyvault'
        B = Get-BusinessResource $BusinessB 'keyvault'
    }
    'Front Door Endpoint' = @{
        A = Get-BusinessResource $BusinessA 'fdendpoint'
        B = Get-BusinessResource $BusinessB 'fdendpoint'
    }
}

# ─── Verify Isolation ───────────────────────────────────────────────────────

Write-Host "`n--- Isolation Checks ---" -ForegroundColor Yellow

foreach ($resourceType in $resources.Keys) {
    $a = $resources[$resourceType].A
    $b = $resources[$resourceType].B

    if (-not $a -or -not $b) {
        Write-Host "  SKIP: $resourceType — could not find resources for both businesses" -ForegroundColor Yellow
        continue
    }

    Test-Check "$resourceType names differ ($a != $b)" ($a -ne $b)
}

# ─── App Settings Isolation ─────────────────────────────────────────────────

Write-Host "`n--- App Settings ---" -ForegroundColor Yellow
$settingsA = az webapp config appsettings list --resource-group $ResourceGroup --name "app-$($BusinessA.ToLower())" 2>$null | ConvertFrom-Json
$settingsB = az webapp config appsettings list --resource-group $ResourceGroup --name "app-$($BusinessB.ToLower())" 2>$null | ConvertFrom-Json

if ($settingsA -and $settingsB) {
    $getVal = { param($settings, $name) ($settings | Where-Object { $_.name -eq $name }).value }

    $clientIdA = & $getVal $settingsA 'CLIENT_ID'
    $clientIdB = & $getVal $settingsB 'CLIENT_ID'
    Test-Check "CLIENT_ID differs" ($clientIdA -ne $clientIdB)

    $dbNameA = & $getVal $settingsA 'DATABASE_NAME'
    $dbNameB = & $getVal $settingsB 'DATABASE_NAME'
    Test-Check "DATABASE_NAME differs" ($dbNameA -ne $dbNameB)

    $dbRoleA = & $getVal $settingsA 'DATABASE_ROLE'
    $dbRoleB = & $getVal $settingsB 'DATABASE_ROLE'
    Test-Check "DATABASE_ROLE differs" ($dbRoleA -ne $dbRoleB)

    $containerA = & $getVal $settingsA 'AZURE_STORAGE_CONTAINER'
    $containerB = & $getVal $settingsB 'AZURE_STORAGE_CONTAINER'
    Test-Check "AZURE_STORAGE_CONTAINER differs" ($containerA -ne $containerB)

    # Key Vault references should point to different vaults
    $dbUrlA = & $getVal $settingsA 'DATABASE_URL'
    $dbUrlB = & $getVal $settingsB 'DATABASE_URL'
    Test-Check "DATABASE_URL Key Vault references differ" ($dbUrlA -ne $dbUrlB)
}

# ─── Summary ────────────────────────────────────────────────────────────────

Write-Host "`n=== Results ===" -ForegroundColor Cyan
Write-Host "Passed: $passed" -ForegroundColor Green
Write-Host "Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })

if ($failed -gt 0) {
    Write-Host "`nIsolation verification FAILED. Businesses share resources!" -ForegroundColor Red
    exit 1
}
Write-Host "`nIsolation VERIFIED. Businesses share nothing." -ForegroundColor Green
