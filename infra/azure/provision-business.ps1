#Requires -Version 7.0
<#
.SYNOPSIS
    Adds one business to the shared foundation using business.bicep.
.DESCRIPTION
    Creates per-business resources: database, App Service, Blob Storage,
    Key Vault, Front Door endpoint, Application Insights, Logic Apps, alerts.
    Use -RotateSecrets to regenerate auth/MFA/DB secrets (signs everyone out).
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$AppName,

    [Parameter(Mandatory)]
    [string]$BusinessPrefix,

    [string]$CustomDomain = '',

    [string]$GitHubOrg = '',
    [string]$GitHubRepo = '',
    [string]$GitHubEnvironment = 'staging',

    [switch]$RotateSecrets,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Provision Business: $BusinessPrefix ===" -ForegroundColor Cyan

# Azure CLI check
$azVersion = (az version 2>$null | ConvertFrom-Json).'azure-cli'
if (-not $azVersion) { throw "Azure CLI not found." }
if ([version]$azVersion -lt [version]"2.64.0") { throw "Azure CLI too old." }

if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
$currentSub = (az account show 2>$null | ConvertFrom-Json)
if (-not $currentSub) { throw "Not signed in. Run: az login" }
Write-Host "Subscription: $($currentSub.name)" -ForegroundColor Yellow

# Get foundation outputs
$foundationDeploy = az deployment group list --resource-group $ResourceGroup --query "[?starts_with(name, 'provision-foundation')].name | [-1:]" -o tsv 2>$null
if (-not $foundationDeploy) { throw "No foundation deployment found in $ResourceGroup. Run provision-foundation.ps1 first." }

$fOutputs = (az deployment group show --resource-group $ResourceGroup --name $foundationDeploy 2>$null | ConvertFrom-Json).properties.outputs
if (-not $fOutputs) { throw "Cannot read foundation outputs" }

# Generate secrets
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

$runtimePassword  = New-CryptoPassword 40
$authSecret       = New-CryptoSecret 48
$mfaEncryptionKey = New-CryptoSecret 32
$cronSecret       = New-CryptoSecret 32

$keepExisting = -not $RotateSecrets
if ($RotateSecrets) {
    Write-Host "WARNING: -RotateSecrets will regenerate all secrets. Existing sessions will be invalidated." -ForegroundColor Yellow
}

$bicepPath = Join-Path $PSScriptRoot "business.bicep"
if (-not (Test-Path $bicepPath)) { throw "Cannot find $bicepPath" }

# What-if
Write-Host "`nRunning what-if preview..." -ForegroundColor Cyan
az deployment group what-if `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters businessPrefix=$BusinessPrefix `
                 appName=$AppName `
                 planId=$($fOutputs.planId.value) `
                 appSubnetId=$($fOutputs.appSubnetId.value) `
                 privateEndpointSubnetId=$($fOutputs.privateEndpointSubnetId.value) `
                 pgServerName=$($fOutputs.pgServerName.value) `
                 fdProfileName=$($fOutputs.fdProfileName.value) `
                 frontDoorId=$($fOutputs.frontDoorId.value) `
                 logWorkspaceId=$($fOutputs.logWorkspaceId.value) `
                 dnsBlobId=$($fOutputs.dnsBlobId.value) `
                 dnsVaultId=$($fOutputs.dnsVaultId.value) `
                 customDomain=$CustomDomain `
                 runtimePassword=$runtimePassword `
                 authSecret=$authSecret `
                 mfaEncryptionKey=$mfaEncryptionKey `
                 cronSecret=$cronSecret `
                 keepExistingSecrets=$keepExisting `
                 githubOrg=$GitHubOrg `
                 githubRepo=$GitHubRepo `
                 githubEnvironment=$GitHubEnvironment

if ($LASTEXITCODE -ne 0) { throw "What-if failed" }

$confirm = Read-Host "`nType ADD BUSINESS to proceed"
if ($confirm -ne "ADD BUSINESS") {
    Write-Host "Aborted." -ForegroundColor Yellow
    exit 0
}

# Deploy
Write-Host "`nDeploying business $BusinessPrefix..." -ForegroundColor Cyan
$deployOutput = az deployment group create `
    --resource-group $ResourceGroup `
    --template-file $bicepPath `
    --parameters businessPrefix=$BusinessPrefix `
                 appName=$AppName `
                 planId=$($fOutputs.planId.value) `
                 appSubnetId=$($fOutputs.appSubnetId.value) `
                 privateEndpointSubnetId=$($fOutputs.privateEndpointSubnetId.value) `
                 pgServerName=$($fOutputs.pgServerName.value) `
                 fdProfileName=$($fOutputs.fdProfileName.value) `
                 frontDoorId=$($fOutputs.frontDoorId.value) `
                 logWorkspaceId=$($fOutputs.logWorkspaceId.value) `
                 dnsBlobId=$($fOutputs.dnsBlobId.value) `
                 dnsVaultId=$($fOutputs.dnsVaultId.value) `
                 customDomain=$CustomDomain `
                 runtimePassword=$runtimePassword `
                 authSecret=$authSecret `
                 mfaEncryptionKey=$mfaEncryptionKey `
                 cronSecret=$cronSecret `
                 keepExistingSecrets=$keepExisting `
                 githubOrg=$GitHubOrg `
                 githubRepo=$GitHubRepo `
                 githubEnvironment=$GitHubEnvironment `
    --name "provision-business-${BusinessPrefix}-$(Get-Date -Format 'yyyyMMdd-HHmmss')" `
    2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host $deployOutput -ForegroundColor Red
    throw "Deployment failed"
}

$outputs = ($deployOutput | ConvertFrom-Json).properties.outputs

Write-Host "`n=== Business $BusinessPrefix Deployed ===" -ForegroundColor Green
Write-Host "Web App:    $($outputs.webAppName.value)"
Write-Host "Front Door: https://$($outputs.frontDoorEndpoint.value)"
Write-Host "Key Vault:  $($outputs.keyVaultName.value)"
Write-Host "Database:   $($outputs.pgDatabaseName.value)"
Write-Host "Client ID:  $($outputs.clientId.value)"
