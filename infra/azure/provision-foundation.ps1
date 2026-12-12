#Requires -Version 7.0
<#
.SYNOPSIS
    Creates the shared multi-tenant foundation using shared-foundation.bicep.
.DESCRIPTION
    Provisions: VNet, shared PostgreSQL server, shared App Service Plan,
    shared Front Door profile, Ops Key Vault, Log Analytics, Private DNS zones.
    Individual businesses are added via provision-business.ps1.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$AppName,

    [Parameter(Mandatory)]
    [string]$Location,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Provision Shared Foundation ===" -ForegroundColor Cyan

# Azure CLI check
$azVersion = (az version 2>$null | ConvertFrom-Json).'azure-cli'
if (-not $azVersion) { throw "Azure CLI not found." }
if ([version]$azVersion -lt [version]"2.64.0") { throw "Azure CLI too old. Need >= 2.64.0" }
Write-Host "Azure CLI: $azVersion" -ForegroundColor Green

if ($SubscriptionId) {
    az account set --subscription $SubscriptionId 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Failed to set subscription" }
}
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in. Run: az login" }
Write-Host "Subscription: $($currentSub.name) ($($currentSub.id))" -ForegroundColor Yellow

# Generate PostgreSQL admin password
$buf = [byte[]]::new(40)
[System.Security.Cryptography.RandomNumberGenerator]::Fill($buf)
$pgAdminPassword = ($buf | ForEach-Object { [char](33 + ($_ % 94)) }) -join ''
Write-Host "PostgreSQL admin password generated locally." -ForegroundColor Green

$bicepPath = Join-Path $PSScriptRoot "shared-foundation.bicep"
if (-not (Test-Path $bicepPath)) { throw "Cannot find $bicepPath" }

# What-if preview
Write-Host "`nRunning what-if preview..." -ForegroundColor Cyan
az deployment group what-if `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters appName=$AppName location=$Location pgAdminPassword=$pgAdminPassword

if ($LASTEXITCODE -ne 0) { throw "What-if failed" }

# Confirmation
Write-Host "`n╔══════════════════════════════════════════════════════════════╗" -ForegroundColor Red
Write-Host "║  This will CREATE shared foundation resources.              ║" -ForegroundColor Red
Write-Host "║  Resource Group: $($ResourceGroup.PadRight(37))║" -ForegroundColor Red
Write-Host "╚══════════════════════════════════════════════════════════════╝" -ForegroundColor Red

$confirm = Read-Host "`nType CREATE SHARED FOUNDATION to proceed"
if ($confirm -ne "CREATE SHARED FOUNDATION") {
    Write-Host "Aborted." -ForegroundColor Yellow
    exit 0
}

# Deploy
Write-Host "`nDeploying shared foundation..." -ForegroundColor Cyan
$deployOutput = az deployment group create `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters appName=$AppName location=$Location pgAdminPassword=$pgAdminPassword `
    --name "provision-foundation-$(Get-Date -Format 'yyyyMMdd-HHmmss')" `
    2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host $deployOutput -ForegroundColor Red
    throw "Deployment failed"
}

$outputs = ($deployOutput | ConvertFrom-Json).properties.outputs

Write-Host "`n=== Foundation Deployed ===" -ForegroundColor Green
Write-Host "VNet:          $($outputs.vnetId.value)"
Write-Host "PostgreSQL:    $($outputs.pgServerFqdn.value)"
Write-Host "App Plan:      $($outputs.planId.value)"
Write-Host "Front Door:    $($outputs.fdProfileName.value) (ID: $($outputs.frontDoorId.value))"
Write-Host "Ops Key Vault: $($outputs.opsKeyVaultName.value)"
Write-Host ""
Write-Host "Next: Add a business with provision-business.ps1" -ForegroundColor Cyan
