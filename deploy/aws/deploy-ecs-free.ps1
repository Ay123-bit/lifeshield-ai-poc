param(
  [string] $Region = 'ap-south-1',
  [ValidatePattern('^[a-z0-9][a-z0-9-]{2,19}$')] [string] $Name = 'lifeshield-poc'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$AwsWork = Join-Path $ProjectRoot 'work'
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
if (-not $AwsExe) { $AwsExe = Join-Path $env:LOCALAPPDATA 'Programs\Amazon\AWSCLIV2\aws.exe' }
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
  throw 'Safety stop: deployment only runs on a non-expired AWS Free plan. No resources were created.'
}

$null = Invoke-LifeShieldAws @('ecs','list-clusters','--region',$Region,'--output','json')
$vpcs = (Invoke-LifeShieldAws @('ec2','describe-vpcs','--region',$Region,'--filters','Name=is-default,Values=true','--output','json') | Out-String) | ConvertFrom-Json
if (-not $vpcs.Vpcs.Count) { throw "No default VPC in $Region. No resources were created." }

$account = Invoke-LifeShieldAws @('sts','get-caller-identity','--query','Account','--output','text')
$registry = "$account.dkr.ecr.$Region.amazonaws.com"
$repositoryArn = "arn:aws:ecr:$Region`:$account`:repository/$Name"
$repositoryNames = @(Invoke-LifeShieldAws @('ecr','describe-repositories','--region',$Region,'--query','repositories[].repositoryName','--output','text')) -join ' '
if (($repositoryNames -split '\s+') -notcontains $Name) {
  $null = Invoke-LifeShieldAws @('ecr','create-repository','--repository-name',$Name,'--region',$Region,'--image-scanning-configuration','scanOnPush=true','--output','json')
}

# Package only the app build inputs. In particular, .env, work/, local CLI profiles, and secrets are excluded.
$buildId = [guid]::NewGuid().ToString('N')
$stage = Join-Path $AwsWork "codebuild-source-$buildId"
$archive = Join-Path $AwsWork "codebuild-source-$buildId.zip"
$null = New-Item -ItemType Directory -Path $stage -Force
foreach ($relativePath in @('Dockerfile.aws','requirements.txt','package.json','package-lock.json','index.html','vite.config.js','backend\main.py','backend\aws_app.py')) {
  $destination = Join-Path $stage $relativePath
  $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force
  Copy-Item -LiteralPath (Join-Path $ProjectRoot $relativePath) -Destination $destination -Force
}
Copy-Item -LiteralPath (Join-Path $ProjectRoot 'src') -Destination (Join-Path $stage 'src') -Recurse -Force
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal -Force
Remove-Item -LiteralPath $stage -Recurse -Force

$sourceBucket = "lifeshield-src-$account-$buildId"
$sourceKey = 'lifeshield-source.zip'
$bucketArgs = @('s3api','create-bucket','--bucket',$sourceBucket,'--region',$Region,'--output','json')
if ($Region -ne 'us-east-1') { $bucketArgs += @('--create-bucket-configuration',"LocationConstraint=$Region") }
$null = Invoke-LifeShieldAws $bucketArgs
$null = Invoke-LifeShieldAws @('s3api','put-public-access-block','--bucket',$sourceBucket,'--region',$Region,'--public-access-block-configuration','BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true')
$null = Invoke-LifeShieldAws @('s3api','put-bucket-encryption','--bucket',$sourceBucket,'--region',$Region,'--server-side-encryption-configuration','{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}')
$null = Invoke-LifeShieldAws @('s3','cp',$archive,"s3://$sourceBucket/$sourceKey",'--region',$Region,'--sse','AES256','--only-show-errors')
Remove-Item -LiteralPath $archive -Force

$buildRoleStack = "$Name-build-role"
$buildRoleTemplate = Join-Path $ProjectRoot 'infra\aws\codebuild-role.yaml'
$null = Invoke-LifeShieldAws @('cloudformation','deploy','--region',$Region,'--stack-name',$buildRoleStack,'--template-file',$buildRoleTemplate,'--capabilities','CAPABILITY_IAM','--parameter-overrides',"ECRRepositoryArn=$repositoryArn","SourceBucketArn=arn:aws:s3:::$sourceBucket","SourceObjectArn=arn:aws:s3:::$sourceBucket/$sourceKey")
$buildRoleArn = Invoke-LifeShieldAws @('cloudformation','describe-stacks','--region',$Region,'--stack-name',$buildRoleStack,'--query',"Stacks[0].Outputs[?OutputKey=='CodeBuildRoleArn'].OutputValue | [0]",'--output','text')

$tag = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
$image = "$registry/${Name}:$tag"
$buildProjectName = "$Name-build-$tag"
$buildSpec = @'
version: 0.2
phases:
  pre_build:
    commands:
      - aws ecr get-login-password --region "$AWS_DEFAULT_REGION" | docker login --username AWS --password-stdin "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_DEFAULT_REGION.amazonaws.com"
  build:
    commands:
      - docker build --platform linux/amd64 -f Dockerfile.aws -t "$IMAGE_URI" .
      - docker push "$IMAGE_URI"
'@
$projectInput = @{
  name = $buildProjectName
  source = @{ type = 'S3'; location = "$sourceBucket/$sourceKey"; buildspec = $buildSpec }
  artifacts = @{ type = 'NO_ARTIFACTS' }
  environment = @{
    type = 'LINUX_CONTAINER'
    image = 'aws/codebuild/standard:7.0'
    computeType = 'BUILD_GENERAL1_SMALL'
    privilegedMode = $true
    imagePullCredentialsType = 'CODEBUILD'
    environmentVariables = @(@{name='IMAGE_URI';value=$image;type='PLAINTEXT'})
  }
  serviceRole = $buildRoleArn
  timeoutInMinutes = 25
  queuedTimeoutInMinutes = 5
  logsConfig = @{ cloudWatchLogs = @{ status = 'ENABLED'; groupName = "/aws/codebuild/$buildProjectName" } }
}
$projectFile = Join-Path $AwsWork "codebuild-project-$buildId.json"
[IO.File]::WriteAllText($projectFile, ($projectInput | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
$null = Invoke-LifeShieldAws @('codebuild','create-project','--region',$Region,'--cli-input-json',"file://$($projectFile.Replace('\','/'))")
Remove-Item -LiteralPath $projectFile -Force
$build = (Invoke-LifeShieldAws @('codebuild','start-build','--region',$Region,'--project-name',$buildProjectName,'--query','build.id','--output','text')).Trim()
Write-Host "Remote Free plan build started: $build"
$deadline = [DateTime]::UtcNow.AddMinutes(30)
do {
  Start-Sleep -Seconds 12
  $status = Invoke-LifeShieldAws @('codebuild','batch-get-builds','--region',$Region,'--ids',$build,'--query','builds[0].buildStatus','--output','text')
  Write-Host "CodeBuild status: $status"
} while ($status -eq 'IN_PROGRESS' -and [DateTime]::UtcNow -lt $deadline)
if ($status -ne 'SUCCEEDED') { throw "Remote image build ended with status '$status'. Check CodeBuild project '$buildProjectName' in $Region." }
Write-Host "Container image pushed: $image"

$roleStack = "$Name-roles"
$roleTemplate = Join-Path $ProjectRoot 'infra\aws\roles.yaml'
$null = Invoke-LifeShieldAws @('cloudformation','deploy','--region',$Region,'--stack-name',$roleStack,'--template-file',$roleTemplate,'--capabilities','CAPABILITY_IAM','--parameter-overrides','GeminiSecretArn=')
$outputs = (Invoke-LifeShieldAws @('cloudformation','describe-stacks','--region',$Region,'--stack-name',$roleStack,'--query','Stacks[0].Outputs','--output','json') | Out-String) | ConvertFrom-Json
$executionRole = ($outputs | Where-Object OutputKey -eq 'ExecutionRoleArn').OutputValue
$infrastructureRole = ($outputs | Where-Object OutputKey -eq 'InfrastructureRoleArn').OutputValue
$container = @{ image=$image; containerPort=8080; environment=@(@{name='AI_PROVIDER';value='demo'}) }
$configFile = Join-Path $AwsWork "ecs-$buildId.json"
[IO.File]::WriteAllText($configFile, ($container | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
try {
  $service = (Invoke-LifeShieldAws @('ecs','create-express-gateway-service','--region',$Region,'--service-name',$Name,'--execution-role-arn',$executionRole,'--infrastructure-role-arn',$infrastructureRole,'--primary-container',"file://$($configFile.Replace('\','/'))",'--health-check-path','/api/health','--scaling-target','minTaskCount=1,maxTaskCount=1','--output','json') | Out-String) | ConvertFrom-Json
  $serviceArn = $service.service.serviceArn
  if (-not $serviceArn) { throw 'ECS did not return a service ARN.' }
  Write-Host "Service created: $serviceArn"
  Invoke-LifeShieldAws @('ecs','monitor-express-gateway-service','--region',$Region,'--service-arn',$serviceArn)
  Invoke-LifeShieldAws @('ecs','describe-express-gateway-service','--region',$Region,'--service-arn',$serviceArn,'--query','service.ingressPaths','--output','json')
} finally {
  if (Test-Path -LiteralPath $configFile) { Remove-Item -LiteralPath $configFile -Force }
}
