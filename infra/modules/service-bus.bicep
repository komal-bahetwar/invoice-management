// Azure Service Bus Namespace + Topics
// Used by MassTransit with Outbox pattern for domain event publishing.
// Topics: invoice-events (InvoiceCreated, InvoiceStatusChanged), tenant-events (TenantProvisioned)
// SKU: Standard (dev/staging), Premium (prod — VNet integration + availability zones)

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for the Service Bus namespace')
param location string = resourceGroup().location

@description('Name of the Log Analytics workspace for diagnostics')
param logAnalyticsWorkspaceId string

@description('Optional: subnet ID for private endpoint. When provided, SKU upgrades to Premium and public access is disabled. Leave empty for public endpoint (cheaper).')
param privateEndpointSubnetId string = ''

@description('VNet resource ID (required when privateEndpointSubnetId is provided, for DNS zone link)')
param vnetId string = ''
// Map potentially-long environment identifiers (e.g. invoice-dev) to short tokens used in SKUs
var envShortMap = {
  'invoice-dev': 'dev'
  'invoice-staging': 'staging'
  'invoice-prod': 'prod'
  'dev': 'dev'
  'staging': 'staging'
  'prod': 'prod'
}

var envShort = contains(environment, 'dev') ? 'dev' : contains(environment, 'staging') ? 'staging' : contains(environment, 'prod') ? 'prod' : 'dev'

var skuMap = {
  dev: 'Standard'
  staging: 'Standard'
  prod: 'Premium'
}

var effectiveSku = privateEndpointSubnetId != '' ? 'Premium' : (contains(envShort, 'prod') ? skuMap['prod'] : (contains(envShort, 'staging') ? skuMap['staging'] : skuMap['dev']))
var namespaceName = 'sb-invoice-${environment}'
var topicNames = [
  'invoice-events'
  'tenant-events'
]

resource serviceBusNamespace 'Microsoft.ServiceBus/namespaces@2024-01-01' = {
  name: namespaceName
  location: location
  sku: {
    name: effectiveSku
    tier: effectiveSku
    capacity: effectiveSku == 'Premium' ? 1 : null
  }
  properties: {
    minimumTlsVersion: '1.2'
    publicNetworkAccess: privateEndpointSubnetId != '' ? 'Disabled' : 'Enabled'
    disableLocalAuth: false
  }
}

// Topics for domain events
resource topics 'Microsoft.ServiceBus/namespaces/topics@2024-01-01' = [for topicName in topicNames: {
  name: topicName
  parent: serviceBusNamespace
  properties: {
    defaultMessageTimeToLive: 'P14D'          // 14-day TTL
    maxSizeInMegabytes: 1024                  // 1 GB
    requiresDuplicateDetection: true
    duplicateDetectionHistoryTimeWindow: 'PT10M'
    enableBatchedOperations: true
    supportOrdering: false
  }
}]

// Authorization Rule — send-only for API, listen for future consumers
resource sendRule 'Microsoft.ServiceBus/namespaces/topics/authorizationRules@2024-01-01' = [for topicName in topicNames: {
  name: 'send-rule'
  parent: topics[indexOf(topicNames, topicName)]
  properties: {
    rights: ['Send']
  }
}]

resource listenRule 'Microsoft.ServiceBus/namespaces/topics/authorizationRules@2024-01-01' = [for topicName in topicNames: {
  name: 'listen-rule'
  parent: topics[indexOf(topicNames, topicName)]
  properties: {
    rights: ['Listen']
  }
}]

// Diagnostic settings — send metrics/logs to Log Analytics
resource diagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'servicebus-diagnostics'
  scope: serviceBusNamespace
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [
      { category: 'OperationalLogs', enabled: true }
      { category: 'VNetAndIPFilteringLogs', enabled: true }
    ]
    metrics: [
      { category: 'AllMetrics', enabled: true }
    ]
  }
}

// Private Endpoint for Service Bus (only when privateEndpointSubnetId is provided)
// Production Graduation: Service Bus Premium required for private endpoints.
// Cost jump: ~$10/mo (Standard) → ~$680/mo (Premium). Consider whether message
// volume justifies this — many prod systems use Standard + SAS tokens successfully.
resource sbPrivateEndpoint 'Microsoft.Network/privateEndpoints@2023-11-01' = if (privateEndpointSubnetId != '') {
  name: 'pe-${namespaceName}'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'sb-connection'
        properties: {
          privateLinkServiceId: serviceBusNamespace.id
          groupIds: ['namespace']
        }
      }
    ]
  }
}

// Private DNS Zone for Service Bus
resource sbPrivateDnsZone 'Microsoft.Network/privateDnsZones@2020-06-01' = if (privateEndpointSubnetId != '') {
  name: 'privatelink.servicebus.windows.net'
  location: 'global'
}

// Link DNS zone to VNet
resource sbDnsZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2020-06-01' = if (privateEndpointSubnetId != '') {
  parent: sbPrivateDnsZone
  name: 'link-sb'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}

@description('Service Bus namespace primary connection string (send-only)')
output primaryConnectionString string = serviceBusNamespace.listKeys().primaryConnectionString

@description('Service Bus namespace name')
output namespaceName string = serviceBusNamespace.name

@description('Service Bus namespace resource ID')
output namespaceId string = serviceBusNamespace.id
