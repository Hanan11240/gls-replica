#Requires -Version 7.0
<#
.SYNOPSIS
    Safely stores secrets in Key Vault via temporary network access.
.DESCRIPTION
    Opens Key Vault to operator's IP only, prompts for secret values via masked
    input, writes to Key Vault, then closes public access in a finally block.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$KeyVaultName,

    [Parameter(Mandatory)]
    [string[]]$SecretNames,

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"
$tempFiles = @()

try {
    Write-Host "`n=== Migrate Secrets to Key Vault ===" -ForegroundColor Cyan

    if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
    $currentSub = (az account show 2>$null | ConvertFrom-Json)
    if (-not $currentSub) { throw "Not signed in." }

    # Get operator's public IP
    $operatorIp = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 10)
    Write-Host "Operator IP: $operatorIp" -ForegroundColor Yellow

    # Temporarily allow operator IP
    Write-Host "Opening Key Vault to operator IP only..." -ForegroundColor Cyan
    az keyvault network-rule add --name $KeyVaultName --ip-address "$operatorIp/32" 2>$null | Out-Null
    az keyvault update --name $KeyVaultName --public-network-access Enabled 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Failed to open Key Vault network" }

    Start-Sleep -Seconds 10  # Wait for network rule propagation

    # Prompt for each secret
    foreach ($secretName in $SecretNames) {
        Write-Host "`nSecret: $secretName" -ForegroundColor Yellow
        $secureValue = Read-Host "  Enter value" -AsSecureString

        # Write via temp file (never on command line)
        $tempFile = Join-Path ([System.IO.Path]::GetTempPath()) "kv-secret-$(Get-Random).tmp"
        $tempFiles += $tempFile

        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureValue)
        try {
            $plainText = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
            [System.IO.File]::WriteAllText($tempFile, $plainText)
        } finally {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }

        # Set ACL to owner-only (Windows)
        $acl = Get-Acl $tempFile
        $acl.SetAccessRuleProtection($true, $false)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().Name,
            "FullControl", "Allow"
        )
        $acl.AddAccessRule($rule)
        Set-Acl -Path $tempFile -AclObject $acl

        # Write to Key Vault
        az keyvault secret set --vault-name $KeyVaultName --name $secretName --file $tempFile 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  FAILED to write $secretName" -ForegroundColor Red
        } else {
            Write-Host "  Written to Key Vault." -ForegroundColor Green
        }
    }

    Write-Host "`n=== Secrets Stored ===" -ForegroundColor Green

} finally {
    # Always delete temp files
    foreach ($f in $tempFiles) {
        if (Test-Path $f) {
            Remove-Item -Path $f -Force -ErrorAction SilentlyContinue
        }
    }

    # Always close Key Vault public access
    Write-Host "`nClosing Key Vault public access..." -ForegroundColor Cyan
    az keyvault update --name $KeyVaultName --public-network-access Disabled 2>$null | Out-Null
    az keyvault network-rule remove --name $KeyVaultName --ip-address "$operatorIp/32" 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Key Vault closed." -ForegroundColor Green
    } else {
        Write-Host "WARNING: Failed to close Key Vault. Check manually!" -ForegroundColor Red
    }
}
