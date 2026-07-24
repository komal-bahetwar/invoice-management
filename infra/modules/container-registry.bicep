// Azure Container Registry — private Docker image storage
// SKU: Basic (dev), Standard (staging), Premium (prod — geo-replication + private endpoints).
// Features: admin user disabled, image scanning (Defender for Containers), retention policies.

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for the ACR')
param location string = resourceGroup().location

@description('Principal ID of the ACA Managed Identity for AcrPull role')
param acaManagedIdentityPrincipalId string

@description('Optional: subnet ID for private endpoint. When provided, ACR SKU upgrades to Premium and private endpoint is created. Leave empty for public endpoint (cheaper).')
param privateEndpointSubnetId string = ''

@description('VNet resource ID (required when privateEndpointSubnetId is provided, for DNS zone link)')
param vnetId string = ''

var skuMap = {
  dev: 'Basic'
  staging: 'Standard'
  prod: 'Premium'
}
var effectiveSku = privateEndpointSubnetId != '' ? 'Premium' : skuMap[environment]
var registryName = 'crinvoice${environment}'

resource containerRegistry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: registryName
  location: location
  sku: {
    name: effectiveSku
  }
  properties: {
    adminUserEnabled: false                  // No admin user — Managed Identity only
    networkRuleSet: {
      defaultAction: privateEndpointSubnetId != '' ? 'Deny' : 'Allow'
    }
    policies: {
      retentionPolicy: {
        days: 30
        status: 'enabled'
      }
      quarantinePolicy: {
        status: 'disabled'
      }
      trustPolicy: {
        type: 'Notary'
        status: 'disabled'
      }
    }
  }
}

// Grant ACA Managed Identity AcrPull role
resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(containerRegistry.id, acaManagedIdentityPrincipalId, 'acrpull')
  scope: containerRegistry
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d')  // AcrPull
    principalId: acaManagedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// Private Endpoint for ACR (only when privateEndpointSubnetId is provided)
// Production Graduation: Enabling this auto-upgrades SKU to Premium (~$600/mo vs ~$5/mo Basic).
// Ensure the cost is justified before enabling.
resource acrPrivateEndpoint 'Microsoft.Network/privateEndpoints@2023-11-01' = if (privateEndpointSubnetId != '') {
  name: 'pe-acr-${registryName}'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'acr-connection'
        properties: {
          privateLinkServiceId: containerRegistry.id
          groupIds: ['registry']
        }
      }
    ]
  }
}

// Private DNS Zone for ACR (only when private endpoint is created)
resource acrPrivateDnsZone 'Microsoft.Network/privateDnsZones@2020-06-01' = if (privateEndpointSubnetId != '') {
  name: 'privatelink.azurecr.io'
  location: 'global'
}

// Link DNS zone to VNet
resource acrDnsZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2020-06-01' = if (privateEndpointSubnetId != '') {
  parent: acrPrivateDnsZone
  name: 'link-acr'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}

@description('ACR login server URL')
output loginServer string = containerRegistry.properties.loginServer

@description('ACR resource ID')
output registryId string = containerRegistry.id
