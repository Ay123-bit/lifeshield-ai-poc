param(
  [string] $Region = 'ap-south-1',
  [string] $Name = 'lifeshield-poc',
  [string] $AzureApiOrigin = 'lifeshield-web-ak2028demo-wp.blackgrass-2e9646ab.centralindia.azurecontainerapps.io'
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
if (-not (Test-Path -LiteralPath (Join-Path $Dist 'index.html'))) {
  throw 'dist/index.html is missing. Build the Vue frontend before deployment.'
}

$account = Invoke-LifeShieldAws @('sts','get-caller-identity','--query','Account','--output','text')
$suffix = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
$bucket = "$Name-static-$account-$suffix"
$domain = "$bucket.s3.$Region.amazonaws.com"

$bucketArgs = @('s3api','create-bucket','--bucket',$bucket,'--region',$Region,'--output','json')
if ($Region -ne 'us-east-1') { $bucketArgs += @('--create-bucket-configuration',"LocationConstraint=$Region") }
$null = Invoke-LifeShieldAws $bucketArgs
$null = Invoke-LifeShieldAws @('s3api','put-public-access-block','--bucket',$bucket,'--region',$Region,'--public-access-block-configuration','BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true')
$null = Invoke-LifeShieldAws @('s3api','put-bucket-encryption','--bucket',$bucket,'--region',$Region,'--server-side-encryption-configuration','{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}')
$null = Invoke-LifeShieldAws @('s3','sync',$Dist,"s3://$bucket/",'--region',$Region,'--only-show-errors')
$null = Invoke-LifeShieldAws @('s3','cp',(Join-Path $Dist 'index.html'),"s3://$bucket/index.html",'--region',$Region,'--content-type','text/html; charset=utf-8','--cache-control','no-cache, no-store, must-revalidate','--only-show-errors')

$oacConfig = @{
  Name = "$Name-oac-$suffix"
  Description = 'Signed private S3 origin for the LifeShield static PoC.'
  SigningProtocol = 'sigv4'
  SigningBehavior = 'always'
  OriginAccessControlOriginType = 's3'
}
$oacFile = Join-Path $AwsWork "oac-$suffix.json"
[IO.File]::WriteAllText($oacFile, ($oacConfig | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
$oacId = Invoke-LifeShieldAws @('cloudfront','create-origin-access-control','--origin-access-control-config',"file://$($oacFile.Replace('\','/'))",'--query','OriginAccessControl.Id','--output','text')
Remove-Item -LiteralPath $oacFile -Force

$distributionConfig = @{
  CallerReference = [guid]::NewGuid().ToString('N')
  Comment = 'LifeShield PoC static web on AWS Free plan; API forwarded to the existing Azure app.'
  Enabled = $true
  DefaultRootObject = 'index.html'
  HttpVersion = 'http2and3'
  IsIPV6Enabled = $true
  PriceClass = 'PriceClass_100'
  Origins = @{
    Quantity = 2
    Items = @(
      @{
        Id = 'lifeshield-private-s3'
        DomainName = $domain
        OriginAccessControlId = $oacId
        S3OriginConfig = @{ OriginAccessIdentity = '' }
      },
      @{
        Id = 'lifeshield-azure-api'
        DomainName = $AzureApiOrigin
        CustomOriginConfig = @{
          HTTPPort = 80
          HTTPSPort = 443
          OriginProtocolPolicy = 'https-only'
          OriginSslProtocols = @{ Quantity = 1; Items = @('TLSv1.2') }
          OriginReadTimeout = 120
          OriginKeepaliveTimeout = 5
        }
      }
    )
  }
  DefaultCacheBehavior = @{
    TargetOriginId = 'lifeshield-private-s3'
    ViewerProtocolPolicy = 'redirect-to-https'
    AllowedMethods = @{ Quantity = 3; Items = @('GET','HEAD','OPTIONS') }
    CachePolicyId = '658327ea-f89d-4fab-a63d-7e88639e58f6'
    ResponseHeadersPolicyId = '67f7725c-6f97-4210-82c7-5512b31e9d03'
    Compress = $true
  }
  CacheBehaviors = @{
    Quantity = 1
    Items = @(@{
      PathPattern = '/api/*'
      TargetOriginId = 'lifeshield-azure-api'
      ViewerProtocolPolicy = 'redirect-to-https'
      AllowedMethods = @{ Quantity = 7; Items = @('GET','HEAD','OPTIONS','PUT','POST','PATCH','DELETE') }
      CachePolicyId = '413f65f1-1c25-4ea1-a7a7-4ecb0bd4c9bf'
      OriginRequestPolicyId = 'b689b0a8-53d0-40ab-baf2-68738e2966ac'
      Compress = $true
    })
  }
  CustomErrorResponses = @{ Quantity = 0 }
  Restrictions = @{ GeoRestriction = @{ RestrictionType = 'none'; Quantity = 0 } }
  ViewerCertificate = @{ CloudFrontDefaultCertificate = $true; MinimumProtocolVersion = 'TLSv1.2_2021'; SSLSupportMethod = 'sni-only' }
}
$distributionFile = Join-Path $AwsWork "distribution-$suffix.json"
[IO.File]::WriteAllText($distributionFile, ($distributionConfig | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
$distribution = (Invoke-LifeShieldAws @('cloudfront','create-distribution','--distribution-config',"file://$($distributionFile.Replace('\','/'))",'--output','json') | Out-String) | ConvertFrom-Json
Remove-Item -LiteralPath $distributionFile -Force
$distributionId = $distribution.Distribution.Id
$distributionArn = $distribution.Distribution.ARN
$cloudFrontDomain = $distribution.Distribution.DomainName
if (-not $distributionId -or -not $distributionArn -or -not $cloudFrontDomain) { throw 'CloudFront did not return a complete distribution record.' }

$bucketPolicy = @{
  Version = '2012-10-17'
  Statement = @(@{
    Sid = 'AllowOnlyThisCloudFrontDistribution'
    Effect = 'Allow'
    Principal = @{ Service = 'cloudfront.amazonaws.com' }
    Action = 's3:GetObject'
    Resource = "arn:aws:s3:::$bucket/*"
    Condition = @{ StringEquals = @{ 'AWS:SourceArn' = $distributionArn } }
  })
}
$policyFile = Join-Path $AwsWork "bucket-policy-$suffix.json"
[IO.File]::WriteAllText($policyFile, ($bucketPolicy | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
$null = Invoke-LifeShieldAws @('s3api','put-bucket-policy','--bucket',$bucket,'--region',$Region,'--policy',"file://$($policyFile.Replace('\','/'))")
Remove-Item -LiteralPath $policyFile -Force

Write-Host "CloudFront distribution: $distributionId ($cloudFrontDomain)"
$deadline = [DateTime]::UtcNow.AddMinutes(25)
do {
  Start-Sleep -Seconds 15
  $status = Invoke-LifeShieldAws @('cloudfront','get-distribution','--id',$distributionId,'--query','Distribution.Status','--output','text')
  Write-Host "CloudFront status: $status"
} while ($status -ne 'Deployed' -and [DateTime]::UtcNow -lt $deadline)
if ($status -ne 'Deployed') { throw "CloudFront distribution did not finish deployment. Check distribution $distributionId." }

$url = "https://$cloudFrontDomain"
Write-Host "AWS static frontend: $url"
Write-Host "API origin: Azure Container Apps (Gemini key remains in Azure)."
Write-Host "Plan remains Free; no paid plan upgrade was performed."
