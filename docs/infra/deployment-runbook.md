# Azure Deployment Runbook — Invoice Management API

> **Who is this for?** Anyone deploying the Invoice Management API to Azure — from absolute beginners to experienced developers.
> **By the end of this runbook**, you'll have a working API running in Azure, regardless of which deployment path you choose.

---

## Table of Contents

1. [Before You Begin](#1-before-you-begin)
2. [One-Time Setup](#2-one-time-setup)
3. [Choose Your Deployment Path](#3-choose-your-deployment-path)
4. [Path A: Quick Deploy with `azd up`](#4-path-a-quick-deploy-with-azd-up)
5. [Path B: Manual Deploy with Bicep](#5-path-b-manual-deploy-with-bicep)
6. [Path C: Fully Manual Deploy with Raw `az` CLI](#6-path-c-fully-manual-deploy-with-raw-az-cli)
7. [Verify Your Deployment](#7-verify-your-deployment)
8. [Post-Deployment Configuration](#8-post-deployment-configuration)
9. [Multi-Environment Setup](#9-multi-environment-setup)
10. [CI/CD Pipeline Setup](#10-cicd-pipeline-setup)
11. [Production Graduation Steps](#11-production-graduation-steps)
12. [Troubleshooting & Cleanup](#12-troubleshooting--cleanup)
13. [Quick Reference Card](#13-quick-reference-card)

---

## 1. Before You Begin

### 1.1 What You Need

| Requirement | Why | How to Get It |
|---|---|---|
| **Azure subscription** | Azure is where everything runs | [Sign up at azure.com/free](https://azure.microsoft.com/free/) — $200 free credit for 30 days |
| **A machine** (Mac, Windows, Linux) | To run CLI commands | Any machine with terminal access and admin rights |
| **~30 minutes** | For your first deployment | Subsequent deploys are faster |
| **~$5-8/month** | Azure costs for a dev environment (scale-to-zero when idle) | See Section 1.5 |

> **💡 You don't need a credit card for the free tier sign-up.** The free $200 credit covers several months of the dev setup described here.

### 1.2 Install Required Tools

#### macOS (Homebrew)

```bash
# Install Homebrew if you don't have it
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Install Azure CLI
brew install azure-cli

# Install Azure Developer CLI
brew install azd

# Install Docker Desktop (required for building container images)
brew install --cask docker

# Install .NET 10 SDK
brew install --cask dotnet-sdk
```

#### Windows (winget)

```powershell
# Install Azure CLI
winget install Microsoft.AzureCLI

# Install Azure Developer CLI
winget install Microsoft.AzD

# Install Docker Desktop
winget install Docker.DockerDesktop

# Install .NET 10 SDK
winget install Microsoft.DotNet.SDK.10
```

#### Linux (Ubuntu/Debian)

```bash
# Azure CLI
curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash

# Azure Developer CLI
curl -fsSL https://aka.ms/install-azd.sh | bash

# Docker (use your distro's package manager)
sudo apt-get update && sudo apt-get install -y docker.io

# .NET 10 SDK
# See: https://learn.microsoft.com/dotnet/core/install/linux-ubuntu
```

#### Verify Everything Is Installed

Run these commands. Every one should print a version number:

```bash
az version          # Azure CLI — should show 2.x
azd version         # Azure Developer CLI — should show 1.x
docker --version    # Docker
dotnet --version    # .NET SDK — should show 10.0.x
```

### 1.3 Sign in to Azure

```bash
# Opens a browser window for you to log in
az login

# See which subscription is active
az account show --output table

# (Optional) Switch to a different subscription
az account set --subscription "Your Subscription Name"

# List all subscriptions you have access to
az account list --output table
```

> **What does `az login` do?** It authenticates you with Azure and caches a token on your machine. All subsequent `az` commands use this token. The token expires after a few hours — if commands start failing with auth errors, run `az login` again.

### 1.4 Understand the Project Layout

Before deploying, open a terminal and navigate to the **root of the repository**:

```bash
cd /path/to/invoice-management
```

All commands in this runbook assume you're at the repo root. Here's what matters for deployment:

```
invoice-management/
├── azure.yaml                  # Tells azd where to find the AppHost project
├── infra/                      # Infrastructure as Code (Bicep templates)
│   ├── main.bicep              # Orchestrator — deploys everything
│   ├── network.bicep           # Virtual Network + subnets
│   ├── sql-container.bicep     # Storage for SQL Server container
│   ├── modules/                # Individual Azure service modules
│   │   ├── managed-identity.bicep
│   │   ├── app-insights.bicep
│   │   ├── container-registry.bicep
│   │   ├── key-vault.bicep
│   │   ├── aca-environment.bicep
│   │   ├── service-bus.bicep   # FUTURE — commented out
│   │   └── redis.bicep         # FUTURE — commented out
│   └── parameters/             # Environment-specific settings
│       ├── dev.parameters.json
│       ├── staging.parameters.json
│       └── prod.parameters.json
└── backend/
    └── src/
        ├── InvoiceManagement.AppHost/  # .NET Aspire project — defines the app topology
        └── InvoiceManagement.Api/     # The API itself
```

### 1.5 Cost Expectations

> **See `docs/infra/azure-production-thinking.md` Section 7 for the full cost breakdown.**

| Environment | Monthly Cost | What's Deployed |
|---|---|---|
| **Dev** (what you'll deploy now) | **~$5-8** | ACA scale-to-zero, SQL Server container, ACR Basic, Key Vault |
| **Staging** | **~$5-8** | Same as dev, separate environment |
| **Full Production** | **~$720-750** | Azure SQL Database, Service Bus, Redis, Private Endpoints, always-on ACA |

**Dev costs are near zero** because:
- Azure Container Apps **scale to zero** when idle (nights/weekends = $0)
- SQL Server runs as a container (no Azure SQL Database charge)
- Log Analytics has a 1GB/month free tier
- Key Vault is practically free at low volume

---

## 2. One-Time Setup

These steps only need to be done **once per Azure subscription**. Skip them if you've already done them.

### 2.1 Register Azure Resource Providers

Azure subscriptions start with many services disabled. You must "register" (enable) the ones you need:

```bash
# Register all required providers (each takes ~1-3 minutes)
az provider register --namespace Microsoft.App
az provider register --namespace Microsoft.OperationalInsights
az provider register --namespace Microsoft.ContainerRegistry
az provider register --namespace Microsoft.KeyVault
az provider register --namespace Microsoft.Sql
az provider register --namespace Microsoft.Storage
az provider register --namespace Microsoft.Network
az provider register --namespace Microsoft.ManagedIdentity
az provider register --namespace Microsoft.Insights
```

**Check registration status** — wait until all show `Registered`:

```bash
az provider list --query "[?registrationState=='Registered'].namespace" --output table
```

> **If a namespace isn't in the list**, it's still registering. Run the command again after 2 minutes. Registration can take up to 5 minutes per namespace.

### 2.2 Understand `azd init`

The `azure.yaml` file at the repo root was generated by running:

```bash
azd init --project-path backend
```

This command reads `backend/src/InvoiceManagement.AppHost/AppHost.cs` (which defines the API + SQL Server + Seq) and auto-generates Bicep templates under `infra/`.

**These generated files are already committed** to the repository. You do **not** need to run `azd init` unless you modify `AppHost.cs` (e.g., add Redis, Service Bus, or change the SQL Server setup).

> **For learning:** If you want to understand how `azd init` works, read `docs/infra/beginners-guide.md` Section 7.3.

### 2.3 Set Your Default Azure Region

```bash
# The project uses centralindia by default. You can change this.
az configure --defaults location=centralindia
```

> **Region availability:** Not all Azure services are available in all regions. `centralindia` supports all services used in this project. If you change the region, verify availability:
> ```bash
> az provider show --namespace Microsoft.App \
>   --query "resourceTypes[?resourceType=='managedEnvironments'].locations"
> ```

---

## 3. Choose Your Deployment Path

This runbook offers **three paths** to deploy. Choose based on your goal:

| | Path A | Path B | Path C |
|---|---|---|---|
| **Method** | `azd up` (1 command) | Bicep templates (`az deployment`) | Raw `az` CLI (~20 commands) |
| **Time** | ~5-10 min | ~15-20 min | ~30-45 min |
| **Best for** | Quick first deploy | Control, idempotent, GitOps | **Deep learning** |
| **What you learn** | How `azd` orchestrates everything | How Bicep modules wire together | Every Azure resource, how they connect, what each one costs |
| **Reusability** | ✅ Re-run `azd up` | ✅ Re-run deployment | ❌ Manual — no idempotency |
| **CI/CD ready** | ✅ `azd pipeline config` | ✅ GitHub Actions | ❌ Not suitable for pipelines |

**Recommendation for first-timers:**
1. Start with **Path A** to see it work end-to-end (~5 min)
2. Then do **Path C** step by step to deeply understand every resource (~30 min)
3. Use **Path B** for all subsequent deploys and in CI/CD

All three paths deploy to the same resource group: `rg-invoice-dev`.

---

## 4. Path A: Quick Deploy with `azd up`

> **Goal:** Get the API running in Azure with a single command.

### 4.1 Create and Select the Dev Environment

```bash
# Creates a new environment called "dev" (stores settings in .azure/dev/)
azd env new dev

# Select it as the active environment
azd env select dev
```

### 4.2 Deploy Everything

```bash
azd up
```

**What happens when you run `azd up`:**

```
Phase 1: Provision Infrastructure (~3-5 min)
  ├── Creates Resource Group: rg-invoice-dev
  ├── Deploys main.bicep → VNet, Managed Identity, App Insights,
  │                         ACR, Key Vault, Storage, ACA Environment
  └── Outputs: resource IDs, connection strings, URLs

Phase 2: Build (~2-3 min)
  ├── dotnet publish /t:PublishContainer
  └── Produces: Docker image with the API

Phase 3: Deploy (~1-2 min)
  ├── Pushes Docker image to ACR
  ├── Creates Container App (invoice-api)
  ├── Runs migrator job (one-shot EF migrations)
  └── Activates revision with traffic
```

### 4.3 What You Get

When `azd up` finishes, you'll see output like:

```
Deploying services (azd deploy)

  Deploying service app (ContainerApp)
  Application url: https://api.gray-mushroom-abc12345.centralindia.azurecontainerapps.io
  ...
  (✓) Done: Deploying service app
```

**That URL is your live API!** Visit it in a browser — you'll see a 404 (expected; no endpoint at `/`). Add `/swagger` or `/scalar/v1` to see the API documentation:

```
https://api.gray-mushroom-abc12345.centralindia.azurecontainerapps.io/swagger
https://api.gray-mushroom-abc12345.centralindia.azurecontainerapps.io/scalar/v1
```

### 4.4 Common Issues with `azd up`

| Problem | Fix |
|---------|-----|
| `azd: command not found` | `azd` isn't installed. Run `brew install azd` (macOS) or `winget install Microsoft.AzD` (Windows) |
| `ERROR: deployment failed` | Run `azd down --force --purge` to clean up leftover resources, then retry `azd up` |
| `Subscription is not registered` | Run the `az provider register` commands from Section 2.1 |
| `Container fails to start` | Check logs: `az containerapp logs show -n invoice-api -g rg-invoice-dev --tail 50` |
| Takes >15 minutes | Some resources (VNet, ACA Environment) take several minutes. Be patient. |

### 4.5 Deploying Code Changes

After you modify your code, redeploy with:

```bash
azd deploy
```

This skips infrastructure provisioning (faster — ~3 min) and only rebuilds + pushes the container. If you also changed infrastructure (Bicep), run `azd up` again to provision + deploy.

---

## 5. Path B: Manual Deploy with Bicep

> **Goal:** Deploy with Bicep templates for full control. Reusable, idempotent, CI/CD-ready.

### 5.1 Set the SQL Password

The Bicep parameter file references `$env:SQL_PASSWORD` as an environment variable. Set it before deploying:

```bash
# In your terminal (NOT saved to disk — only in memory for this session)
export SQL_PASSWORD='YourStr0ngP@ss!'

# Verify it's set (won't echo the value for security)
echo $SQL_PASSWORD
```

> **⚠️ Bash Pitfall:** If your password contains `!`, always use **single quotes** (`'...'`), not double quotes. Bash interprets `!` inside double quotes as history expansion, which will break your command and show a `dquote>` prompt. If you see `dquote>`, press `Ctrl+C` and re-type with single quotes.

### 5.2 Validate Your Bicep (No Azure Changes)

```bash
# Check for syntax errors and missing parameters before touching Azure
az deployment sub validate \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json
```

**What to expect:** A JSON output with `"properties": { "provisioningState": "Succeeded" }` or a detailed error message with line numbers.

### 5.3 Preview Changes with What-If

```bash
# See exactly what resources will be created, modified, or deleted
az deployment sub what-if \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json
```

**Colors in the output:**
- 🟢 **Green** = Resource will be created
- 🟡 **Yellow** = Resource will be modified
- 🔴 **Red** = Resource will be deleted
- ⚪ **White** = No change

> **What-if can't show everything.** Private endpoints, role assignments, and some nested resources may not appear. The deployment itself is the final authority.

### 5.4 Deploy Infrastructure

```bash
# Deploy everything (this takes 3-5 minutes)
az deployment sub create \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json \
  --name "invoice-dev-$(date +%Y%m%d-%H%M%S)"
```

> **Why `--name`?** Giving each deployment a unique name (with timestamp) lets you track deployment history. You can also use a fixed name like `invoice-dev` to make it idempotent — Bicep will update resources in-place on re-runs.

**Important outputs to capture:**

```bash
# After deployment, get the outputs
az deployment sub show \
  --name "invoice-dev-YYYYMMDD-HHMMSS" \
  --query properties.outputs
```

Key values you'll need:
- `AZURE_CONTAINER_REGISTRY_ENDPOINT.value` — ACR login server (e.g., `crinvoicedev.azurecr.io`)
- `AZURE_CONTAINER_APPS_ENVIRONMENT_NAME.value` — ACA environment name
- `AZURE_CONTAINER_APPS_ENVIRONMENT_DEFAULT_DOMAIN.value` — the domain suffix for your Container App

### 5.5 Build the Docker Image

```bash
# Build the API as a Docker container
# This uses .NET's built-in container publishing (no Dockerfile needed)
dotnet publish backend/src/InvoiceManagement.Api/InvoiceManagement.Api.csproj \
  /t:PublishContainer \
  /p:ContainerImageTag=dev-latest \
  -c Release
```

**What this does:** .NET SDK compiles your code, generates a Docker image with the ASP.NET runtime, and tags it as `invoice-management-api:dev-latest`.

### 5.6 Push the Image to ACR

```bash
# Log in to your Azure Container Registry
az acr login --name crinvoicedev

# Tag the image for ACR
docker tag invoice-management-api:dev-latest \
  crinvoicedev.azurecr.io/invoice-management-api:dev-latest

# Push the image
docker push crinvoicedev.azurecr.io/invoice-management-api:dev-latest
```

### 5.7 Create the Container App

```bash
# Get the ACA environment ID and Managed Identity details
CAE_ID=$(az containerapp env show \
  --name cae-invoice-dev \
  --resource-group rg-invoice-dev \
  --query id -o tsv)

MI_ID=$(az identity show \
  --name mi-invoice-dev \
  --resource-group rg-invoice-dev \
  --query id -o tsv)

# Create the Container App
az containerapp create \
  --name invoice-api \
  --resource-group rg-invoice-dev \
  --environment "$CAE_ID" \
  --image crinvoicedev.azurecr.io/invoice-management-api:dev-latest \
  --registry-server crinvoicedev.azurecr.io \
  --registry-identity "$MI_ID" \
  --user-assigned "$MI_ID" \
  --target-port 8080 \
  --ingress external \
  --min-replicas 0 \
  --max-replicas 2
```

**What this does:**
- Creates a Container App named `invoice-api`
- Runs it in the ACA environment `cae-invoice-dev`
- Pulls images from ACR using Managed Identity (no registry password needed)
- Exposes port 8080 with external ingress (public internet)
- Scales between 0 and 2 replicas (0 = scale-to-zero when idle)

### 5.8 Run the Database Migrator

```bash
# Get the latest revision name
REVISION=$(az containerapp revision list \
  --name invoice-api \
  --resource-group rg-invoice-dev \
  --query "[0].name" -o tsv)

# Run migrator as a one-shot command in the container
# (The API container includes the migrator as an entrypoint variant)
az containerapp exec \
  --name invoice-api \
  --resource-group rg-invoice-dev \
  --revision "$REVISION" \
  --command "dotnet InvoiceManagement.Migrator.dll"
```

> **Alternative:** If your AppHost includes a migrator project, `azd` handles this automatically. For manual Bicep, you may need to create a separate `az containerapp job create` for one-shot migrations.

### 5.9 Get Your API URL

```bash
az containerapp show \
  --name invoice-api \
  --resource-group rg-invoice-dev \
  --query properties.configuration.ingress.fqdn \
  --output tsv
```

Output: `invoice-api.gray-mushroom-abc12345.centralindia.azurecontainerapps.io`

---

## 6. Path C: Fully Manual Deploy with Raw `az` CLI

> **Goal:** Create every Azure resource individually with raw `az` commands. By the end, you'll understand exactly what every resource does, why it exists, and how they connect. **No Bicep. No `azd`. Pure learning.**

> **⏱️ Time:** ~30-45 minutes for your first run.

### 6.1 Set Up Environment Variables

Open a terminal at the repo root. We'll use shell variables throughout so you can copy-paste every command.

```bash
# ── Environment ────────────────────────────────────────────
export ENV="dev"
export ENV_SHORT="dev"
export LOCATION="centralindia"
export RG="rg-invoice-${ENV}"
export SQL_PASSWORD='YourStr0ngP@ss!'   # CHANGE THIS to your own password

# ── Naming prefixes (follows the Bicep conventions) ────────
export VNET_NAME="vnet-invoice-${ENV}"
export MI_NAME="mi-invoice-${ENV}"
export LAW_NAME="log-invoice-${ENV}"
export APPI_NAME="appi-invoice-${ENV}"
export ACR_NAME="crinvoice${ENV_SHORT}"
export KV_NAME="kv-invoice-${ENV}"
export CAE_NAME="cae-invoice-${ENV}"
export CONTAINER_APP_NAME="invoice-api"

# We'll set these after creating each resource
# (they get values that only exist after the resource is made)
export MI_PRINCIPAL_ID=""
export MI_CLIENT_ID=""
export MI_ID=""
export LAW_ID=""
export LAW_CUSTOMER_ID=""
export LAW_SHARED_KEY=""
export APPI_ID=""
export APPI_CONN_STRING=""
export ACR_ID=""
export ACR_LOGIN_SERVER=""
export KV_ID=""
export KV_URI=""
export SA_NAME=""
export SA_KEY=""
export CAE_ID=""
export CAE_DEFAULT_DOMAIN=""
```

> **💡 Pro tip:** Copy all the above lines into a text file. You'll run some now, and the rest after each resource is created.

### 6.2 Create Resource Group

A **Resource Group** is a logical container for all your Azure resources. Think of it as a folder — everything inside it shares the same lifecycle (create together, delete together).

```bash
az group create \
  --name "$RG" \
  --location "$LOCATION" \
  --tags "azd-env-name=${ENV}"
```

**Expected output:** JSON with `"properties": { "provisioningState": "Succeeded" }`.

### 6.3 Create Virtual Network + Subnets

A **Virtual Network (VNet)** is your private network in Azure. Subnets are segments of the VNet with their own IP ranges and security rules.

```bash
# 6.3.1 Create the VNet (10.0.0.0/16 = 65,536 IP addresses)
az network vnet create \
  --resource-group "$RG" \
  --name "$VNET_NAME" \
  --location "$LOCATION" \
  --address-prefixes "10.0.0.0/16"

# 6.3.2 Create subnet for Container Apps (10.0.0.0/23 = 512 IPs)
# Delegation tells Azure: "This subnet can host Container Apps"
az network vnet subnet create \
  --resource-group "$RG" \
  --vnet-name "$VNET_NAME" \
  --name "snet-container-apps" \
  --address-prefix "10.0.0.0/23" \
  --delegations "Microsoft.App/environments"

# 6.3.3 Create subnet for Private Endpoints (10.0.2.0/24 = 256 IPs)
# Private endpoints will go here when you enable them in production
az network vnet subnet create \
  --resource-group "$RG" \
  --vnet-name "$VNET_NAME" \
  --name "snet-private-endpoints" \
  --address-prefix "10.0.2.0/24" \
  --disable-private-endpoint-network-policies
```

**Capture subnet IDs:**

```bash
export CONTAINER_APPS_SUBNET_ID=$(az network vnet subnet show \
  --resource-group "$RG" \
  --vnet-name "$VNET_NAME" \
  --name "snet-container-apps" \
  --query id -o tsv)

export PE_SUBNET_ID=$(az network vnet subnet show \
  --resource-group "$RG" \
  --vnet-name "$VNET_NAME" \
  --name "snet-private-endpoints" \
  --query id -o tsv)

export VNET_ID=$(az network vnet show \
  --resource-group "$RG" \
  --name "$VNET_NAME" \
  --query id -o tsv)
```

### 6.4 Create Managed Identity

A **Managed Identity** is an Azure AD identity for your app. Instead of storing passwords, your Container App "wears" this identity and Azure handles authentication automatically. The identity gets RBAC roles to access ACR, Key Vault, and (in production) SQL Database.

```bash
az identity create \
  --resource-group "$RG" \
  --name "$MI_NAME" \
  --location "$LOCATION"
```

**Capture identity details — these are used in nearly every subsequent step:**

```bash
export MI_PRINCIPAL_ID=$(az identity show \
  --resource-group "$RG" \
  --name "$MI_NAME" \
  --query principalId -o tsv)

export MI_CLIENT_ID=$(az identity show \
  --resource-group "$RG" \
  --name "$MI_NAME" \
  --query clientId -o tsv)

export MI_ID=$(az identity show \
  --resource-group "$RG" \
  --name "$MI_NAME" \
  --query id -o tsv)

echo "MI_PRINCIPAL_ID: $MI_PRINCIPAL_ID"
echo "MI_CLIENT_ID:     $MI_CLIENT_ID"
```

> **What do these mean?**
> - `principalId` — The identity's unique ID in Azure AD. Used when assigning RBAC roles.
> - `clientId` — The application ID. Used when your app code requests tokens.
> - `id` — The Azure resource ID. Used when referencing the identity resource itself.

### 6.5 Create Log Analytics + Application Insights + Alerts

#### 6.5.1 Log Analytics Workspace

A **Log Analytics Workspace** is where all your logs and metrics are stored. Every service sends its telemetry here.

```bash
az monitor log-analytics workspace create \
  --resource-group "$RG" \
  --workspace-name "$LAW_NAME" \
  --location "$LOCATION" \
  --sku "PerGB2018" \
  --retention-time 30
```

**Capture workspace details:**

```bash
export LAW_ID=$(az monitor log-analytics workspace show \
  --resource-group "$RG" \
  --workspace-name "$LAW_NAME" \
  --query id -o tsv)

export LAW_CUSTOMER_ID=$(az monitor log-analytics workspace show \
  --resource-group "$RG" \
  --workspace-name "$LAW_NAME" \
  --query customerId -o tsv)

export LAW_SHARED_KEY=$(az monitor log-analytics workspace get-shared-keys \
  --resource-group "$RG" \
  --workspace-name "$LAW_NAME" \
  --query primarySharedKey -o tsv)
```

#### 6.5.2 Application Insights

**Application Insights** provides distributed tracing, request metrics, and live monitoring for your app. It's workspace-based (writes to the Log Analytics workspace above).

```bash
az monitor app-insights component create \
  --resource-group "$RG" \
  --app "$APPI_NAME" \
  --location "$LOCATION" \
  --kind web \
  --workspace "$LAW_ID" \
  --retention-time 30 \
  --application-type web
```

**Capture App Insights details:**

```bash
export APPI_ID=$(az monitor app-insights component show \
  --resource-group "$RG" \
  --app "$APPI_NAME" \
  --query id -o tsv)

export APPI_CONN_STRING=$(az monitor app-insights component show \
  --resource-group "$RG" \
  --app "$APPI_NAME" \
  --query connectionString -o tsv)
```

#### 6.5.3 Action Group (Alert Notifications)

An **Action Group** defines WHO gets notified when an alert fires. For dev, we set a placeholder email. Update this to your real email in production.

```bash
az monitor action-group create \
  --resource-group "$RG" \
  --name "ag-invoice-${ENV}" \
  --short-name "inv-${ENV_SHORT}" \
  --action email oncall oncall@example.com usecommonalertschema
```

#### 6.5.4 Alert Rules (Non-Dev Only, Skipped for Dev)

Alert rules are only enabled for staging and production. For the dev environment, skip this. If deploying staging/prod:

```bash
# High failure rate alert (not for dev)
# High latency alert (not for dev)
# See the staging/prod sections for these commands
```

> **For learning:** The alert rules in the Bicep templates fire when:
> 1. Failed requests exceed 5 in a 5-minute window (severity 2)
> 2. Average response time exceeds 2 seconds for 5 minutes (severity 3)

### 6.6 Create Container Registry + RBAC

**Azure Container Registry (ACR)** is a private Docker registry. Your container images are stored here, and your Container Apps pull from here.

```bash
# 6.6.1 Create the registry (Basic SKU = ~$5/month)
az acr create \
  --resource-group "$RG" \
  --name "$ACR_NAME" \
  --location "$LOCATION" \
  --sku "Basic" \
  --admin-enabled false

# 6.6.2 Set retention policy (auto-delete old/untagged images after 30 days)
az acr config retention update \
  --registry "$ACR_NAME" \
  --status enabled \
  --days 30

# 6.6.3 Give the Managed Identity permission to pull images from ACR
export ACR_ID=$(az acr show \
  --resource-group "$RG" \
  --name "$ACR_NAME" \
  --query id -o tsv)

az role assignment create \
  --assignee "$MI_PRINCIPAL_ID" \
  --role "AcrPull" \
  --scope "$ACR_ID"

export ACR_LOGIN_SERVER=$(az acr show \
  --resource-group "$RG" \
  --name "$ACR_NAME" \
  --query loginServer -o tsv)

echo "ACR Login Server: $ACR_LOGIN_SERVER"
```

> **Why admin-enabled=false?** Admin user is a legacy shared credential. Managed Identity is more secure (no password to store or rotate).

### 6.7 Create Key Vault + Secrets + Diagnostics

**Key Vault** stores secrets (connection strings, signing keys, API keys) securely. It uses **RBAC** (not access policies) for authorization.

```bash
# 6.7.1 Create Key Vault (Standard SKU — practically free at low volume)
az keyvault create \
  --resource-group "$RG" \
  --name "$KV_NAME" \
  --location "$LOCATION" \
  --sku "standard" \
  --enable-rbac-authorization true \
  --enable-soft-delete true \
  --soft-delete-retention-days 90 \
  --default-action "Allow" \
  --bypass "AzureServices" \
  --no-self-permissions

export KV_ID=$(az keyvault show \
  --resource-group "$RG" \
  --name "$KV_NAME" \
  --query id -o tsv)

export KV_URI=$(az keyvault show \
  --resource-group "$RG" \
  --name "$KV_NAME" \
  --query properties.vaultUri -o tsv)

# 6.7.2 Give Managed Identity permission to read secrets
az role assignment create \
  --assignee "$MI_PRINCIPAL_ID" \
  --role "Key Vault Secrets User" \
  --scope "$KV_ID"

# 6.7.3 Create placeholder secrets (replace with real values after production graduation)
az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "sql-connection-string" \
  --value "placeholder-sql-connection-string"

az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "service-bus-connection-string" \
  --value "placeholder-service-bus-connection-string"

az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "identityserver-signing-key" \
  --value "placeholder-identityserver-signing-key"

# 6.7.4 Enable diagnostic logging (who accessed what secret, when)
# Note: --resource requires the full resource ID
az monitor diagnostic-settings create \
  --resource "$KV_ID" \
  --name "keyvault-diagnostics" \
  --workspace "$LAW_ID" \
  --logs '[{"category":"AuditEvent","enabled":true}]' \
  --metrics '[{"category":"AllMetrics","enabled":true}]'
```

> **What are the three placeholder secrets?**
> - `sql-connection-string` — SQL Server connection string (currently a placeholder since SQL runs as a container)
> - `service-bus-connection-string` — Service Bus connection string (placeholder until Service Bus is enabled)
> - `identityserver-signing-key` — Token signing key for IdentityServer/Duende

### 6.8 Create Storage Account + File Share (SQL Server Data Volume)

The SQL Server container needs persistent storage for its data files. We use **Azure Files** (SMB protocol) mounted as a volume in the Container Apps environment.

```bash
# 6.8.1 Create Storage Account (Standard_LRS = locally redundant, cheapest option)
# Name must be globally unique — generate one with a random suffix
SA_TOKEN=$(echo -n "${RG}" | shasum -a 256 | head -c 10)
export SA_NAME="vol${SA_TOKEN}"

az storage account create \
  --resource-group "$RG" \
  --name "$SA_NAME" \
  --location "$LOCATION" \
  --sku "Standard_LRS" \
  --kind "StorageV2" \
  --enable-large-file-share

# 6.8.2 Create File Share (1TB quota, SMB protocol)
az storage share-rm create \
  --resource-group "$RG" \
  --storage-account "$SA_NAME" \
  --name "sqlserver-invoicemanagementapphostea173bfcefsqlserverdata" \
  --quota 1024 \
  --enabled-protocols SMB \
  --access-tier "TransactionOptimized"

# 6.8.3 Get the storage account key (needed for the volume mount)
export SA_KEY=$(az storage account keys list \
  --resource-group "$RG" \
  --account-name "$SA_NAME" \
  --query "[0].value" -o tsv)

echo "Storage Account: $SA_NAME"
echo "File Share:       sqlserver-invoicemanagementapphostea173bfcefsqlserverdata"
```

### 6.9 Create Container Apps Environment + Storage Mount

The **Container Apps Environment** is the compute boundary — all your container apps run inside it. It's VNet-integrated (containers get IPs from your VNet's subnet).

```bash
# 6.9.1 Create the ACA Environment
az containerapp env create \
  --resource-group "$RG" \
  --name "$CAE_NAME" \
  --location "$LOCATION" \
  --logs-workspace-id "$LAW_CUSTOMER_ID" \
  --logs-workspace-key "$LAW_SHARED_KEY" \
  --infrastructure-subnet-resource-id "$CONTAINER_APPS_SUBNET_ID"

export CAE_ID=$(az containerapp env show \
  --resource-group "$RG" \
  --name "$CAE_NAME" \
  --query id -o tsv)

export CAE_DEFAULT_DOMAIN=$(az containerapp env show \
  --resource-group "$RG" \
  --name "$CAE_NAME" \
  --query properties.defaultDomain -o tsv)

# 6.9.2 Mount the SQL Server data volume
az containerapp env storage set \
  --resource-group "$RG" \
  --name "$CAE_NAME" \
  --storage-name "sqlserver-data" \
  --azure-file-account-name "$SA_NAME" \
  --azure-file-account-key "$SA_KEY" \
  --azure-file-share-name "sqlserver-invoicemanagementapphostea173bfcefsqlserverdata" \
  --access-mode "ReadWrite"
```

> **This step takes 3-5 minutes.** The Container Apps Environment provisions underlying infrastructure. Don't interrupt it.

### 6.10 Build the Docker Image

Now we switch from infrastructure to application. Build the API as a Docker container:

```bash
# Build from the repo root
dotnet publish backend/src/InvoiceManagement.Api/InvoiceManagement.Api.csproj \
  /t:PublishContainer \
  /p:ContainerImageTag=dev-latest \
  -c Release
```

**What this does:**
- Compiles your C# code
- Creates a Docker image using the .NET SDK's built-in container support
- Tags it as `invoice-management-api:dev-latest`

Verify the image exists:

```bash
docker images | grep invoice-management-api
```

### 6.11 Push the Image to ACR

```bash
# Log in to your ACR
az acr login --name "$ACR_NAME"

# Tag the local image for ACR
docker tag invoice-management-api:dev-latest \
  "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest"

# Push to ACR
docker push "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest"
```

**Expected output:** Progress bars showing layers uploading. "dev-latest: digest: sha256:..." means success.

### 6.12 Create the Container App (API)

This is the final piece — the Container App that runs your API:

```bash
az containerapp create \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --environment "$CAE_ID" \
  --image "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest" \
  --registry-server "$ACR_LOGIN_SERVER" \
  --registry-identity "$MI_ID" \
  --user-assigned "$MI_ID" \
  --target-port 8080 \
  --ingress external \
  --min-replicas 0 \
  --max-replicas 2 \
  --cpu 0.5 \
  --memory 1.0Gi \
  --env-vars \
    "APPLICATIONINSIGHTS_CONNECTION_STRING=$APPI_CONN_STRING" \
    "KEY_VAULT_URI=$KV_URI" \
    "ASPNETCORE_ENVIRONMENT=Development"
```

**Let's decode each flag:**

| Flag | Value | What It Means |
|------|-------|---------------|
| `--name` | `invoice-api` | The name of your Container App |
| `--image` | `crinvoicedev.azurecr.io/invoice-management-api:dev-latest` | The Docker image to run |
| `--registry-server` | `crinvoicedev.azurecr.io` | Where to pull the image from |
| `--registry-identity` | Managed Identity ID | Use Managed Identity to authenticate to ACR (no password!) |
| `--user-assigned` | Managed Identity ID | Assign this identity to the container (for Key Vault, SQL, etc.) |
| `--target-port` | `8080` | The port your app listens on inside the container |
| `--ingress` | `external` | Make the app accessible from the internet |
| `--min-replicas` | `0` | Scale to zero when idle (saves money in dev) |
| `--max-replicas` | `2` | Maximum 2 copies running at once |
| `--cpu` | `0.5` | Half a CPU core per replica |
| `--memory` | `1.0Gi` | 1 GB RAM per replica |

### 6.13 Get Your API URL

```bash
az containerapp show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --query properties.configuration.ingress.fqdn \
  --output tsv
```

Output: `invoice-api.<random>.${LOCATION}.azurecontainerapps.io`

### 6.14 Run Database Migrations

EF Core migrations need to run before the API can work. You can run them as a one-shot command inside the container:

```bash
# Get the current revision
REVISION=$(az containerapp revision list \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --query "[?properties.active].name" -o tsv)

echo "Active revision: $REVISION"

# Option A: Run the migrator as a separate Container App job
# (Matches what azd does — creates a one-shot job container)

# Option B: If your API includes migration on startup, just check logs
az containerapp logs show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --tail 50
```

> **In the project's actual setup:** The `AppHost.cs` includes a migrator project that `azd` handles automatically. For the manual path, the migrator may run on API startup or as a separate job — check your `Program.cs` for migration behavior.

### 6.15 Summary: What You Just Created

You've created **14 Azure resources** by hand. Here's what each one does:

| # | Resource | Name | Purpose |
|---|----------|------|---------|
| 1 | Resource Group | `rg-invoice-dev` | Container for all resources |
| 2 | Virtual Network | `vnet-invoice-dev` | Private network (10.0.0.0/16) |
| 3 | Subnet | `snet-container-apps` | Where container apps get IPs |
| 4 | Subnet | `snet-private-endpoints` | Where private endpoints go (future) |
| 5 | Managed Identity | `mi-invoice-dev` | Passwordless auth for the API |
| 6 | Log Analytics Workspace | `log-invoice-dev` | Central log and metrics store |
| 7 | Application Insights | `appi-invoice-dev` | Distributed tracing + monitoring |
| 8 | Action Group | `ag-invoice-dev` | Who gets alerted (placeholder email) |
| 9 | Container Registry | `crinvoicedev` | Private Docker image storage |
| 10 | Key Vault | `kv-invoice-dev` | Secrets management |
| 11 | Storage Account | `volxxxxxxxxxx` | Azure Files for SQL data |
| 12 | File Share | `sqlserver-...` | SMB share mounted as SQL volume |
| 13 | ACA Environment | `cae-invoice-dev` | Container compute environment |
| 14 | Container App | `invoice-api` | Your running API |

**Every role assignment:**
- Managed Identity → **AcrPull** on ACR (pull container images)
- Managed Identity → **Key Vault Secrets User** on Key Vault (read secrets)

---

## 7. Verify Your Deployment

### 7.1 Check the API Is Alive

```bash
# Get the URL
API_URL=$(az containerapp show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --query properties.configuration.ingress.fqdn \
  --output tsv)

# Check the health endpoint (if your API has one)
curl -s "https://${API_URL}/health" || echo "No /health endpoint (expected)"

# Check Swagger/Scalar UI
echo "Swagger:  https://${API_URL}/swagger"
echo "Scalar:   https://${API_URL}/scalar/v1"
```

### 7.2 Check Container Logs

```bash
# Last 50 lines of logs
az containerapp logs show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --tail 50

# Stream live logs (Ctrl+C to stop)
az containerapp logs show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --follow
```

**What to look for in logs:**
- `Now listening on: http://[::]:8080` — API started successfully
- `Application started. Press Ctrl+C to shut down.` — Ready for requests
- Any red/error lines — investigate before proceeding

### 7.3 Verify Every Resource Exists

```bash
# Quick overview of everything in your resource group
az resource list \
  --resource-group "$RG" \
  --output table \
  --query "[].{Name:name,Type:type,Location:location}"

# Check specific resources
az containerapp show --name "$CONTAINER_APP_NAME" --resource-group "$RG" --output table
az acr show --name "$ACR_NAME" --resource-group "$RG" --output table
az keyvault show --name "$KV_NAME" --resource-group "$RG" --output table
az identity show --name "$MI_NAME" --resource-group "$RG" --output table
```

### 7.4 Verify App Insights Is Receiving Data

```bash
# Check recent traces (may take 2-3 minutes to appear after first request)
az monitor app-insights query \
  --app "$APPI_NAME" \
  --resource-group "$RG" \
  --analytics-query "traces | take 5" \
  --output table
```

> **If the query returns nothing**, make a few requests to your API first (hit the Swagger UI or run `curl`), then wait 2-3 minutes and try again. Telemetry has a slight ingestion delay.

---

## 8. Post-Deployment Configuration

### 8.1 Update Placeholder Secrets in Key Vault

The three secrets were created with placeholder values. After you know your real connection strings, update them:

```bash
# Replace these values with your actual connection strings
az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "sql-connection-string" \
  --value "Server=tcp:your-server.database.windows.net,1433;..."

az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "service-bus-connection-string" \
  --value "Endpoint=sb://sb-invoice-dev.servicebus.windows.net/;..."

az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "identityserver-signing-key" \
  --value "$(openssl rand -base64 64)"
```

### 8.2 Test the API Endpoints

Open the Scalar UI in your browser:

```
https://invoice-api.<random>.<location>.azurecontainerapps.io/scalar/v1
```

Try the following:
1. **GET /invoices** — Should return an empty array `[]` or a list of invoices
2. **POST /invoices** — Create an invoice (check the schema in Swagger/Scalar)
3. **GET /invoices/{id}** — Retrieve the invoice you just created

### 8.3 Understand the API's Tenant Model

This is a **multi-tenant** API. Every request must include a tenant identifier header:

```
X-Tenant-Id: tenant-001
```

Without this header, you'll get a `401 Unauthorized` or `403 Forbidden`. The schema-per-tenant model (via Finbuckle.MultiTenant) isolates each tenant's data in its own SQL schema.

---

## 9. Multi-Environment Setup

### 9.1 Concept: What Are Environments?

An **environment** is an independent copy of your entire infrastructure. The project supports three:

| Environment | Resource Group | Purpose | Scale | Cost |
|---|---|---|---|---|
| `dev` | `rg-invoice-dev` | Developer sandbox, feature branches | Scale-to-zero, SQL container | ~$5-8/mo |
| `staging` | `rg-invoice-staging` | Pre-production validation | Scale-to-zero, SQL container | ~$5-8/mo |
| `prod` | `rg-invoice-prod` | Live SaaS tenants | Always-on 2+ replicas, Private Endpoints | ~$720-750/mo |

### 9.2 Path A: Create Staging with `azd`

```bash
azd env new staging
azd env select staging
azd up
```

### 9.3 Path B: Create Staging with Bicep

```bash
export SQL_PASSWORD='YourStr0ngP@ss!'

az deployment sub create \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/staging.parameters.json \
  --name "invoice-staging-$(date +%Y%m%d-%H%M%S)"
```

### 9.4 Path C: Create Staging Manually

Update the environment variables from Section 6.1, changing `ENV` to `staging`:

```bash
export ENV="staging"
export ENV_SHORT="staging"
export RG="rg-invoice-${ENV}"
# ... (re-set all derived variables)
```

Then repeat Sections 6.2 through 6.14.

### 9.5 Create Production (With Private Endpoints)

Production enables Private Endpoints (traffic stays on Azure backbone, not public internet):

```bash
# Path A:
azd env new prod
azd env select prod
azd up

# Path B:
export SQL_PASSWORD='YourStr0ngP@ss!'
az deployment sub create \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/prod.parameters.json \
  --name "invoice-prod-$(date +%Y%m%d-%H%M%S)"

# Path C:
# Same as dev but with:
# - ACR Premium SKU
# - Private endpoints for ACR, Key Vault, Service Bus, Redis
# - Always-on replicas (min 2)
# - Production alert rules enabled
```

> **⚠️ Cost warning:** Production deployment will cost ~$720-750/month. Only deploy production when you have paying tenants or are testing production-grade infrastructure.

---

## 10. CI/CD Pipeline Setup

### 10.1 How It Works

The CI/CD pipeline uses **GitHub Actions** with **OIDC (OpenID Connect)** authentication. Instead of storing Azure credentials as GitHub secrets, OIDC establishes a trust relationship between GitHub and Azure AD — GitHub's token endpoint acts as an identity provider.

### 10.2 One-Time OIDC Setup

```bash
# 1. Create an Azure AD application for GitHub Actions
az ad app create \
  --display-name "github-actions-invoice-management"

# 2. Create a service principal for the app
az ad sp create --id <app-id-from-step-1>

# 3. Assign Contributor role to the service principal
az role assignment create \
  --assignee <service-principal-id> \
  --role "Contributor" \
  --scope "/subscriptions/<your-subscription-id>"

# 4. Create federated credential (OIDC trust)
# Go to Azure Portal → App Registrations → Your App → Certificates & Secrets
# → Federated Credentials → Add Credential
# Scenario: "GitHub Actions deploying Azure resources"
# Organization: your-github-org
# Repository: invoice-management
# Entity type: Environment
# Environment name: Production
```

### 10.3 Generate the Pipeline

```bash
azd pipeline config
```

This generates a `.github/workflows/azure-dev.yml` file. The workflow does:

```
Push to main → Build → Test → Publish Docker → Push to ACR → Run Migrator → Deploy ACA → Smoke Tests → Traffic Shift
```

### 10.4 Manual Workflow Trigger (Deploy Only)

```bash
azd deploy
```

---

## 11. Production Graduation Steps

The current free-tier setup is **cost-optimized for development**. Before going to production, you need to graduate each component. Here's the complete checklist with exact commands.

> **See `docs/infra/azure-production-thinking.md` Section 11 for the rationale behind each item.**

### Graduation Priority Order

| # | What Changes | Priority | Cost Delta |
|---|---|---|---|
| 1 | SQL container → Azure SQL Database | 🔴 Immediate | +$25-30/mo |
| 2 | Public endpoints → Private Endpoints for Key Vault | 🟠 Before PII data | +$12-15/mo |
| 3 | Scale-to-zero → Always-on 2+ replicas | 🟡 Before SLA | +$30-50/mo |
| 4 | Single region → Multi-region | 🟡 Before customers | 2× base |
| 5 | Separate dev/staging/prod environments | 🟡 Before team | +$50-100/mo |
| 6 | In-memory → Service Bus | 🟢 When needed | +$10/mo |
| 7 | No cache → Redis | 🟢 When dashboard slows | +$16/mo |
| 8 | ACR Basic → ACR Premium + PE | 🟢 Compliance driven | +$595/mo |
| 9 | App Insights free → Pay-per-GB | 🟢 When volume >1GB/mo | +$2.30/GB |
| 10 | Manual → Automated tenant onboarding | 🟢 Multiple tenants | Dev time |

### 11.1 Graduate #1: SQL Container → Azure SQL Database

**Why:** The SQL container has no automated backups, no point-in-time restore, and no geo-replication. Real tenant data needs durability.

```bash
# 1. Create an Azure SQL logical server
az sql server create \
  --resource-group "$RG" \
  --name "sql-invoice-${ENV}" \
  --location "$LOCATION" \
  --admin-user "sqladmin" \
  --admin-password "$SQL_PASSWORD" \
  --enable-ad-only-auth false

# 2. Create a database (Serverless for dev/staging, Provisioned for prod)
# Dev/Staging:
az sql db create \
  --resource-group "$RG" \
  --server "sql-invoice-${ENV}" \
  --name "invoice-db" \
  --service-objective "GP_S_Gen5_2" \
  --auto-pause-delay 60 \
  --backup-storage-redundancy "Local"

# Production:
az sql db create \
  --resource-group "$RG" \
  --server "sql-invoice-prod" \
  --name "invoice-db" \
  --service-objective "S1" \
  --backup-storage-redundancy "Geo"

# 3. Enable Managed Identity access to SQL
# First, create the contained user for the identity in the database
# (You'll need to run this SQL command via sqlcmd or a migration script)
# CREATE USER [mi-invoice-prod] FROM EXTERNAL PROVIDER;
# ALTER ROLE db_datareader ADD MEMBER [mi-invoice-prod];
# ALTER ROLE db_datawriter ADD MEMBER [mi-invoice-prod];

# 4. Build the connection string
SQL_CONN="Server=tcp:sql-invoice-${ENV}.database.windows.net,1433;Database=invoice-db;Authentication=Active Directory Managed Identity;"

# 5. Update Key Vault secret
az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "sql-connection-string" \
  --value "$SQL_CONN"

# 6. Update Container App environment variable
az containerapp update \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --remove-env-vars "ConnectionStrings__DefaultConnection" \
  --set-env-vars "ConnectionStrings__DefaultConnection=@Microsoft.KeyVault(SecretUri=${KV_URI}secrets/sql-connection-string/)"

# 7. Redeploy to pick up changes
az containerapp revision restart \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG"
```

### 11.2 Graduate #2: Enable Private Endpoints for Key Vault

Set `enablePrivateEndpoints: true` in your parameters file or use the manual commands:

```bash
# Create private endpoint for Key Vault
az network private-endpoint create \
  --resource-group "$RG" \
  --name "pe-kv-invoice-${ENV}" \
  --location "$LOCATION" \
  --subnet "$PE_SUBNET_ID" \
  --private-connection-resource-id "$KV_ID" \
  --group-id vault \
  --connection-name "kv-connection"

# Create private DNS zone
az network private-dns zone create \
  --resource-group "$RG" \
  --name "privatelink.vaultcore.azure.net"

# Link to VNet
az network private-dns link vnet create \
  --resource-group "$RG" \
  --zone-name "privatelink.vaultcore.azure.net" \
  --name "link-kv" \
  --virtual-network "$VNET_ID" \
  --registration-enabled false

# Disable public network access on Key Vault
az keyvault update \
  --name "$KV_NAME" \
  --resource-group "$RG" \
  --default-action "Deny"
```

### 11.3 Graduate #4: Enable Service Bus (FUTURE)

When you're ready for durable messaging with MassTransit:

```bash
# 1. Create Service Bus namespace
az servicebus namespace create \
  --resource-group "$RG" \
  --name "sb-invoice-${ENV}" \
  --location "$LOCATION" \
  --sku "Standard"

# 2. Create topics
az servicebus topic create \
  --resource-group "$RG" \
  --namespace-name "sb-invoice-${ENV}" \
  --name "invoice-events" \
  --default-message-time-to-live "P14D" \
  --max-size 1024 \
  --enable-duplicate-detection true

az servicebus topic create \
  --resource-group "$RG" \
  --namespace-name "sb-invoice-${ENV}" \
  --name "tenant-events" \
  --default-message-time-to-live "P14D" \
  --max-size 1024

# 3. Create authorization rules for the API (Send only)
az servicebus topic authorization-rule create \
  --resource-group "$RG" \
  --namespace-name "sb-invoice-${ENV}" \
  --topic-name "invoice-events" \
  --name "send-rule" \
  --rights "Send"

# 4. Get connection string and store in Key Vault
SB_CONN=$(az servicebus namespace authorization-rule keys list \
  --resource-group "$RG" \
  --namespace-name "sb-invoice-${ENV}" \
  --name "RootManageSharedAccessKey" \
  --query primaryConnectionString -o tsv)

az keyvault secret set \
  --vault-name "$KV_NAME" \
  --name "service-bus-connection-string" \
  --value "$SB_CONN"
```

> Also uncomment the `serviceBus` module in `infra/main.bicep` if you're using Bicep for future deploys.

### 11.4 Graduate #5: Enable Redis (FUTURE)

```bash
# Skip for dev
if [ "$ENV" != "dev" ]; then
  az redis create \
    --resource-group "$RG" \
    --name "redis-invoice-${ENV}" \
    --location "$LOCATION" \
    --sku "Basic" \
    --vm-size "C0" \
    --enable-non-ssl-port false
fi
```

> Also uncomment the `redis` module in `infra/main.bicep`.

### 11.5 Graduate #8: Scale-to-Zero → Always-On

```bash
az containerapp update \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --min-replicas 2 \
  --max-replicas 10
```

---

## 12. Troubleshooting & Cleanup

### 12.1 Common Errors and Fixes

#### Error: "The subscription is not registered to use namespace 'Microsoft.App'"

```bash
az provider register --namespace Microsoft.App
# Wait 2-3 minutes, then retry
```

#### Error: "Conflict: Resource already exists"

A previous deployment left resources behind. Either:

```bash
# Option A: Delete everything and start fresh
az group delete --name "$RG" --yes

# Option B: Delete only the conflicting resource
az containerapp delete --name "$CONTAINER_APP_NAME" --resource-group "$RG"
```

#### Error: "NetworkRuleNotSupported: The requested feature virtual network rule is not supported for the SKU Basic"

This is a known bug in the project's `container-registry.bicep` — the `networkRuleSet` property was being emitted for all SKUs, but Azure only supports it on ACR Premium. **This has been fixed** (the property now only applies when `effectiveSku == 'Premium'`).

If you still see this error, you may be running an older version of the Bicep. Pull the latest code or manually verify `infra/modules/container-registry.bicep` uses `union()` to conditionally include `networkRuleSet`:

```bicep
// ✅ Correct (current code):
properties: union({
    adminUserEnabled: false
    policies: { ... }
}, effectiveSku == 'Premium' ? {
    networkRuleSet: { ... }
} : {})

// ❌ Wrong (old code — removed):
properties: {
    networkRuleSet: { ... }   // ← This fails on Basic SKU
}
```

#### Error: `azd up` fails partway through (multiple cascading errors)

This is the most common failure mode. `azd up` provisions resources sequentially — if one fails, previously-created resources survive in a partial state. The next `azd up` then collides with them. Common sub-errors and fixes:

#### Error: `dquote>` prompt in bash

You used double quotes around a password containing `!`. Fix:

```bash
# ❌ Wrong
export SQL_PASSWORD="YourStr0ngP@ss!"

# ✅ Correct
export SQL_PASSWORD='YourStr0ngP@ss!'
```

Press `Ctrl+C` to escape the `dquote>` prompt.

#### Error: "LocationNotAvailableForResourceType"

Change your region. Verify a service is available:

```bash
az provider show --namespace Microsoft.App \
  --query "resourceTypes[?resourceType=='managedEnvironments'].locations"
```

#### Error: "PrincipalNotFound"

Managed Identity hasn't propagated yet. Wait 30 seconds and retry.

```bash
sleep 30
az role assignment create --assignee "$MI_PRINCIPAL_ID" --role "AcrPull" --scope "$ACR_ID"
```

#### Error: Container starts then crashes

```bash
# Check logs for the crash reason
az containerapp logs show \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RG" \
  --tail 100

# Common causes:
# - EF Core migrations haven't run
# - Connection string is wrong or missing
# - Missing environment variables
```

#### Error: "The template deployment failed with errors"

Get the full error details:

```bash
az deployment sub show \
  --name "<deployment-name>" \
  --query properties.error
```

### 12.2 Full Cleanup (Tear Down Everything)

> **⚠️ DESTRUCTIVE — triple-check the resource group name before running these!**

```bash
# Option A: Delete the entire resource group (fastest)
az group delete --name "$RG" --yes --no-wait

# Option B: With azd (also purges soft-deleted Key Vault)
azd down --force --purge
```

#### Cleaning Up Individual Resources (Safer)

```bash
# Container App
az containerapp delete --name "$CONTAINER_APP_NAME" --resource-group "$RG"

# ACA Environment
az containerapp env delete --name "$CAE_NAME" --resource-group "$RG"

# Container Registry
az acr delete --name "$ACR_NAME" --resource-group "$RG"

# Key Vault (soft-delete!)
az keyvault delete --name "$KV_NAME" --resource-group "$RG"
az keyvault purge --name "$KV_NAME"  # Permanent deletion

# Storage Account
az storage account delete --name "$SA_NAME" --resource-group "$RG" --yes

# App Insights
az monitor app-insights component delete \
  --app "$APPI_NAME" \
  --resource-group "$RG"

# Log Analytics Workspace
az monitor log-analytics workspace delete \
  --workspace-name "$LAW_NAME" \
  --resource-group "$RG" \
  --yes

# Managed Identity
az identity delete --name "$MI_NAME" --resource-group "$RG"

# VNet
az network vnet delete --name "$VNET_NAME" --resource-group "$RG"
```

### 12.3 Fresh Start (Destroy + Recreate)

```bash
# Clean slate
az group delete --name "$RG" --yes

# Wait for deletion to complete (~2-3 min)
az group wait --name "$RG" --deleted

# Redeploy using any path
```

---

## 13. Quick Reference Card

### Path A: `azd up` (Quick Deploy)

```bash
azd env new dev && azd env select dev
azd up                                    # Deploy everything
azd deploy                                # Redeploy code changes only
azd down --force --purge                  # Tear down
```

### Path B: Bicep Deployment

```bash
export SQL_PASSWORD='YourStr0ngP@ss!'

# Validate
az deployment sub validate \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json

# Preview
az deployment sub what-if \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json

# Deploy
az deployment sub create \
  --location centralindia \
  --template-file infra/main.bicep \
  --parameters @infra/parameters/dev.parameters.json \
  --name "invoice-dev"
```

### Path C: Manual `az` CLI (Learning)

```bash
export ENV="dev"; export LOCATION="centralindia"; export RG="rg-invoice-${ENV}"
export SQL_PASSWORD='YourStr0ngP@ss!'

# 1. Resource Group
az group create -n "$RG" -l "$LOCATION" --tags "azd-env-name=${ENV}"

# 2. VNet + Subnets
az network vnet create -g "$RG" -n "vnet-invoice-${ENV}" -l "$LOCATION" --address-prefixes 10.0.0.0/16
az network vnet subnet create -g "$RG" --vnet-name "vnet-invoice-${ENV}" -n "snet-container-apps" --address-prefix 10.0.0.0/23 --delegations Microsoft.App/environments
az network vnet subnet create -g "$RG" --vnet-name "vnet-invoice-${ENV}" -n "snet-private-endpoints" --address-prefix 10.0.2.0/24 --disable-private-endpoint-network-policies

# 3. Managed Identity
az identity create -g "$RG" -n "mi-invoice-${ENV}" -l "$LOCATION"
MI_PRINCIPAL_ID=$(az identity show -g "$RG" -n "mi-invoice-${ENV}" --query principalId -o tsv)
MI_CLIENT_ID=$(az identity show -g "$RG" -n "mi-invoice-${ENV}" --query clientId -o tsv)

# 4. Log Analytics + App Insights
az monitor log-analytics workspace create -g "$RG" -n "log-invoice-${ENV}" -l "$LOCATION" --sku PerGB2018 --retention-time 30
LAW_CUSTOMER_ID=$(az monitor log-analytics workspace show -g "$RG" -n "log-invoice-${ENV}" --query customerId -o tsv)
LAW_SHARED_KEY=$(az monitor log-analytics workspace get-shared-keys -g "$RG" -n "log-invoice-${ENV}" --query primarySharedKey -o tsv)
az monitor app-insights component create -g "$RG" -a "appi-invoice-${ENV}" -l "$LOCATION" --kind web --workspace "$LAW_ID" --application-type web
APPI_CONN_STRING=$(az monitor app-insights component show -g "$RG" -a "appi-invoice-${ENV}" --query connectionString -o tsv)

# 5. Container Registry
az acr create -g "$RG" -n "crinvoice${ENV}" -l "$LOCATION" --sku Basic --admin-enabled false
ACR_ID=$(az acr show -g "$RG" -n "crinvoice${ENV}" --query id -o tsv)
az role assignment create --assignee "$MI_PRINCIPAL_ID" --role AcrPull --scope "$ACR_ID"
ACR_LOGIN_SERVER=$(az acr show -g "$RG" -n "crinvoice${ENV}" --query loginServer -o tsv)

# 6. Key Vault
az keyvault create -g "$RG" -n "kv-invoice-${ENV}" -l "$LOCATION" --sku standard --enable-rbac-authorization true
KV_ID=$(az keyvault show -g "$RG" -n "kv-invoice-${ENV}" --query id -o tsv)
KV_URI=$(az keyvault show -g "$RG" -n "kv-invoice-${ENV}" --query properties.vaultUri -o tsv)
az role assignment create --assignee "$MI_PRINCIPAL_ID" --role "Key Vault Secrets User" --scope "$KV_ID"

# 7. Build & Push
dotnet publish backend/src/InvoiceManagement.Api/InvoiceManagement.Api.csproj /t:PublishContainer /p:ContainerImageTag=dev-latest -c Release
az acr login -n "crinvoice${ENV}"
docker tag invoice-management-api:dev-latest "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest"
docker push "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest"

# 8. Deploy Container App
az containerapp env create -g "$RG" -n "cae-invoice-${ENV}" -l "$LOCATION" --logs-workspace-id "$LAW_CUSTOMER_ID" --logs-workspace-key "$LAW_SHARED_KEY"
CAE_ID=$(az containerapp env show -g "$RG" -n "cae-invoice-${ENV}" --query id -o tsv)
MI_ID=$(az identity show -g "$RG" -n "mi-invoice-${ENV}" --query id -o tsv)
az containerapp create -n invoice-api -g "$RG" --environment "$CAE_ID" --image "${ACR_LOGIN_SERVER}/invoice-management-api:dev-latest" --registry-server "$ACR_LOGIN_SERVER" --registry-identity "$MI_ID" --user-assigned "$MI_ID" --target-port 8080 --ingress external --min-replicas 0 --max-replicas 2 --cpu 0.5 --memory 1.0Gi

# 9. Get URL
az containerapp show -n invoice-api -g "$RG" --query properties.configuration.ingress.fqdn -o tsv
```

### Inspect Deployed Resources

```bash
az group list -o table
az resource list -g "$RG" -o table
az containerapp show -n invoice-api -g "$RG" --query properties.configuration.ingress.fqdn -o tsv
az containerapp logs show -n invoice-api -g "$RG" --tail 50
az containerapp revision list -n invoice-api -g "$RG" -o table
az acr list -g "$RG" -o table
az keyvault secret list --vault-name "$KV_NAME" -o table
az monitor app-insights component show -g "$RG" -a "$APPI_NAME" -o table
az network vnet list -g "$RG" -o table
az storage account list -g "$RG" -o table
```

### Debugging

```bash
az containerapp logs show -n invoice-api -g "$RG" --tail 100 --follow   # Live logs
az deployment sub show -n "<name>" --query properties.error              # Deployment error details
az deployment group show -g "$RG" -n "<name>" --query properties.error   # Module error details
```

---

## Further Reading

| Document | What It Covers |
|---|---|
| `docs/infra/beginners-guide.md` | How Bicep works internally, debugging Bicep templates, network architecture diagrams |
| `docs/infra/azure-production-thinking.md` | Full production architecture, scaling strategy, disaster recovery, cost optimization |
| `docs/architecture/architecture-decision-record.md` | Why these Azure services were chosen over alternatives |
| `infra/README.md` | Overview of the infrastructure-as-code setup |
| `backend/src/InvoiceManagement.AppHost/AppHost.cs` | The .NET Aspire topology that drives the Bicep generation |

---

> **You've deployed the Invoice Management API to Azure.** Start with Path A to see it work, use Path C to learn every resource, and rely on Path B for all future deploys and CI/CD. For any issues, see Section 12 (Troubleshooting) or the Quick Reference Card above.
