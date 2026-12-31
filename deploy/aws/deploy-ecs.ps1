param(
  [string] $Region = 'ap-south-1',
  [ValidatePattern('^[a-z0-9][a-z0-9-]{2,19}$')] [string] $Name = 'lifeshield-poc',
  [switch] $Deploy,
  [switch] $ConfigureGemini
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$AwsWork = Join-Path $ProjectRoot 'work'
$null = New-Item -ItemType Directory -Path $AwsWork -Force
$env:AWS_LOGIN_CACHE_DIRECTORY = Join-Path $AwsWork 'aws-login-cache'
$env:AWS_CONFIG_FILE = Join-Path $AwsWork 'aws-config'
$env:AWS_SHARED_CREDENTIALS_FILE = Join-Path $AwsWork 'aws-credentials'
if (-not (Test-Path -LiteralPath $env:AWS_CONFIG_FILE)) {
  throw 'AWS CLI local profile is not initialized. Run aws login with AWS_CONFIG_FILE and AWS_LOGIN_CACHE_DIRECTORY set to files under work.'
}
if (-not (Test-Path -LiteralPath $env:AWS_SHARED_CREDENTIALS_FILE)) {
  New-Item -ItemType File -Path $env:AWS_SHARED_CREDENTIALS_FILE | Out-Null
}
$AwsExe = (Get-Command aws -ErrorAction SilentlyContinue).Source
if (-not $AwsExe) { $AwsExe = Join-Path $env:LOCALAPPDATA 'Programs\Amazon\AWSCLIV2\aws.exe' }
if (-not (Test-Path -LiteralPath $AwsExe)) { throw 'AWS CLI was not found.' }
$env:AWS_PAGER = ''
function Invoke-LifeShieldAws {
  param([string[]] $Arguments)
  $result = & $AwsExe @Arguments
  if ($LASTEXITCODE -ne 0) { throw "AWS command failed: $($Arguments[0]) $($Arguments[1])" }
  return $result
}

$identity = Invoke-LifeShieldAws @('sts','get-caller-identity','--query','Arn','--output','text')
Write-Host "Signed in as $identity"
$plan = (Invoke-LifeShieldAws @('freetier','get-account-plan-state','--region','us-east-1','--output','json') | Out-String) | ConvertFrom-Json
Write-Host "Plan: $($plan.accountPlanType), status: $($plan.accountPlanStatus)"
if ($plan.accountPlanType -ne 'FREE') {
  throw 'Safety stop: this deployment is configured for AWS Free plan only. No AWS resources were created.'
}
if ($plan.accountPlanStatus -eq 'EXPIRED') {
  throw 'Safety stop: the AWS Free plan has expired. No AWS resources were created.'
}
$null = Invoke-LifeShieldAws @('ecs','list-clusters','--region',$Region,'--output','json')
$vpcs = (Invoke-LifeShieldAws @('ec2','describe-vpcs','--region',$Region,'--filters','Name=is-default,Values=true','--output','json') | Out-String) | ConvertFrom-Json
if (-not $vpcs.Vpcs.Count) { throw 'No default VPC in this region. Configure a VPC and subnets for ECS Express Mode.' }
if (-not $Deploy) {
  Write-Host 'Preflight passed on the AWS Free plan. Run with -Deploy to create the PoC resources; they can consume Free plan credits. This script will stop if the plan is PAID or expired.'
  return
}
Write-Host 'Free plan safety check passed. No paid-plan upgrade will be performed. ECS resources can consume free-plan credits.'
docker version --format '{{.Server.Version}}'
if ($LASTEXITCODE -ne 0) { throw 'Start Docker Desktop first.' }
$Account = Invoke-LifeShieldAws @('sts','get-caller-identity','--query','Account','--output','text')
$Registry = "$Account.dkr.ecr.$Region.amazonaws.com"
$Repo = $Name
$repos = @(Invoke-LifeShieldAws @('ecr','describe-repositories','--region',$Region,'--query','repositories[].repositoryName','--output','text')) -join ' '
if (($repos -split '\s+') -notcontains $Repo) {
  $null = Invoke-LifeShieldAws @('ecr','create-repository','--repository-name',$Repo,'--region',$Region,'--image-scanning-configuration','scanOnPush=true','--output','json')
}
$password = Invoke-LifeShieldAws @('ecr','get-login-password','--region',$Region)
$password | docker login --username AWS --password-stdin $Registry
if ($LASTEXITCODE -ne 0) { throw 'Docker ECR login failed.' }
$password = $null
$tag = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
$image = "$Registry/${Repo}:$tag"
Push-Location $ProjectRoot
try {
  docker build --platform linux/amd64 -f Dockerfile.aws -t $image .
  if ($LASTEXITCODE -ne 0) { throw 'AWS image build failed.' }
  docker push $image
  if ($LASTEXITCODE -ne 0) { throw 'ECR push failed.' }
} finally { Pop-Location }

$secretArn = ''
if ($ConfigureGemini) {
  $key = Read-Host 'Gemini API key for AWS Secrets Manager' -AsSecureString
  $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($key)
  $secretFile = Join-Path $ProjectRoot ("work\gemini-" + [guid]::NewGuid().ToString('N') + '.tmp')
  try {
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    if ([string]::IsNullOrWhiteSpace($plain)) { throw 'Gemini key was empty.' }
    [IO.File]::WriteAllText($secretFile, $plain, (New-Object Text.UTF8Encoding($false)))
    $plain = $null
    $secretArn = Invoke-LifeShieldAws @('secretsmanager','create-secret','--name',"$Name-gemini-$tag",'--secret-string',"file://$($secretFile.Replace('\','/'))",'--region',$Region,'--query','ARN','--output','text')
  } finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
    if (Test-Path -LiteralPath $secretFile) { Remove-Item -LiteralPath $secretFile -Force }
    $key = $null
  }
}
$stack = "$Name-roles"
$template = Join-Path $ProjectRoot 'infra\aws\roles.yaml'
$null = Invoke-LifeShieldAws @('cloudformation','deploy','--region',$Region,'--stack-name',$stack,'--template-file',$template,'--capabilities','CAPABILITY_IAM','--parameter-overrides',"GeminiSecretArn=$secretArn")
$outputs = (Invoke-LifeShieldAws @('cloudformation','describe-stacks','--region',$Region,'--stack-name',$stack,'--query','Stacks[0].Outputs','--output','json') | Out-String) | ConvertFrom-Json
$execution = ($outputs | Where-Object OutputKey -eq 'ExecutionRoleArn').OutputValue
$infrastructure = ($outputs | Where-Object OutputKey -eq 'InfrastructureRoleArn').OutputValue
$provider = if ($secretArn) { 'gemini' } else { 'demo' }
$container = @{ image=$image; containerPort=8080; environment=@(@{name='AI_PROVIDER';value=$provider}) }
if ($secretArn) {
  $container.environment += @{name='GEMINI_MODEL';value='gemini-3.8-flash'}
  $container.secrets = @(@{name='GEMINI_API_KEY';valueFrom=$secretArn})
}
$configFile = Join-Path $ProjectRoot ("work\ecs-" + [guid]::NewGuid().ToString('N') + '.json')
try {
  [IO.File]::WriteAllText($configFile, ($container | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
  $service = (Invoke-LifeShieldAws @('ecs','create-express-gateway-service','--region',$Region,'--service-name',$Name,'--execution-role-arn',$execution,'--infrastructure-role-arn',$infrastructure,'--primary-container',"file://$($configFile.Replace('\','/'))",'--health-check-path','/api/health','--scaling-target','minTaskCount=1,maxTaskCount=1','--output','json') | Out-String) | ConvertFrom-Json
  $arn = $service.service.serviceArn
  if (-not $arn) { throw 'ECS did not return a service ARN.' }
  Write-Host "Service created: $arn"
  & $AwsExe ecs monitor-express-gateway-service --region $Region --service-arn $arn
  if ($LASTEXITCODE -ne 0) { throw 'Monitor failed. Check ECS console for the service status.' }
  Invoke-LifeShieldAws @('ecs','describe-express-gateway-service','--region',$Region,'--service-arn',$arn,'--query','service.ingressPaths','--output','json')
} finally {
  if (Test-Path -LiteralPath $configFile) { Remove-Item -LiteralPath $configFile -Force }
}
