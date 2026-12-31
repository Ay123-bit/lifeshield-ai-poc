param(
  [Parameter(Mandatory = $true)] [string] $ResourceGroup,
  [Parameter(Mandatory = $true)] [string] $Location,
  [Parameter(Mandatory = $true)] [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix,
  [switch] $ImagesAlreadyPushed
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$RegistryName = "lifeshield$Suffix".ToLowerInvariant()
$EnvironmentName = "lifeshield-env-$Suffix".ToLowerInvariant()
$IdentityName = "lifeshield-pull-$Suffix".ToLowerInvariant()
$ApiName = "lifeshield-api-$Suffix".ToLowerInvariant()
$WebName = "lifeshield-web-$Suffix".ToLowerInvariant()
$Template = Join-Path $ProjectRoot 'infra/azure/main.bicep'
$PortableAz = Join-Path $ProjectRoot 'work/azure-cli/bin'

if (Test-Path -LiteralPath (Join-Path $PortableAz 'az.cmd')) {
  $env:PATH = "$PortableAz;$env:PATH"
  $env:AZURE_CONFIG_DIR = Join-Path $ProjectRoot 'work/azure-config'
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
  throw 'Azure CLI (az) is missing. Install it, open a new PowerShell, then run az login.'
}
az account show --output none
if ($LASTEXITCODE -ne 0) { throw 'Run az login and select the intended subscription with az account set first.' }

Write-Host "Deploying to resource group '$ResourceGroup' in '$Location'."
az group create --name $ResourceGroup --location $Location --output none
if ($LASTEXITCODE -ne 0) { throw 'Could not create or access the resource group.' }

$deployment = az deployment group create --resource-group $ResourceGroup --template-file $Template --parameters suffix=$Suffix location=$Location --query properties.outputs --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Azure infrastructure deployment failed.' }
$registryServer = $deployment.registryLoginServer.value
$environmentId = $deployment.environmentId.value
$identityId = $deployment.imagePullIdentityId.value

if ($ImagesAlreadyPushed) {
  Write-Host 'Using the API and web images already pushed to Azure Container Registry.'
} else {
  Write-Host 'Building and pushing both project images to Azure Container Registry...'
  az acr build --registry $RegistryName --image lifeshield-api:latest --file backend/Dockerfile $ProjectRoot
  if ($LASTEXITCODE -ne 0) { throw 'API image build/push failed. If ACR Tasks are blocked, build and push locally, then rerun with -ImagesAlreadyPushed.' }
  az acr build --registry $RegistryName --image lifeshield-web:latest --file Dockerfile $ProjectRoot
  if ($LASTEXITCODE -ne 0) { throw 'Web image build/push failed. If ACR Tasks are blocked, build and push locally, then rerun with -ImagesAlreadyPushed.' }
}

# Let the ACR role assignment propagate before the Container Apps pull images.
Start-Sleep -Seconds 20
az containerapp create --name $ApiName --resource-group $ResourceGroup --environment $EnvironmentName --image "$registryServer/lifeshield-api:latest" --user-assigned $identityId --registry-server $registryServer --registry-identity $identityId --ingress internal --target-port 8000 --transport auto --cpu 0.5 --memory 1Gi --min-replicas 0 --max-replicas 2 --env-vars AI_PROVIDER=demo
if ($LASTEXITCODE -ne 0) { throw 'Could not create the internal API app.' }

$apiFqdn = az containerapp show --name $ApiName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
if (-not $apiFqdn) { throw 'Could not resolve the internal API hostname.' }

az containerapp create --name $WebName --resource-group $ResourceGroup --environment $EnvironmentName --image "$registryServer/lifeshield-web:latest" --user-assigned $identityId --registry-server $registryServer --registry-identity $identityId --ingress external --target-port 8080 --transport auto --cpu 0.25 --memory 0.5Gi --min-replicas 0 --max-replicas 2 --env-vars "API_UPSTREAM=$apiFqdn"
if ($LASTEXITCODE -ne 0) { throw 'Could not create the public web app.' }

$webUrl = az containerapp show --name $WebName --resource-group $ResourceGroup --query properties.configuration.ingress.fqdn --output tsv
Write-Host "Azure web app is ready: https://$webUrl"
Write-Host 'The API has internal-only ingress; only the web app has public ingress.'

$sendKey = Read-Host "Send your Gemini API key to the Azure app '$ApiName' as a Container Apps secret? Type YES to proceed, or press Enter to keep demo mode"
if ($sendKey -ceq 'YES') {
  $secureKey = Read-Host 'Gemini API key (hidden input)' -AsSecureString
  $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureKey)
  try {
    $plainKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    if ([string]::IsNullOrWhiteSpace($plainKey)) { throw 'The API key cannot be empty.' }
    az containerapp secret set --name $ApiName --resource-group $ResourceGroup --secrets "gemini-api-key=$plainKey" --output none
    if ($LASTEXITCODE -ne 0) { throw 'Azure did not accept the secret update.' }
    az containerapp update --name $ApiName --resource-group $ResourceGroup --set-env-vars AI_PROVIDER=gemini GEMINI_MODEL=gemini-3.8-flash GEMINI_API_KEY=secretref:gemini-api-key --output none
    if ($LASTEXITCODE -ne 0) { throw 'Could not connect the Azure secret to the API app.' }
    Write-Host 'Gemini secret configured on Azure. Its value was not printed.'
  }
  finally {
    if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    $secureKey.Dispose()
    $plainKey = $null
  }
} else {
  Write-Host 'Azure app is running in demo mode; no Gemini key was sent to Azure.'
}

Write-Host "Resource group: $ResourceGroup"
Write-Host "Internal API app: $ApiName"
Write-Host "Public web app: https://$webUrl"
