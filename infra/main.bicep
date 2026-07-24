// Main orchestrator for Invoice Management infrastructure.
// Supports both azd-based deployment (azd up) and standalone Bicep deployment (az deployment sub create).
//
// Architecture:
//   Subscription → Resource Group → VNet → Managed Identity → App Insights → ACR → Key Vault → ACA Environment → SQL Storage
//   Service Bus + Redis: commented out (modules exist in infra/modules/, uncomment when ready)
//
// Private Endpoints: disabled by default (enablePrivateEndpoints=false). When enabled, all PaaS services
// (Key Vault, ACR, Service Bus, Redis) get private endpoints in the private-endpoints subnet.
// Production Graduation Path table: see docs/deployment/azure-production-thinking.md

targetScope = 'subscription'

// ── Parameters ──────────────────────────────────────────────────────────────────

@minLength(1)
@maxLength(64)
@description('Environment name: dev, staging, or prod. Used for resource naming: rg-invoice-{env}')
param environmentName string

@minLength(1)
@description('Azure region for all deployed resources')
param location string

@description('Principal ID of the user/app to assign RBAC roles (for azd compat)')
param principalId string = ''

@description('Enable private endpoints for PaaS services? (prod only; costs ~$10-600+/mo extra)')
param enablePrivateEndpoints bool = false

@secure()
@description('SQL Server sa password')
param sqlPassword string

// ── Tags ────────────────────────────────────────────────────────────────────────

var tags = { 'azd-env-name': environmentName }

// ── Resource Group ──────────────────────────────────────────────────────────────

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-invoice-${environmentName}'
  location: location
  tags: tags
}

// ── Network (VNet + Subnets) ────────────────────────────────────────────────────

module network 'network.bicep' = {
  scope: rg
  name: 'network'
  params: {
    environment: environmentName
    location: location
  }
}

// ── Managed Identity (ACA authenticates to ACR, Key Vault, etc.) ───────────────

module managedIdentity './modules/managed-identity.bicep' = {
  scope: rg
  name: 'managedIdentity'
  params: {
    environment: environmentName
    location: location
  }
}

// ── Application Insights + Log Analytics ────────────────────────────────────────

module appInsights './modules/app-insights.bicep' = {
  scope: rg
  name: 'appInsights'
  params: {
    environment: environmentName
    location: location
  }
}

// ── Container Registry ──────────────────────────────────────────────────────────
// SKU: Basic (dev/staging), Premium (prod with private endpoints)
// Production Graduation: ACR Premium + PE = ~$600/mo vs Basic ~$5/mo.

module containerRegistry './modules/container-registry.bicep' = {
  scope: rg
  name: 'containerRegistry'
  params: {
    environment: environmentName
    location: location
    acaManagedIdentityPrincipalId: managedIdentity.outputs.principalId
    privateEndpointSubnetId: enablePrivateEndpoints ? network.outputs.privateEndpointsSubnetId : ''
    vnetId: network.outputs.vnetId
  }
}

// ── Key Vault ───────────────────────────────────────────────────────────────────
// SKU: Standard (all envs). Private endpoint supported without SKU change.
// Production Graduation: PE adds ~$10/mo. Recommended for any PII/payment data.

module keyVault './modules/key-vault.bicep' = {
  scope: rg
  name: 'keyVault'
  params: {
    environment: environmentName
    location: location
    acaManagedIdentityPrincipalId: managedIdentity.outputs.principalId
    logAnalyticsWorkspaceId: appInsights.outputs.workspaceId
    privateEndpointSubnetId: enablePrivateEndpoints ? network.outputs.privateEndpointsSubnetId : ''
    vnetId: network.outputs.vnetId
  }
}

// ── Service Bus (FUTURE — uncomment when ready) ─────────────────────────────────
// Production Graduation: Standard ~$10/mo, Premium + PE ~$680/mo.
//
// module serviceBus './modules/service-bus.bicep' = {
//   scope: rg
//   name: 'serviceBus'
//   params: {
//     environment: environmentName
//     location: location
//     logAnalyticsWorkspaceId: appInsights.outputs.workspaceId
//     privateEndpointSubnetId: enablePrivateEndpoints ? network.outputs.privateEndpointsSubnetId : ''
//     vnetId: network.outputs.vnetId
//   }
// }

// ── Redis (FUTURE — uncomment when ready) ───────────────────────────────────────
// Production Graduation: Basic ~$16/mo, + PE ~$10/mo extra.
//
// module redis './modules/redis.bicep' = {
//   scope: rg
//   name: 'redis'
//   params: {
//     environment: environmentName
//     location: location
//     provisionRedis: environmentName != 'dev'
//     privateEndpointSubnetId: enablePrivateEndpoints ? network.outputs.privateEndpointsSubnetId : ''
//     vnetId: network.outputs.vnetId
//   }
// }

// ── Azure Container Apps Environment (VNet-integrated) ──────────────────────────

module containerAppEnvironment './modules/aca-environment.bicep' = {
  scope: rg
  name: 'acaEnvironment'
  params: {
    environment: environmentName
    location: location
    containerAppsSubnetId: network.outputs.containerAppsSubnetId
    logAnalyticsCustomerId: appInsights.outputs.workspaceCustomerId
    logAnalyticsSharedKey: appInsights.outputs.workspaceSharedKey
    sqlStorageAccountName: sqlStorage.outputs.storageAccountName
    sqlFileShareName: sqlStorage.outputs.fileShareName
    sqlStorageAccountKey: sqlStorage.outputs.storageAccountKey
  }
}

// ── SQL Server Storage Volume ───────────────────────────────────────────────────
// Persistent Azure Files volume for SQL Server container data.
// Production Graduation: migrate to Azure SQL Database before real data ($15-30/mo).

var resourceToken = uniqueString(rg.id)

module sqlStorage './sql-container.bicep' = {
  scope: rg
  name: 'sqlStorage'
  params: {
    location: location
    resourceToken: resourceToken
  }
}

// ── Outputs ─────────────────────────────────────────────────────────────────────
// Kept compatible with azd expectations where possible.

output MANAGED_IDENTITY_CLIENT_ID string = managedIdentity.outputs.clientId
output MANAGED_IDENTITY_NAME string = managedIdentity.outputs.name
output MANAGED_IDENTITY_PRINCIPAL_ID string = managedIdentity.outputs.principalId

output AZURE_CONTAINER_REGISTRY_ENDPOINT string = containerRegistry.outputs.loginServer
output AZURE_CONTAINER_REGISTRY_MANAGED_IDENTITY_ID string = managedIdentity.outputs.id
output AZURE_CONTAINER_REGISTRY_NAME string = 'crinvoice${environmentName}'

output AZURE_CONTAINER_APPS_ENVIRONMENT_NAME string = containerAppEnvironment.outputs.name
output AZURE_CONTAINER_APPS_ENVIRONMENT_ID string = containerAppEnvironment.outputs.id
output AZURE_CONTAINER_APPS_ENVIRONMENT_DEFAULT_DOMAIN string = containerAppEnvironment.outputs.defaultDomain

output APPLICATION_INSIGHTS_CONNECTION_STRING string = appInsights.outputs.connectionString
output AZURE_LOG_ANALYTICS_WORKSPACE_NAME string = 'log-invoice-${environmentName}'

output KEY_VAULT_URI string = keyVault.outputs.vaultUri
output KEY_VAULT_ID string = keyVault.outputs.vaultId

output SQL_STORAGE_ACCOUNT_NAME string = sqlStorage.outputs.storageAccountName
output SQL_FILE_SHARE_NAME string = sqlStorage.outputs.fileShareName
output SERVICE_SQLSERVER_VOLUME_NAME string = containerAppEnvironment.outputs.sqlStorageMountName

output VNET_ID string = network.outputs.vnetId
output CONTAINER_APPS_SUBNET_ID string = network.outputs.containerAppsSubnetId
output PRIVATE_ENDPOINTS_SUBNET_ID string = network.outputs.privateEndpointsSubnetId
