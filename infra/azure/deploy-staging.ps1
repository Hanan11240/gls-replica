#Requires -Version 7.0
<#
.SYNOPSIS
    Deploys an exact SHA256-verified CI artifact to Azure App Service.
.DESCRIPTION
    Downloads the build artifact from a specific GitHub Actions run, verifies the
    commit SHA and archive SHA256, then deploys via az webapp deploy. Polls the
    health endpoint until the correct commit is running.

    NEVER rebuilds from source. Build once, promote the same bytes.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroup,

    [Parameter(Mandatory)]
    [string]$AppName,

    [Parameter(Mandatory)]
    [long]$RunId,

    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-f]{40}$')]
    [string]$CommitSha,

    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-f]{64}$')]
    [string]$PackageSha256,

    [string]$GitHubRepo = '',

    [string]$SubscriptionId = ''
)

$ErrorActionPreference = "Stop"
$tempDir = $null

try {
    Write-Host "`n=== Deploy Staging ===" -ForegroundColor Cyan
    Write-Host "Commit:  $CommitSha"
    Write-Host "Run:     $RunId"
    Write-Host "SHA256:  $PackageSha256"

    # ─── Preflight ──────────────────────────────────────────────────────────

    # Verify gh is authenticated
    $ghStatus = gh auth status 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GitHub CLI not authenticated. Run: gh auth login" }

    # Verify az is authenticated
    if ($SubscriptionId) { az account set --subscription $SubscriptionId 2>$null }
    $currentSub = (az account show 2>$null | ConvertFrom-Json)
    if (-not $currentSub) { throw "Not signed in to Azure CLI. Run: az login" }
    Write-Host "Azure subscription: $($currentSub.name)" -ForegroundColor Yellow

    # Determine repo
    if (-not $GitHubRepo) {
        $remoteUrl = git remote get-url origin 2>$null
        if ($remoteUrl -match '(?:github\.com[:/])(.+?)(?:\.git)?$') {
            $GitHubRepo = $Matches[1]
        } else {
            throw "Cannot determine GitHub repo. Pass -GitHubRepo owner/repo"
        }
    }
    Write-Host "Repository: $GitHubRepo" -ForegroundColor Yellow

    # ─── Verify GitHub Actions Run ──────────────────────────────────────────

    Write-Host "`nVerifying GitHub Actions run $RunId..." -ForegroundColor Cyan
    $run = gh api "repos/$GitHubRepo/actions/runs/$RunId" 2>$null | ConvertFrom-Json
    if (-not $run) { throw "Cannot fetch run $RunId" }

    if ($run.event -ne 'push') {
        throw "Run event is '$($run.event)', expected 'push'. PR builds cannot be deployed."
    }
    if ($run.conclusion -ne 'success') {
        throw "Run conclusion is '$($run.conclusion)', expected 'success'."
    }
    if ($run.head_sha -ne $CommitSha) {
        throw "Run head_sha '$($run.head_sha)' does not match requested commit '$CommitSha'."
    }

    Write-Host "Run verified: push event, success, correct commit." -ForegroundColor Green

    # ─── Download Artifact ──────────────────────────────────────────────────

    $artifactName = "gls-build-$CommitSha"
    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "deploy-$CommitSha-$(Get-Random)"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    Write-Host "Downloading artifact '$artifactName'..." -ForegroundColor Cyan
    gh run download $RunId --repo $GitHubRepo --name $artifactName --dir $tempDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to download artifact" }

    # Find the archive
    $archive = Get-ChildItem -Path $tempDir -Filter "*.tar.gz" -Recurse | Select-Object -First 1
    if (-not $archive) { throw "No .tar.gz found in downloaded artifact" }

    # ─── Verify SHA256 ──────────────────────────────────────────────────────

    Write-Host "Verifying SHA256..." -ForegroundColor Cyan
    $actualHash = (Get-FileHash -Path $archive.FullName -Algorithm SHA256).Hash.ToLower()
    if ($actualHash -ne $PackageSha256) {
        throw "SHA256 mismatch!`n  Expected: $PackageSha256`n  Actual:   $actualHash"
    }
    Write-Host "SHA256 verified." -ForegroundColor Green

    # ─── Extract and Verify Contents ────────────────────────────────────────

    $extractDir = Join-Path $tempDir "extracted"
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
    tar -xzf $archive.FullName -C $extractDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract archive" }

    # Verify BUILD-INFO.json
    $buildInfoPath = Join-Path $extractDir "BUILD-INFO.json"
    if (-not (Test-Path $buildInfoPath)) { throw "BUILD-INFO.json not found in archive" }
    $buildInfo = Get-Content $buildInfoPath -Raw | ConvertFrom-Json
    if ($buildInfo.commit -ne $CommitSha) {
        throw "BUILD-INFO.json commit '$($buildInfo.commit)' does not match '$CommitSha'"
    }

    # Verify required files exist
    $requiredFiles = @("server.js", "scripts/start-production.mjs")
    foreach ($f in $requiredFiles) {
        $fPath = Join-Path $extractDir $f
        if (-not (Test-Path $fPath)) { throw "Required file '$f' not found in archive" }
    }
    Write-Host "Archive contents verified." -ForegroundColor Green

    # ─── Deploy ─────────────────────────────────────────────────────────────

    # Repack as ZIP for az webapp deploy
    $zipPath = Join-Path $tempDir "deploy.zip"
    Write-Host "Creating deployment ZIP..." -ForegroundColor Cyan
    Push-Location $extractDir
    try {
        Compress-Archive -Path (Get-ChildItem -Path . | Select-Object -ExpandProperty FullName) -DestinationPath $zipPath -Force
    } finally {
        Pop-Location
    }

    Write-Host "Deploying to App Service '$AppName'..." -ForegroundColor Cyan
    az webapp deploy `
        --resource-group $ResourceGroup `
        --name "app-$($AppName.ToLower())" `
        --src-path $zipPath `
        --type zip `
        --clean true `
        --restart true `
        --async false
    if ($LASTEXITCODE -ne 0) { throw "az webapp deploy failed" }

    # ─── Poll Health Endpoint ───────────────────────────────────────────────

    # Get Front Door endpoint from deployment outputs
    $latestDeploy = az deployment group list --resource-group $ResourceGroup `
        --query "[?starts_with(name, 'provision-')].name | [-1:]" -o tsv 2>$null
    $outputs = $null
    if ($latestDeploy) {
        $outputs = (az deployment group show --resource-group $ResourceGroup --name $latestDeploy 2>$null | ConvertFrom-Json).properties.outputs
    }

    $healthUrl = if ($outputs -and $outputs.frontDoorEndpoint) {
        "https://$($outputs.frontDoorEndpoint.value)/api/health"
    } else {
        $appHost = (az webapp show --resource-group $ResourceGroup --name "app-$($AppName.ToLower())" --query defaultHostName -o tsv 2>$null)
        "https://$appHost/api/health"
    }

    Write-Host "`nPolling $healthUrl for commit $($CommitSha.Substring(0,8))..." -ForegroundColor Cyan
    $maxAttempts = 60
    $attempt = 0
    $confirmed = $false

    while ($attempt -lt $maxAttempts) {
        $attempt++
        Start-Sleep -Seconds 5
        try {
            $resp = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 10 -ErrorAction SilentlyContinue
            if ($resp.status -eq 'alive' -and $resp.buildCommit -eq $CommitSha) {
                $confirmed = $true
                break
            }
            Write-Host "  Attempt $attempt/$maxAttempts — status=$($resp.status), commit=$($resp.buildCommit)" -ForegroundColor Gray
        } catch {
            Write-Host "  Attempt $attempt/$maxAttempts — not responding yet" -ForegroundColor Gray
        }
    }

    if (-not $confirmed) {
        throw "Health check did not confirm commit $CommitSha after $maxAttempts attempts"
    }

    Write-Host "`n=== Deployment Confirmed ===" -ForegroundColor Green
    Write-Host "Commit $($CommitSha.Substring(0,8)) is live at $healthUrl" -ForegroundColor Green

} finally {
    # Always clean up temp files
    if ($tempDir -and (Test-Path $tempDir)) {
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "Cleaned up temp files." -ForegroundColor Gray
    }
}
