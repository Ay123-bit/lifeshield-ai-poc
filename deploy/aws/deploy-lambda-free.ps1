param(
  [string] $Region = 'ap-south-1',
  [ValidatePattern('^[a-z0-9][a-z0-9-]{2,19}$')] [string] $Name = 'lifeshield-poc',
  [string] $AzureApiOrigin = 'https://lifeshield-web-ak2028demo-wp.blackgrass-2e9646ab.centralindia.azurecontainerapps.io'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$AwsWork = Join-Path $ProjectRoot 'work'
$Dist = Join-Path $ProjectRoot 'dist'
$null = New-Item -ItemType Directory -Path $AwsWork -Force
$env:AWS_LOGIN_CACHE_DIRECTORY = Join-Path $AwsWork 'aws-login-cache'
$env:AWS_CONFIG_FILE = Join-Path $AwsWork 'aws-config'
$env:AWS_SHARED_CREDENTIALS_FILE = Join-Path $AwsWork 'aws-credentials'
$env:AWS_DEFAULT_REGION = 'us-east-1'
$env:AWS_PAGER = ''
$env:AWS_MAX_ATTEMPTS = '1'
if (-not (Test-Path -LiteralPath $env:AWS_CONFIG_FILE)) {
  throw 'AWS CLI local profile is not initialized. Sign in with AWS_CONFIG_FILE and AWS_LOGIN_CACHE_DIRECTORY under work.'
}
if (-not (Test-Path -LiteralPath $env:AWS_SHARED_CREDENTIALS_FILE)) {
  New-Item -ItemType File -Path $env:AWS_SHARED_CREDENTIALS_FILE | Out-Null
}
$AwsExe = (Get-Command aws -ErrorAction SilentlyContinue).Source
if (-not $AwsExe) {
  $AwsExe = 'C:\Users\KIIT\AppData\Local\Programs\Amazon\AWSCLIV2\aws.exe'
  if (-not (Test-Path -LiteralPath $AwsExe)) {
    $AwsExe = Join-Path $env:LOCALAPPDATA 'Programs\Amazon\AWSCLIV2\aws.exe'
  }
}
if (-not (Test-Path -LiteralPath $AwsExe)) { throw 'AWS CLI was not found.' }

function Invoke-LifeShieldAws {
  param([string[]] $Arguments)
  $result = & $AwsExe @Arguments
  if ($LASTEXITCODE -ne 0) { throw "AWS command failed: $($Arguments[0]) $($Arguments[1])" }
  return $result
}

$identity = Invoke-LifeShieldAws @('sts','get-caller-identity','--query','Arn','--output','text')
Write-Host "Signed in as $identity"
$plan = (Invoke-LifeShieldAws @('freetier','get-account-plan-state','--region','us-east-1','--output','json') | Out-String) | ConvertFrom-Json
Write-Host "Plan: $($plan.accountPlanType), status: $($plan.accountPlanStatus), remaining credits: $($plan.accountPlanRemainingCredits.amount) $($plan.accountPlanRemainingCredits.unit)"
if ($plan.accountPlanType -ne 'FREE' -or $plan.accountPlanStatus -eq 'EXPIRED') {
  throw 'Safety stop: deployment only runs on a non-expired AWS Free plan. No Lambda resources were created.'
}
if (-not (Test-Path -LiteralPath (Join-Path $Dist 'index.html'))) {
  throw 'dist/index.html is missing. Build the Vue frontend first with npm run build.'
}

$functionName = "$Name-web"
$roleStack = "$Name-lambda-role"
$roleTemplate = Join-Path $ProjectRoot 'infra\aws\lambda-role.yaml'
$null = Invoke-LifeShieldAws @('cloudformation','deploy','--region',$Region,'--stack-name',$roleStack,'--template-file',$roleTemplate,'--capabilities','CAPABILITY_IAM')
$roleArn = Invoke-LifeShieldAws @('cloudformation','describe-stacks','--region',$Region,'--stack-name',$roleStack,'--query',"Stacks[0].Outputs[?OutputKey=='LambdaExecutionRoleArn'].OutputValue | [0]",'--output','text')

$stage = Join-Path $AwsWork ("lambda-package-" + [guid]::NewGuid().ToString('N'))
$archive = "$stage.zip"
$null = New-Item -ItemType Directory -Path $stage -Force
Copy-Item -LiteralPath (Join-Path $ProjectRoot 'backend\lambda_handler.py') -Destination (Join-Path $stage 'lambda_handler.py') -Force
Copy-Item -LiteralPath $Dist -Destination (Join-Path $stage 'dist') -Recurse -Force
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal -Force
Remove-Item -LiteralPath $stage -Recurse -Force
$codeArg = 'fileb://' + $archive.Replace('\','/')
$functionNames = @(Invoke-LifeShieldAws @('lambda','list-functions','--region',$Region,'--query','Functions[].FunctionName','--output','text')) -join ' '
if (($functionNames -split '\s+') -contains $functionName) {
  $null = Invoke-LifeShieldAws @('lambda','update-function-configuration','--region',$Region,'--function-name',$functionName,'--runtime','python3.12','--role',$roleArn,'--handler','lambda_handler.handler','--timeout','120','--memory-size','256','--environment',"Variables={AZURE_ORIGIN=$AzureApiOrigin}")
  $null = Invoke-LifeShieldAws @('lambda','update-function-code','--region',$Region,'--function-name',$functionName,'--zip-file',$codeArg,'--publish')
} else {
  $null = Invoke-LifeShieldAws @('lambda','create-function','--region',$Region,'--function-name',$functionName,'--runtime','python3.12','--role',$roleArn,'--handler','lambda_handler.handler','--timeout','120','--memory-size','256','--architectures','x86_64','--environment',"Variables={AZURE_ORIGIN=$AzureApiOrigin}",'--zip-file',$codeArg,'--publish')
}
Remove-Item -LiteralPath $archive -Force

$urlConfig = & $AwsExe lambda get-function-url-config --region $Region --function-name $functionName --output json 2>$null
if ($LASTEXITCODE -ne 0) {
  $null = Invoke-LifeShieldAws @('lambda','create-function-url-config','--region',$Region,'--function-name',$functionName,'--auth-type','NONE')
}
$policyText = & $AwsExe lambda get-policy --region $Region --function-name $functionName --query Policy --output text 2>$null
$existingStatements = @()
if ($LASTEXITCODE -eq 0 -and $policyText) {
  $policyDocument = ($policyText | Out-String) | ConvertFrom-Json
  $existingStatements = @($policyDocument.Statement | ForEach-Object Sid)
}
if ($existingStatements -notcontains 'PublicFunctionUrlInvokeUrl') {
  $null = Invoke-LifeShieldAws @('lambda','add-permission','--region',$Region,'--function-name',$functionName,'--statement-id','PublicFunctionUrlInvokeUrl','--action','lambda:InvokeFunctionUrl','--principal','*','--function-url-auth-type','NONE')
}
if ($existingStatements -notcontains 'PublicFunctionUrlInvoke') {
  $null = Invoke-LifeShieldAws @('lambda','add-permission','--region',$Region,'--function-name',$functionName,'--statement-id','PublicFunctionUrlInvoke','--action','lambda:InvokeFunction','--principal','*','--invoked-via-function-url')
}
$functionUrl = Invoke-LifeShieldAws @('lambda','get-function-url-config','--region',$Region,'--function-name',$functionName,'--query','FunctionUrl','--output','text')
Write-Host "AWS Free plan HTTPS app: $functionUrl"
Write-Host 'Vue frontend is served by Lambda; /api/* uses the existing Azure Gemini app.'
Write-Host 'No API key was copied to AWS and no paid-plan upgrade was performed.'
