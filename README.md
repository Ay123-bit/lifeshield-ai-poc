# LifeShield AI

A small life-insurance policy explainer PoC. The Vue 3 frontend uploads a text-based PDF or TXT policy; the Python API extracts and sends policy text to a configured generative AI provider. Answers are instructed to stay grounded in the supplied document. Without provider credentials, a labelled keyword-based demo answers from the sample policy.

> The included Sunrise Secure policy is fictional. This is a learning/demo app, not insurance advice or a real policy service.

## What this demonstrates

- **JavaScript / Vue.js:** responsive chat interface, document upload, interactive Q&A, source excerpts, loading and error states.
- **Python:** FastAPI API, PDF/text extraction, request validation, provider integration, simple offline demo behavior.
- **Generative AI:** Google AI Studio (Gemini), Azure OpenAI, or OpenAI-compatible chat completions; provider secrets remain on the API server.
- **Data science and machine learning:** policy clauses are cleaned, segmented, classified with a small supervised Multinomial Naive Bayes model trained on synthetic examples, then summarized with category counts and shares. Uploaded policy text is analyzed in memory and is never added to model training.
- **Cloud-ready packaging:** separate frontend and backend Docker images, Compose for local orchestration, and deployment notes for Azure and AWS.

## Run locally

Requirements: Node.js 20+, Python 3.11+.

Terminal 1, from the project root:

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
python -m uvicorn backend.main:app --reload --port 8000
```

Terminal 2:

```powershell
npm install
npm run dev
```

Open http://localhost:5173. Vite forwards `/api` calls to the local Python API.

## Enable real AI

Create a local `.env` file from `.env.example`. Add your Google AI Studio key after `GEMINI_API_KEY=`. Keep `.env` private and out of git. Restart the Python API after editing the file.

```dotenv
AI_PROVIDER=gemini
GEMINI_API_KEY=YOUR-GOOGLE-AI-STUDIO-KEY
GEMINI_MODEL=gemini-3.8-flash
```

For Azure OpenAI or OpenAI, replace these with the relevant settings in `.env.example`. Docker Compose reads `.env` automatically.

## Run with Docker

```powershell
docker compose up --build
```

Open http://localhost:8080. The API is also available at http://localhost:8000/docs. Add provider settings to `.env` before running Compose to use real model responses; otherwise the app identifies its responses as Demo mode.

## Azure deployment starter

Two Azure paths are available. For the student's free app tier, use **Free F1 App Service** below. The Container Apps option uses Azure Container Apps, Azure Container Registry Standard, a user-assigned managed identity for image pulls, Log Analytics, an externally reachable web app, and an API app with **internal-only ingress**. Nginx forwards `/api` to that internal API. Container Apps secrets are used for the Gemini key; the deploy script asks before sending it to the named API app. If you skip that prompt, Azure runs the demo mode and no Gemini key is uploaded.

Requirements: an Azure subscription and a signed-in Azure CLI. The project includes a portable Azure CLI under `work/azure-cli`; the deployment script finds it automatically. Choose a short unique lowercase/digit suffix (5–11 chars).

```powershell
$env:AZURE_CONFIG_DIR = Join-Path (Resolve-Path work).Path 'azure-config'
.\work\azure-cli\bin\az.cmd login
.\work\azure-cli\bin\az.cmd account set --subscription "YOUR-SUBSCRIPTION-ID"
.\deploy\azure\deploy-free.ps1 -ResourceGroup "rg-lifeshield-demo" -Location "centralindia" -Suffix "ak2028demo"
```

The F1 script packages the Vue `dist` folder and FastAPI backend into a ZIP, then prints the web URL. It uses the free App Service plan (60 CPU minutes/day) and demo mode until an AI key is deliberately configured. It is intended for learning demos, not production. [App Service Linux pricing](https://azure.microsoft.com/en-us/pricing/details/app-service/linux/) lists F1 as free.

### ACR path when Azure Tasks are blocked

Some Azure for Students subscriptions block ACR Tasks. Build and push images with local Docker instead, then finish the Container Apps deployment with `-ImagesAlreadyPushed`. Do this from the project root in a PowerShell session where Docker Desktop is running:

```powershell
$env:AZURE_CONFIG_DIR = Join-Path (Get-Location).Path 'work\azure-config'
$acr = 'lifeshieldak2028demo'
$server = "$acr.azurecr.io"
& '.\work\azure-cli\bin\az.cmd' acr login --name $acr
docker build --file backend/Dockerfile --tag "$server/lifeshield-api:latest" .
docker push "$server/lifeshield-api:latest"
docker build --file Dockerfile --tag "$server/lifeshield-web:latest" .
docker push "$server/lifeshield-web:latest"
.\deploy\azure\deploy.ps1 -ResourceGroup 'rg-lifeshield-demo' -Location 'centralindia' -Suffix 'ak2028demo' -ImagesAlreadyPushed
```

The `.dockerignore` excludes `.env` and local secrets from Docker build contexts. The deploy script keeps Gemini in demo mode unless you explicitly answer `YES` and enter the key at its prompt.

The separate Container Apps path can use student credit or incur charges outside free grants. Review the target subscription and resource group before running it. To remove the demo resources later:

```powershell
az group delete --name "rg-lifeshield-demo" --yes --no-wait
```

### Repair an Express environment deployment

Azure Container Apps Express environments do not provide internal service discovery. If the existing apps were created in Express mode, the internal API and web proxy may not communicate. The migration script below creates a standard Consumption workload-profiles environment and deploys the currently deployed hardened images there. It keeps the API internal, verifies health/sample-policy/question routes and probes the rate limit, and leaves the old apps in place for rollback. It prints a new public web URL because Container Apps hostnames are tied to their environment. If AI is configured, the script asks for the provider key again because Azure does not allow a stored Container Apps secret to be read back.

```powershell
.\deploy\azure\migrate-workload-profile.ps1 -Suffix 'ak2028demo' -ResourceGroup 'rg-lifeshield-demo' -Location 'centralindia'
```

The new environment and app replicas can use Azure for Students credit or incur charges outside available grants. The old apps remain untouched until the new URL and tests have been reviewed.

The web container uses NGINX Unprivileged and listens on port 8080. After migrating, rebuild and deploy that rootless web image with:

```powershell
.\deploy\azure\deploy-rootless-web.ps1 -Suffix 'ak2028demo' -ResourceGroup 'rg-lifeshield-demo'
```

This requires Docker Desktop to be running and the local Docker CLI to have access to its engine.

## Multi-cloud deployment shape

Use the same two containers in both clouds. Keep the API private to the web service where possible, set secrets through the cloud secret manager, and expose only HTTPS ingress. Configure the API's environment variables in the container service rather than baking credentials into an image.

| Component | Azure path | AWS path |
| --- | --- | --- |
| Vue/Nginx web container | Azure Container Apps (public ingress) | Lambda Function URL (Vue static bundle) |
| FastAPI / AI API | Azure Container Apps (internal ingress) | Azure API proxied over HTTPS by Lambda |
| Secrets | Container Apps secrets / Key Vault | Gemini key remains in Azure Container Apps secrets |
| Model | Gemini or another configured provider | Gemini through the Azure API |

For the deployed AWS Free plan demo, build the Vue bundle with `npm run build` and run `deploy/aws/deploy-lambda-free.ps1`. It serves the frontend with an HTTPS Lambda Function URL and proxies `/api/*` to the existing Azure web app. The Gemini key stays in Azure. The script refuses to deploy unless AWS reports an active Free plan. AWS Free plan eligibility and duration can change; review the current plan before deployment.

To deploy policy analytics and ML updates to the existing Azure API app, make sure Docker Desktop is running and the Azure CLI is signed into the intended subscription, then run `deploy/azure/deploy-analytics-api.ps1`. It updates the existing API Container App and checks `/api/analyze-policy`; it does not create new Azure resources. The frontend must also be rebuilt and redeployed so the **Analyze clauses** control appears in the hosted UI.

## API overview

- `GET /api/health` — status and active provider mode.
- `GET /api/sample-policy` — fictional sample document.
- `POST /api/extract` — multipart `.pdf` or `.txt` upload, up to 5 MB.
- `POST /api/ask` — JSON `{ "question", "policy_text", "history" }`.
- `POST /api/analyze-policy` — JSON `{ "policy_text" }`; returns clause labels, confidence estimates, counts and category shares.

## Current PoC limits

- PDF text extraction only; scanned/image PDFs need OCR.
- Demo mode uses keyword overlap, not an AI model, and is for UX demonstration.
- The API currently accepts up to 50,000 characters per policy and keeps no persistent document store.
- Clause labels are an educational prototype trained on a small synthetic sample set. Review results against the issued contract; they are not underwriting, eligibility, or financial decisions.
- Add authentication, rate limits, audit/log redaction, malware scanning, and stronger document-grounding evaluation before handling real customer data.
