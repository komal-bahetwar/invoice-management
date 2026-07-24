// User-Assigned Managed Identity for Azure Container Apps.
// ACA uses this identity for passwordless access to ACR (AcrPull), Key Vault (Secrets User),
// and future services (Service Bus, Redis).
// Cost: free.

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for the managed identity')
param location string = resourceGroup().location

resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'mi-invoice-${environment}'
  location: location
}

@description('Managed identity client ID (used by ACA for authentication)')
output clientId string = managedIdentity.properties.clientId

@description('Managed identity name')
output name string = managedIdentity.name

@description('Managed identity principal ID (for RBAC role assignments)')
output principalId string = managedIdentity.properties.principalId

@description('Managed identity resource ID')
output id string = managedIdentity.id
