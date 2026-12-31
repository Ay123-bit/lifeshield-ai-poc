# LifeShield on AWS ECS Express Mode

The AWS image bundles the Vue frontend and FastAPI backend into one non-root container. The ECS Express load balancer provides HTTPS. The app adds response security headers and a per-instance rate limit for upload and question requests. This is a PoC and has no end-user authentication. Rate limits are not shared across tasks.

## Account check

From the project root in PowerShell, point the AWS CLI cache and profile at the project work folder, then sign in. This avoids attempting to write the console sign-in cache under the Windows profile directory.

```powershell
$env:AWS_LOGIN_CACHE_DIRECTORY = Join-Path (Get-Location).Path 'work\aws-login-cache'
$env:AWS_CONFIG_FILE = Join-Path (Get-Location).Path 'work\aws-config'
$env:AWS_SHARED_CREDENTIALS_FILE = Join-Path (Get-Location).Path 'work\aws-credentials'
New-Item -ItemType Directory -Path $env:AWS_LOGIN_CACHE_DIRECTORY -Force | Out-Null
aws login
```

Then check access.

```powershell
aws freetier get-account-plan-state --region us-east-1
aws ecs list-clusters --region ap-south-1
aws ec2 describe-vpcs --region ap-south-1 --filters Name=is-default,Values=true
```

The last two commands must succeed. An empty VPC list means the default VPC is missing. The script requires a default VPC with public subnets. If AWS returns `OptInRequired`, `NotSignedUp`, or `SubscriptionRequiredException`, the service subscription is still blocked for the account. Sign in as the AWS account root user and review the account's subscribed services from [AWS Account](https://aws.amazon.com/account/). AWS's [service access guide](https://repost.aws/knowledge-center/error-access-service) says account service subscriptions may need to be updated there. If services remain unavailable, contact AWS Account and Billing Support.

AWS Settings can also offer an irreversible paid plan upgrade. Review its terms before choosing it. ECS, load balancers, ECR, logs and secrets can incur charges. AWS account and billing support is available at no additional charge.

## Free plan deployment

The no-charge route serves the Vue frontend from AWS Lambda Function URL over HTTPS and forwards `/api/*` over HTTPS to the already deployed Azure web app. The Gemini key stays in Azure. It does not need Docker or CodeBuild.

```powershell
npm run build
.\deploy\aws\deploy-lambda-free.ps1
```

The script checks the account plan and stops unless it is on a non-expired Free plan. The Lambda function serves static files with security headers and does not cache API responses. It packages no `.env` or API key. AWS documents Lambda as supported in the new Free Tier experience. Free plan usage has no AWS usage charges while the plan is in effect; the account closes when the plan ends or credits are depleted. Do not upgrade to Paid.

`deploy-ecs-free.ps1` is an alternate single-cloud container route. It requires CodeBuild concurrency quota; this account currently reports zero concurrent builds, so that route cannot start without an AWS quota change. `deploy-static-free.ps1` is an alternate S3/CloudFront route; AWS currently blocks CloudFront distribution creation for this account pending account verification.

## Local Docker deployment

Use a CLI session with the permissions to create ECR repositories, CloudFormation stacks, IAM roles, ECS Express services and associated networking resources. Prefer a role with the required permissions. Docker Desktop must be running.

```powershell
.\deploy\aws\deploy-ecs.ps1
```

The command above only checks access. The deployment script stops if the account plan is `PAID` or expired. AWS Free plan usage is not charged while the Free plan is in effect, but this deployment can consume the plan's credits and the account closes when the plan ends or its credits are depleted. Keep the account on the Free plan and do not choose **Upgrade plan**. AWS documents the Free plan limits and included services [here](https://docs.aws.amazon.com/us_en/awsaccountbilling/latest/aboutv2/free-tier-plans.html).

To create the resources and configure Gemini, run

```powershell
.\deploy\aws\deploy-ecs.ps1 -Deploy -ConfigureGemini
```

The script prompts for the Gemini key with hidden input and stores it in AWS Secrets Manager. Without `-ConfigureGemini`, the app runs in demo mode. The script creates ECS, load balancer, ECR, CloudFormation, and IAM resources and pushes a new image to ECR. These resources can consume Free plan credits. It uses the service name `lifeshield-poc` by default. Choose a different name with `-Name` for a separate deployment.

When ECS reports `ACTIVE`, open the HTTPS endpoint shown in the service ingress output. Check `/api/health`, load the sample policy and ask a question. Confirm `ai_provider` is `gemini` when configured. Inspect the ECS service and its associated resources in the console for costs. Remove the service and its associated resources when finished, then remove the dedicated ECR repository, CloudFormation role stack and secret if no longer needed. Review resource names before deleting anything.

AWS references

- [ECS Express setup](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/express-service-getting-started.html)
- [ECS container secrets](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/specifying-sensitive-data.html)
- [AWS account plan upgrade](https://docs.aws.amazon.com/accounts/latest/reference/upgrade-account.html)
- [Account activation](https://docs.aws.amazon.com/accounts/latest/reference/getting-started.html)
