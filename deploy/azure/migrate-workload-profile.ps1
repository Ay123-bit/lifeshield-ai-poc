param(
  [Parameter(Mandatory = $true)] [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix,
  [string] $ResourceGroup = 'rg-lifeshield-demo',
  [string] $Location = 'centralindia'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$PortableAz = Join-Path $ProjectRoot 'work/azure-cli/bin'
if (Test-Path -LiteralPath (Join-Path $PortableAz 'az.cmd')) {
  $env:PATH = "$PortableAz;$env:PATH"
  $env:AZURE_CONFIG_DIR = Join-Path $ProjectRoot 'work/azure-config'
}
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) was not found.' }
az account show --output none
if ($LASTEXITCODE -ne 0) { throw 'Azure login expired. Run az login and select Azure for Students, then retry.' }

$Suffix = $Suffix.ToLowerInvariant()
$OldApiName = "lifeshield-api-$Suffix"
$OldWebName = "lifeshield-web-$Suffix"
$EnvironmentName = "lifeshield-env-$Suffix-wp"
$ApiName = "lifeshield-api-$Suffix-wp"
$WebName = "lifeshield-web-$Suffix-wp"
$RegistryName = "lifeshield$Suffix"
$RegistryServer = "$RegistryName.azurecr.io"
$EnvironmentTemplate = Join-Path $ProjectRoot 'infra/azure/workload-profiles-env.bicep'

function Invoke-AzJson([string[]] $Arguments) {
  $json = & az @Arguments --output json
  if ($LASTEXITCODE -ne 0) { throw "Azure CLI command failed: az $($Arguments -join ' ')" }
  return ($json | ConvertFrom-Json)
}

function Get-EnvironmentValue($Entries, [string] $Name) {
  $entry = @($Entries | Where-Object { $_.name -eq $Name } | Select-Object -First 1)
  if ($entry.Count -eq 0) { return $null }
  return $entry[0].value
}

function Get-LocalDotEnvValue([string] $Name) {
  $dotenv = Join-Path $ProjectRoot '.env'
  if (-not (Test-Path -LiteralPath $dotenv)) { return $null }
  $prefix = "$Name="
  foreach ($line in Get-Content -LiteralPath $dotenv) {
    if ($line.StartsWith($prefix, [StringComparison]::Ordinal)) {
      $value = $line.Substring($prefix.Length).Trim()
      if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) {
        $value = $value.Substring(1, $value.Length - 2)
      }
      if ($value -and $value -ne 'paste_your_key_here') { return $value }
      return $null
    }
  }
  return $null
}

function Get-SecretInput([string] $Prompt) {
  $secure = Read-Host $Prompt -AsSecureString
  if ($secure.Length -eq 0) { $secure.Dispose(); return $null }
  $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
  finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    $secure.Dispose()
  }
}

Write-Host 'Reading the existing deployed image and image-pull identity...'
$OldApi = Invoke-AzJson @('containerapp', 'show', '--name', $OldApiName, '--resource-group', $ResourceGroup)
$OldWeb = Invoke-AzJson @('containerapp', 'show', '--name', $OldWebName, '--resource-group', $ResourceGroup)
$ApiImage = $OldApi.properties.template.containers[0].image
$WebImage = $OldWeb.properties.template.containers[0].image
$IdentityMap = $OldWeb.identity.userAssignedIdentities
if (-not $IdentityMap -or -not $ApiImage -or -not $WebImage) { throw 'Could not find deployed images or the managed identity on the existing web app.' }
$IdentityId = @($IdentityMap.PSObject.Properties.Name)[0]
$ApiEnv = $OldApi.properties.template.containers[0].env
$Provider = (Get-EnvironmentValue $ApiEnv 'AI_PROVIDER')
if (-not $Provider) { $Provider = 'demo' }
$Provider = $Provider.ToLowerInvariant()

if (@('demo', 'gemini', 'azure', 'openai') -notcontains $Provider) {
  throw "Unsupported AI_PROVIDER '$Provider'. Update the provider setting before migration."
}

$ProviderKeyName = switch ($Provider) {
  'gemini' { 'GEMINI_API_KEY' }
  'azure' { 'AZURE_OPENAI_API_KEY' }
  'openai' { 'OPENAI_API_KEY' }
  default { $null }
}
$ProviderKey = $null
if ($ProviderKeyName) {
  $ProviderKey = Get-LocalDotEnvValue $ProviderKeyName
  if ($ProviderKey) {
    Write-Host "Using the configured $ProviderKeyName from the local .env file; its value will not be printed."
  } else {
    $ProviderKey = Get-SecretInput "Enter the existing $Provider API key for the new app (hidden; press Enter for demo mode)"
  }
  if (-not $ProviderKey) { $Provider = 'demo' }
}

$EnvironmentNames = & az containerapp env list --resource-group $ResourceGroup --query '[].name' --output tsv
if ($LASTEXITCODE -ne 0) { throw 'Could not list Container Apps environments in the resource group.' }
if (@($EnvironmentNames) -contains $EnvironmentName) {
  throw "Environment '$EnvironmentName' already exists. Inspect it before continuing; this script will not overwrite it."
} else {
  Write-Host "Creating standard Consumption workload-profiles environment '$EnvironmentName'..."
  az deployment group create --name "lifeshield-workload-env-$Suffix" --resource-group $ResourceGroup --template-file $EnvironmentTemplate --parameters "environmentName=$EnvironmentName" "location=$Location" --output none
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the workload-profiles environment from Bicep.' }
}

$InternalToken = -join (1..4 | ForEach-Object { [guid]::NewGuid().ToString('N') })
$ApiSecrets = @("internal-api-key=$InternalToken")
$ApiEnvVars = @(
  "AI_PROVIDER=$Provider",
  'REQUIRE_INTERNAL_AUTH=true',
  'INTERNAL_API_TOKEN=secretref:internal-api-key'
)
foreach ($name in @('GEMINI_MODEL', 'AZURE_OPENAI_ENDPOINT', 'AZURE_OPENAI_DEPLOYMENT', 'AZURE_OPENAI_API_VERSION', 'OPENAI_MODEL')) {
  $value = Get-EnvironmentValue $ApiEnv $name
  if ($value) { $ApiEnvVars += "$name=$value" }
}
if ($ProviderKey) {
  $ApiSecrets += "provider-key=$ProviderKey"
  $ApiEnvVars += "$ProviderKeyName=secretref:provider-key"
}

Write-Host "Creating private API '$ApiName' in the workload-profiles environment..."
$ApiArgs = @(
  'containerapp', 'create', '--name', $ApiName, '--resource-group', $ResourceGroup,
  '--environment', $EnvironmentName, '--image', $ApiImage,
  '--user-assigned', $IdentityId, '--registry-server', $RegistryServer,
  '--registry-identity', $IdentityId, '--ingress', 'internal', '--target-port', '8000',
  '--transport', 'auto', '--allow-insecure', 'false', '--cpu', '0.5', '--memory', '1Gi',
  '--min-replicas', '0', '--max-replicas', '2', '--secrets'
)
$ApiArgs += $ApiSecrets
$ApiArgs += @('--env-vars') + $ApiEnvVars
& az @ApiArgs --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not create the private API app.' }

$ApiFqdn = & az containerapp show --name $ApiName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
if ($LASTEXITCODE -ne 0 -or -not $ApiFqdn) { throw 'Could not obtain the new internal API FQDN.' }

Write-Host "Creating public web app '$WebName' with HTTPS-only ingress and a shared API secret..."
$WebArgs = @(
  'containerapp', 'create', '--name', $WebName, '--resource-group', $ResourceGroup,
  '--environment', $EnvironmentName, '--image', $WebImage,
  '--user-assigned', $IdentityId, '--registry-server', $RegistryServer,
  '--registry-identity', $IdentityId, '--ingress', 'external', '--target-port', '8080',
  '--transport', 'auto', '--allow-insecure', 'false', '--cpu', '0.25', '--memory', '0.5Gi',
  '--min-replicas', '0', '--max-replicas', '2', '--secrets', "internal-api-key=$InternalToken",
  '--env-vars', "API_UPSTREAM=$ApiFqdn", 'API_SHARED_SECRET=secretref:internal-api-key'
)
& az @WebArgs --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not create the public web app.' }
$InternalToken = $null
$ProviderKey = $null
$ApiSecrets = $null
$WebUrl = & az containerapp show --name $WebName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
if ($LASTEXITCODE -ne 0 -or -not $WebUrl) { throw 'Could not obtain the new public web URL.' }
$BaseUrl = "https://$WebUrl"

Write-Host 'Waiting for the public app and checking the health and sample-policy routes...'
$Health = $null
for ($attempt = 0; $attempt -lt 24; $attempt++) {
  try {
    $Health = Invoke-RestMethod -Uri "$BaseUrl/api/health" -TimeoutSec 10
    if ($Health.status -eq 'ok') { break }
  } catch { Start-Sleep -Seconds 5 }
}
if (-not $Health -or $Health.status -ne 'ok') { throw "Migration deployed but health check failed at $BaseUrl/api/health. Keep the old app and inspect the new app logs." }
$Sample = Invoke-RestMethod -Uri "$BaseUrl/api/sample-policy" -TimeoutSec 10
if (-not $Sample.text) { throw 'Health works, but the sample-policy route returned no policy text.' }

Write-Host 'Checking one fictional policy question through the deployed app...'
$Question = @{ question = 'What is the waiting period?'; policy_text = $Sample.text; history = @() } | ConvertTo-Json -Depth 5
$QuestionStatus = 'PASS'
try {
  $Answer = Invoke-RestMethod -Uri "$BaseUrl/api/ask" -Method Post -ContentType 'application/json' -Body $Question -TimeoutSec 120
  if (-not $Answer.answer) { $QuestionStatus = 'FAIL (no answer returned)' }
} catch {
  $QuestionStatus = 'FAIL (provider or API request error; inspect API logs)'
}

Write-Host 'Checking the configured request-rate limit with short health requests...'
$RateLimited = $false
for ($i = 0; $i -lt 10; $i++) {
  try {
    Invoke-WebRequest -Uri "$BaseUrl/api/health" -TimeoutSec 8 | Out-Null
  } catch {
    $statusCode = 0
    try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { }
    if ($statusCode -eq 429) { $RateLimited = $true; break }
  }
}

Write-Host "New public app: $BaseUrl"
Write-Host "Health route: PASS ($($Health.status); provider=$($Health.ai_provider))"
Write-Host 'Sample policy route: PASS'
Write-Host "Fictional question route: $QuestionStatus"
if ($RateLimited) { Write-Host 'API rate limit: PASS (HTTP 429 observed)' }
else { Write-Warning 'API rate limit: NOT CONFIRMED (no HTTP 429 observed during this short probe)' }
Write-Host "Private API app: $ApiName (internal ingress)"
Write-Host 'Existing Express apps were left untouched as rollback references.'
