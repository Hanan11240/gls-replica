# Creates the first administrator in this deployment's own database, from inside its App Service (same approach as gls-o).
# Run after deploy-staging.ps1 and bootstrap-staging.ps1, before anyone signs up: it needs empty accounts.
# The admin's password is random and never shown: they set their own with "Forgot password" (so email must work),
# then set up MFA. The App Service identity gets read access to the operator login (migration-database-url) only for
# the run; the access is removed in the finally block even if the setup fails.
param(
  [Parameter(Mandatory=$true)][string]$ResourceGroup,
  [Parameter(Mandatory=$true)][string]$Email,
  [Parameter(Mandatory=$true)][string]$Name,
  # Defaults to the latest provision-staging-* deployment in the resource group.
  [string]$DeploymentName = "",
  [int]$TimeoutMinutes = 10
)
$ErrorActionPreference = "Stop"
$roleId = "4633458b-17de-408a-b874-0445c86b69e6" # Key Vault Secrets User
$assignmentId = $null

function Invoke-AzTsv([string[]]$Arguments) {
  $value = & az @Arguments --only-show-errors -o tsv
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI command failed." }
  return (($value | Out-String).Trim())
}

# Both go inside single quotes in the remote shell.
if ($Email -notmatch '^[^\s@'']+@[^\s@'']+\.[^\s@'']+$' -or $Email.Length -gt 254) { throw "Invalid email." }
if ($Name -match "'" -or $Name -match '[\r\n]' -or !$Name.Trim() -or $Name.Length -gt 100) { throw "Invalid name." }

try {
  if (!$DeploymentName) {
    $DeploymentName = Invoke-AzTsv @("deployment","group","list","-g",$ResourceGroup,"--query","sort_by([?starts_with(name, 'provision-')], &properties.timestamp)[-1].name")
    if (!$DeploymentName) { throw "No provision-* deployment found in $ResourceGroup. Pass -DeploymentName." }
  }
  Write-Host "Deployment: $DeploymentName"
  $out = { param($n) Invoke-AzTsv @("deployment","group","show","-g",$ResourceGroup,"-n",$DeploymentName,"--query","properties.outputs.$n.value") }
  $appName = & $out "webAppName"
  $principalId = & $out "webAppIdentityId"
  $kvName = & $out "keyVaultName"
  if (!$appName -or !$principalId -or !$kvName) { throw "The Azure deployment outputs are incomplete." }
  $kvId = Invoke-AzTsv @("keyvault","show","-g",$ResourceGroup,"-n",$kvName,"--query","id")
  $vaultUri = Invoke-AzTsv @("keyvault","show","-g",$ResourceGroup,"-n",$kvName,"--query","properties.vaultUri")
  if (!$kvId -or $vaultUri -notmatch '^https://[a-z0-9-]+\.vault\.azure\.net/?$') { throw "Could not read the Key Vault." }
  $migrationSecretId = "$kvId/secrets/migration-database-url"

  $existing = Invoke-AzTsv @("role","assignment","list","--assignee",$principalId,"--scope",$migrationSecretId,"--query","[?scope=='$migrationSecretId'].id | [0]")
  if ($existing) { throw "Refusing: the app identity already has access to the operator login. Remove or review that assignment first." }
  Write-Host "Granting temporary access to the operator login..."
  $assignmentId = Invoke-AzTsv @("role","assignment","create","--assignee-object-id",$principalId,"--assignee-principal-type","ServicePrincipal","--role",$roleId,"--scope",$migrationSecretId,"--query","id")
  if (!$assignmentId) { throw "The temporary role assignment was not created." }

  $vars = "GLS_ALLOW_AZURE_ADMIN=true GLS_KEY_VAULT_URI='$vaultUri' GLS_ADMIN_EMAIL='$Email' GLS_ADMIN_NAME='$Name'"
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gls-admin-" + [guid]::NewGuid().ToString("N")); New-Item -ItemType Directory $tmp | Out-Null
  $text = ""
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    Start-Sleep -Seconds 45 # Role assignments take a little while to apply.
    $runId = [guid]::NewGuid().ToString("N")
    $log = "/home/LogFiles/gls-admin-$runId.log"
    Write-Host "Creating the first administrator inside $appName (attempt $attempt)..."
    & az webapp exec -g $ResourceGroup -n $appName --mode execute --instance all --shell /bin/sh --cwd /home/site/wwwroot --shell-command "$vars node scripts/azure-admin.mjs > $log 2>&1" --only-show-errors | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Azure did not accept the command." }
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $text = ""
    while ((Get-Date) -lt $deadline) {
      Start-Sleep -Seconds 15
      $zip = Join-Path $tmp "logs.zip"; $dir = Join-Path $tmp "logs"
      & az webapp log download -g $ResourceGroup -n $appName --log-file $zip --only-show-errors
      if ($LASTEXITCODE -ne 0) { continue }
      Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
      Expand-Archive -Force $zip $dir
      $file = Get-ChildItem -Recurse $dir -File -Filter "gls-admin-$runId.log" | Select-Object -First 1
      if ($file) { $text = Get-Content -Raw $file.FullName; if ($text -match 'AZURE-ADMIN-END (ok|failed)') { break } }
    }
    if ($text -notmatch 'AZURE-ADMIN-END (ok|failed)') { throw "The setup did not finish within $TimeoutMinutes minutes. Its log is $log in the app container." }
    # Key Vault access can take a minute to apply; that failure created nothing, so trying again is safe.
    if ($text -match 'AZURE-ADMIN-END failed' -and $text -match 'Key Vault|managed identity' -and $attempt -lt 3) { Write-Host "Key Vault access wasn't ready yet; trying again."; continue }
    break
  }
  Write-Host ($text -replace 'AZURE-ADMIN-END (ok|failed)', '').Trim()
  if ($text -notmatch 'AZURE-ADMIN-END ok') { throw "The first administrator was not created." }
} finally {
  if ($assignmentId) { & az role assignment delete --ids $assignmentId --only-show-errors -o none; Write-Host "Temporary access removed." }
  if ($tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}
