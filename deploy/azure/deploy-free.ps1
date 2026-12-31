param(
  [Parameter(Mandatory = $true)] [string] $ResourceGroup,
  [Parameter(Mandatory = $true)] [string] $Location,
  [Parameter(Mandatory = $true)] [ValidatePattern('^[a-z0-9]{5,11}$')] [string] $Suffix
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$PortableAz = Join-Path $ProjectRoot 'work/azure-cli/bin'
if (Test-Path -LiteralPath (Join-Path $PortableAz 'az.cmd')) {
  $env:PATH = "$PortableAz;$env:PATH"
  $env:AZURE_CONFIG_DIR = Join-Path $ProjectRoot 'work/azure-config'
}
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI was not found.' }
az account show --output none
if ($LASTEXITCODE -ne 0) { throw 'Run az login and select Azure for Students first.' }

$AppName = "lifeshield$Suffix".ToLowerInvariant()
$PlanName = "lifeshield-f1-$Suffix".ToLowerInvariant()
$Stage = Join-Path $ProjectRoot (Join-Path 'work' ("appservice-stage-" + [guid]::NewGuid().ToString('N')))
$ZipPath = "$Stage.zip"
New-Item -ItemType Directory -Path $Stage -Force | Out-Null
try {
  Copy-Item -LiteralPath (Join-Path $ProjectRoot 'backend') -Destination $Stage -Recurse
  Copy-Item -LiteralPath (Join-Path $ProjectRoot 'dist') -Destination $Stage -Recurse
  Copy-Item -LiteralPath (Join-Path $ProjectRoot 'requirements.txt') -Destination $Stage
  Compress-Archive -Path (Join-Path $Stage '*') -DestinationPath $ZipPath -CompressionLevel Optimal

  az appservice plan create --name $PlanName --resource-group $ResourceGroup --location $Location --sku F1 --is-linux --output none
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the F1 App Service plan.' }

  az webapp create --name $AppName --resource-group $ResourceGroup --plan $PlanName --runtime 'PYTHON:3.12' --output none
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python web app.' }

  az webapp config appsettings set --name $AppName --resource-group $ResourceGroup --settings SCM_DO_BUILD_DURING_DEPLOYMENT=true AI_PROVIDER=demo --output none
  if ($LASTEXITCODE -ne 0) { throw 'Could not enable Python dependency build.' }

  az webapp config set --name $AppName --resource-group $ResourceGroup --startup-file 'python -m uvicorn backend.main:app --host 0.0.0.0 --port 8000 --workers 1' --output none
  if ($LASTEXITCODE -ne 0) { throw 'Could not set the FastAPI startup command.' }

  az webapp deploy --name $AppName --resource-group $ResourceGroup --src-path $ZipPath --type zip --output none
  if ($LASTEXITCODE -ne 0) { throw 'ZIP deployment failed.' }

  $url = az webapp show --name $AppName --resource-group $ResourceGroup --query defaultHostName --output tsv
  Write-Host "Free F1 App Service deployed: https://$url"
  Write-Host 'This is a learning/demo tier with a 60 CPU-minute daily quota. AI_PROVIDER is demo; no Gemini key was sent to Azure.'
} finally {
  if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
  if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
}
