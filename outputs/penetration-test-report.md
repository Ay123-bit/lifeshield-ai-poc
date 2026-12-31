# LifeShield AI Penetration Assessment

**Assessment date:** 2026-12-31  
**Assessment type:** Authorized, non-destructive PoC security assessment  
**Status:** The replacement deployment is healthy, with private API ingress and a UID 101 web container. Live health, Gemini, rate-limit, HTTPS redirect, security-header, and external API-block checks passed. End-user authentication remains a recommendation before public production use.

## Scope and method

- Reviewed the FastAPI input handling, uploads, AI provider calls, Nginx proxy, container images, dependencies, and Azure deployment configuration.
- Performed live tests against the original public endpoint and the replacement standard workload-profiles deployment.
- Tested health, sample-policy, a fictional Gemini question, rate limiting, HTTP-to-HTTPS redirect, browser security headers, and external reachability of the internal API.
- Did not attempt denial-of-service, credential guessing, destructive uploads, provider-key extraction, or tests against Google or Microsoft services.
- The replacement Azure deployment is in Central India. Its public URL is `https://lifeshield-web-ak2028demo-wp.blackgrass-2e9646ab.centralindia.azurecontainerapps.io`.

## Findings

### F-01 — Internal API was unreachable in the original Express environment

**Severity:** High (availability)  
**Evidence:** The original Express deployment's `/api/health` returned `ERR_TOO_MANY_REDIRECTS`, then `{"error":"Not found"}`.  
**Cause:** The API was configured with internal ingress while the Express environment did not support the required internal service discovery. Microsoft documents Express app-to-app communication as using public app URLs, with internal service discovery unsupported.  
**Remediation and retest:** Deployed a standard Consumption workload-profiles environment with internal service discovery. On the replacement URL, `/api/health` returned `status: ok`, `/api/sample-policy` returned policy text, and a fictional Gemini question returned an answer. A request to the internal API FQDN from outside returned HTTP 404.  
**Status:** Resolved on the replacement deployment. The original Express URL remains broken; use the replacement public URL above.

### F-02 — API requests could consume metered AI-provider capacity

**Severity:** Medium (resource and AI-provider cost abuse)  
**Evidence:** The public web app exposes AI question functionality.  
**Remediation and retest:** Nginx applies a per-client limit of 10 requests per minute with a burst of 5. The live replacement deployment returned HTTP 429 during the rate-limit probe.  
**Status:** Pass for the tested rate limit. Per-IP limits do not provide end-user identity or a global spending cap.

### F-03 — AI data-flow disclosure

**Severity:** Low (privacy transparency)  
**Evidence:** Policy text is sent to the configured model provider when the user asks an AI question.  
**Remediation:** The interface now says policy text is processed in memory and sent to the configured AI provider when AI is used.  
**Status:** Deployed in the replacement web image.

### F-04 — Web container originally ran as root

**Severity:** Medium (container compromise impact)  
**Evidence:** The first replacement web image was built from `nginx:alpine`, which defaults to root, and its Container Apps target port was 80. The backend image explicitly runs as the non-root `app` user.  
**Remediation and retest:** Switched to `nginxinc/nginx-unprivileged:stable-alpine-slim`, explicitly set UID 101, moved Nginx and Container Apps to port 8080, and updated Compose/Azure deployment configuration. The deployed image is `lifeshieldak2028demo.azurecr.io/lifeshield-web:rootless-20261231122808`; the user's deployment output confirmed UID 101. Health, HTTPS, security-header, and rate-limit checks passed after this update.  
**Status:** Pass.

### F-05 — Public app has no end-user authentication

**Severity:** Medium (unauthorized use and cost exposure)  
**Evidence:** Public users can call the Q&A endpoint through the web application without signing in. The API itself remains internal and requires the web-to-API shared secret.  
**Impact:** Per-IP throttling limits simple bursts, but a public user can still use the service and AI-provider allowance; distributed clients can spread requests.  
**Status:** Open recommendation before public production. Add end-user authentication and a provider budget/usage cap before handling sensitive documents or offering the app publicly.

## Controls verified on the replacement deployment

- Standard Consumption workload-profiles environment (`environmentMode: WorkloadProfiles`).
- API ingress is internal; web ingress is external. Direct external access to the API returned HTTP 404.
- API requires the web-to-API token; both apps reference Container Apps secrets. Secret values were not printed.
- HTTP requests to the public web URL redirect with HTTP 301 to HTTPS.
- HTTPS web responses include HSTS, CSP, X-Content-Type-Options, X-Frame-Options, Referrer-Policy, Permissions-Policy, and Cross-Origin-Resource-Policy.
- ACR admin login is disabled; images use the existing managed identity.
- Health, sample-policy, and Gemini question routes passed; rate-limit test observed HTTP 429.
- API image runs as non-root. The web image is `rootless-20261231122808`, runs as UID 101, and listens on port 8080.

## Remaining risk

The public PoC has no end-user sign-in. Before accepting sensitive documents or offering the service broadly, add user authentication and provider usage/budget controls. Current per-IP throttling does not provide those controls.

This is a PoC-level assessment, not a certification or a substitute for an independent third-party penetration test.

**Architecture reference:** [Azure Container Apps Express overview](https://learn.microsoft.com/en-us/azure/container-apps/express-overview) documents Express app-to-app communication and its lack of internal service discovery. The [managed-environment Bicep reference](https://learn.microsoft.com/en-us/azure/templates/microsoft.app/managedenvironments) documents the `WorkloadProfiles` mode and Consumption profile.
