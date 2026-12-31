param(
  [string] $ResourceGroup = 'rg-lifeshield-demo',
  [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix = 'ak2028demo'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$PortableAz = Join-Path $ProjectRoot 'work/azure-cli/bin'
if (Test-Path -LiteralPath (Join-Path $PortableAz 'az.cmd')) {
  $env:PATH = "$PortableAz;$env:PATH"
  $env:AZURE_CONFIG_DIR = Join-Path $ProjectRoot 'work/azure-config'
}
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) was not found.' }

$Suffix = $Suffix.ToLowerInvariant()
$RegistryName = "lifeshield$Suffix"
$ApiName = "lifeshield-api-$Suffix-wp"
$WebName = "lifeshield-web-$Suffix-wp"
$RegistryServer = "$RegistryName.azurecr.io"
$Tag = "analytics-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss'))"
$Image = "$RegistryServer/lifeshield-api:$Tag"

az account show --output none
if ($LASTEXITCODE -ne 0) { throw 'Run az login and select the intended Azure subscription first.' }

$apiExists = az containerapp show --name $ApiName --resource-group $ResourceGroup --query name --output tsv 2>$null
if ($LASTEXITCODE -ne 0 -or $apiExists -ne $ApiName) {
  throw "Existing API app '$ApiName' was not found. No Azure resources were created."
}

Write-Host "Building updated API image '$Image' locally..."
az acr login --name $RegistryName
if ($LASTEXITCODE -ne 0) { throw 'ACR login failed. Check the signed-in identity and Docker Desktop.' }
docker build --file (Join-Path $ProjectRoot 'backend/Dockerfile') --tag $Image $ProjectRoot
if ($LASTEXITCODE -ne 0) { throw 'Local API image build failed.' }
docker push $Image
if ($LASTEXITCODE -ne 0) { throw 'Could not push the API image to the existing ACR.' }

Write-Host "Updating existing Container App '$ApiName'..."
az containerapp update --name $ApiName --resource-group $ResourceGroup --image $Image --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not update the existing API Container App.' }

$webFqdn = az containerapp show --name $WebName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
if ($LASTEXITCODE -ne 0 -or -not $webFqdn) { throw 'Could not retrieve the existing public web app hostname.' }
$baseUrl = "https://$webFqdn"
$health = $null
for ($attempt = 0; $attempt -lt 24; $attempt++) {
  try {
    $health = Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 10
    if ($health.status -eq 'ok') { break }
  } catch { Start-Sleep -Seconds 5 }
}
if (-not $health -or $health.status -ne 'ok') { throw 'API health check did not pass after deployment.' }

$policy = 'The policy provides life cover during the policy term. The annual premium is payable every year. The nominee submits the claim form and death certificate. A waiting period applies from commencement. Fraud and misrepresentation are exclusions.'
$body = @{ policy_text = $policy } | ConvertTo-Json -Compress
$analysis = Invoke-RestMethod -Uri "$baseUrl/api/analyze-policy" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 30
if (-not $analysis.total_clauses -or -not $analysis.category_counts) { throw 'Policy analytics endpoint returned an unexpected response.' }

Write-Host "API health: PASS (provider=$($health.ai_provider))"
Write-Host "Policy analytics: PASS ($($analysis.total_clauses) clauses; categories=$($analysis.category_counts.Count))"
Write-Host "Web app: $baseUrl"
