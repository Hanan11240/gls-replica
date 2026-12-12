#Requires -Version 7.0
<#
.SYNOPSIS
    Provisions a standalone staging environment using staging-core.bicep.
.DESCRIPTION
    Creates all Azure resources for a single-client deployment: VNet, PostgreSQL,
    App Service, Front Door, Blob Storage, Key Vault, monitoring, and scheduled jobs.
    Generates cryptographic secrets locally and stores them in Key Vault.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$AppName,

    [Parameter(Mandatory)]
    [string]$Location,

    [string]$CustomDomain = '',

    [Parameter(Mandatory)]
    [string]$GitHubOrg,

    [Parameter(Mandatory)]
    [string]$GitHubRepo,

    [string]$GitHubEnvironment = 'staging',

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

# ─── Preflight ──────────────────────────────────────────────────────────────────

Write-Host "`n=== Provision Staging Environment ===" -ForegroundColor Cyan

# Azure CLI version check
$azVersion = (az version 2>$null | ConvertFrom-Json).'azure-cli'
if (-not $azVersion) { throw "Azure CLI not found. Install from https://aka.ms/installazurecli" }
$minVersion = [version]"2.64.0"
if ([version]$azVersion -lt $minVersion) { throw "Azure CLI $azVersion is too old. Need >= $minVersion" }
Write-Host "Azure CLI: $azVersion" -ForegroundColor Green

# Subscription verification
if ($SubscriptionId) {
    az account set --subscription $SubscriptionId 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Failed to set subscription $SubscriptionId" }
}
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in to Azure CLI. Run: az login" }
Write-Host "Subscription: $($currentSub.name) ($($currentSub.id))" -ForegroundColor Yellow
Write-Host "Tenant:       $($currentSub.tenantId)" -ForegroundColor Yellow

# ─── Generate Secrets ───────────────────────────────────────────────────────────

function New-CryptoSecret([int]$Bytes = 32) {
    $buf = [byte[]]::new($Bytes)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($buf)
    return [Convert]::ToBase64String($buf)
}

function New-CryptoPassword([int]$Length = 40) {
    $buf = [byte[]]::new($Length)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($buf)
    return ($buf | ForEach-Object { [char](33 + ($_ % 94)) }) -join ''
}

$adminPassword    = New-CryptoPassword 40
$runtimePassword  = New-CryptoPassword 40
$authSecret       = New-CryptoSecret 48
$mfaEncryptionKey = New-CryptoSecret 32
$cronSecret       = New-CryptoSecret 32

Write-Host "`nSecrets generated locally (never displayed)." -ForegroundColor Green

# ─── What-If Preview ────────────────────────────────────────────────────────────

Write-Host "`nRunning what-if preview..." -ForegroundColor Cyan

$bicepPath = Join-Path $PSScriptRoot "staging-core.bicep"
if (-not (Test-Path $bicepPath)) { throw "Cannot find $bicepPath" }

az deployment group what-if `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters appName=$AppName `
                 location=$Location `
                 customDomain=$CustomDomain `
                 githubOrg=$GitHubOrg `
                 githubRepo=$GitHubRepo `
                 githubEnvironment=$GitHubEnvironment `
                 adminPassword=$adminPassword `
                 runtimePassword=$runtimePassword `
                 authSecret=$authSecret `
                 mfaEncryptionKey=$mfaEncryptionKey `
                 cronSecret=$cronSecret

if ($LASTEXITCODE -ne 0) { throw "What-if preview failed" }

# ─── Confirmation ───────────────────────────────────────────────────────────────

Write-Host "`n╔══════════════════════════════════════════════════════════════╗" -ForegroundColor Red
Write-Host "║  This will CREATE Azure resources that cost money.          ║" -ForegroundColor Red
Write-Host "║  Resource Group: $($ResourceGroup.PadRight(37))║" -ForegroundColor Red
Write-Host "║  App Name:       $($AppName.PadRight(37))║" -ForegroundColor Red
Write-Host "║  Location:       $($Location.PadRight(37))║" -ForegroundColor Red
Write-Host "╚══════════════════════════════════════════════════════════════╝" -ForegroundColor Red

$confirm = Read-Host "`nType CREATE STAGING to proceed"
if ($confirm -ne "CREATE STAGING") {
    Write-Host "Aborted." -ForegroundColor Yellow
    exit 0
}

# ─── Deploy ─────────────────────────────────────────────────────────────────────

Write-Host "`nDeploying infrastructure..." -ForegroundColor Cyan

$deployOutput = az deployment group create `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters appName=$AppName `
                 location=$Location `
                 customDomain=$CustomDomain `
                 githubOrg=$GitHubOrg `
                 githubRepo=$GitHubRepo `
                 githubEnvironment=$GitHubEnvironment `
                 adminPassword=$adminPassword `
                 runtimePassword=$runtimePassword `
                 authSecret=$authSecret `
                 mfaEncryptionKey=$mfaEncryptionKey `
                 cronSecret=$cronSecret `
    --name "provision-staging-$(Get-Date -Format 'yyyyMMdd-HHmmss')" `
    2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host "Deployment failed:" -ForegroundColor Red
    Write-Host $deployOutput
    throw "Bicep deployment failed"
}

$outputs = ($deployOutput | ConvertFrom-Json).properties.outputs

Write-Host "`n=== Deployment Successful ===" -ForegroundColor Green
Write-Host "Web App:         $($outputs.webAppName.value)"
Write-Host "Front Door:      https://$($outputs.frontDoorEndpoint.value)"
Write-Host "Key Vault:       $($outputs.keyVaultName.value)"
Write-Host "Storage:         $($outputs.storageAccountName.value)"
Write-Host "PostgreSQL:      $($outputs.pgServerFqdn.value)"
Write-Host "Database:        $($outputs.pgDatabaseName.value)"
Write-Host "Client ID:       $($outputs.clientId.value)"
Write-Host "Deploy Identity: $($outputs.deployIdentityClientId.value)"
Write-Host ""
Write-Host "Next steps:" -ForegroundColor Cyan
Write-Host "  1. Deploy your app:       ./deploy-staging.ps1 -ResourceGroup $ResourceGroup -RunId <id> -CommitSha <sha> -PackageSha256 <hash>"
Write-Host "  2. Bootstrap database:    ./bootstrap-staging.ps1 -ResourceGroup $ResourceGroup -AppName $AppName"
Write-Host "  3. Configure access:      ./configure-access.ps1 -ResourceGroup $ResourceGroup"
Write-Host "  4. Verify security:       ./verify-security.ps1 -ResourceGroup $ResourceGroup -AppName $AppName"
