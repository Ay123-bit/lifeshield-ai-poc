param(
  [Parameter(Mandatory = $true)] [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix,
  [string] $ResourceGroup = 'rg-lifeshield-demo'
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
if ($LASTEXITCODE -ne 0) { throw 'Run az login and select the intended Azure subscription first.' }

$Suffix = $Suffix.ToLowerInvariant()
$WebName = "lifeshield-web-$Suffix-wp"
$RegistryName = "lifeshield$Suffix"
$RegistryServer = "$RegistryName.azurecr.io"
$Tag = "rootless-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss'))"
$Image = "$RegistryServer/lifeshield-web:$Tag"

Write-Host 'Logging in to ACR with the current Azure identity...'
az acr login --name $RegistryName
if ($LASTEXITCODE -ne 0) { throw 'ACR login failed. Check Docker Desktop and the AcrPush role.' }

Write-Host 'Building the non-root web image locally...'
docker build --file (Join-Path $ProjectRoot 'Dockerfile') --tag $Image $ProjectRoot
if ($LASTEXITCODE -ne 0) { throw 'Rootless web image build failed.' }
$ImageUser = docker image inspect --format '{{.Config.User}}' $Image
if ($LASTEXITCODE -ne 0 -or $ImageUser -ne '101') { throw "Expected web image user 101, got '$ImageUser'." }

Write-Host 'Pushing the image to ACR...'
docker push $Image
if ($LASTEXITCODE -ne 0) { throw 'Could not push the rootless web image to ACR.' }

Write-Host 'Deploying the non-root web image on port 8080...'
az containerapp ingress update --name $WebName --resource-group $ResourceGroup --type external --target-port 8080 --transport auto --allow-insecure false --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not update the web ingress target port.' }
az containerapp update --name $WebName --resource-group $ResourceGroup --image $Image --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not deploy the rootless web image.' }

$WebUrl = & az containerapp show --name $WebName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
if ($LASTEXITCODE -ne 0 -or -not $WebUrl) { throw 'Could not retrieve the deployed web URL.' }
$BaseUrl = "https://$WebUrl"
$Health = $null
for ($attempt = 0; $attempt -lt 24; $attempt++) {
  try {
    $Health = Invoke-RestMethod -Uri "$BaseUrl/api/health" -TimeoutSec 10
    if ($Health.status -eq 'ok') { break }
  } catch { Start-Sleep -Seconds 5 }
}
if (-not $Health -or $Health.status -ne 'ok') { throw 'The non-root image deployed but its health route did not become available.' }

Write-Host "Web URL: $BaseUrl"
Write-Host "Container user: $ImageUser (non-root)"
Write-Host "API health: PASS ($($Health.status); provider=$($Health.ai_provider))"
