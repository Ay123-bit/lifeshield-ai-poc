param(
  [Parameter(Mandatory = $true)] [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix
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
if ($LASTEXITCODE -ne 0) { throw 'Run az login and select the intended subscription first.' }

$ResourceGroup = 'rg-lifeshield-demo'
$RegistryName = "lifeshield$Suffix".ToLowerInvariant()
$RegistryServer = "$RegistryName.azurecr.io"
$ApiName = "lifeshield-api-$Suffix".ToLowerInvariant()
$WebName = "lifeshield-web-$Suffix".ToLowerInvariant()
$Tag = "secure-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss'))"
$InternalToken = -join (1..4 | ForEach-Object { [guid]::NewGuid().ToString('N') })

Write-Host 'Disabling the ACR admin account and enforcing HTTPS ingress settings...'
az acr update --name $RegistryName --admin-enabled false --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not disable the ACR admin account.' }
az containerapp ingress update --name $ApiName --resource-group $ResourceGroup --type internal --target-port 8000 --transport auto --allow-insecure false --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not enforce private API ingress.' }
az containerapp ingress update --name $WebName --resource-group $ResourceGroup --type external --target-port 8080 --transport auto --allow-insecure false --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not enforce HTTPS for the public web app.' }

Write-Host 'Creating a private web-to-API authentication secret...'
az containerapp secret set --name $ApiName --resource-group $ResourceGroup --secrets "internal-api-key=$InternalToken" --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not store the API authentication secret.' }
az containerapp secret set --name $WebName --resource-group $ResourceGroup --secrets "internal-api-key=$InternalToken" --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not store the web proxy authentication secret.' }

Write-Host 'Building hardened API and web images locally, then pushing them to ACR...'
az acr login --name $RegistryName
if ($LASTEXITCODE -ne 0) { throw 'ACR login failed. Check Docker Desktop and Azure permissions.' }
docker build --file (Join-Path $ProjectRoot 'backend/Dockerfile') --tag "$RegistryServer/lifeshield-api:$Tag" $ProjectRoot
if ($LASTEXITCODE -ne 0) { throw 'Hardened API image build failed.' }
docker push "$RegistryServer/lifeshield-api:$Tag"
if ($LASTEXITCODE -ne 0) { throw 'Hardened API image push failed.' }
docker build --file (Join-Path $ProjectRoot 'Dockerfile') --tag "$RegistryServer/lifeshield-web:$Tag" $ProjectRoot
if ($LASTEXITCODE -ne 0) { throw 'Hardened web image build failed.' }
docker push "$RegistryServer/lifeshield-web:$Tag"
if ($LASTEXITCODE -ne 0) { throw 'Hardened web image push failed.' }

az containerapp update --name $WebName --resource-group $ResourceGroup --image "$RegistryServer/lifeshield-web:$Tag" --set-env-vars API_SHARED_SECRET=secretref:internal-api-key --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not deploy the hardened web image.' }
az containerapp update --name $ApiName --resource-group $ResourceGroup --image "$RegistryServer/lifeshield-api:$Tag" --set-env-vars REQUIRE_INTERNAL_AUTH=true INTERNAL_API_TOKEN=secretref:internal-api-key --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not deploy the hardened API image.' }
$InternalToken = $null

Write-Host 'Cloud hardening deployment completed.'
Write-Host 'ACR admin login is disabled; API ingress is internal; public ingress redirects HTTP to HTTPS.'
Write-Host 'Containers run as a non-root user; web-to-API traffic uses verified TLS and a shared secret; API requests are rate-limited; browser security headers are enabled.'
