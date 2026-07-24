// Azure Cache for Redis — caching layer (future)
// SKU: Basic C0 250MB (staging), Standard C1 1GB (prod).
// Pattern: cache-aside for dashboard queries (TTL-based invalidation on invoice mutations).
// Not provisioned in dev to save cost.

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for Redis')
param location string = resourceGroup().location

@description('Provision Redis? Skipped for dev to save cost.')
param provisionRedis bool = environment != 'dev'

@description('Optional: subnet ID for private endpoint. When provided, public access is disabled and private endpoint is created. Leave empty for public endpoint (cheaper).')
param privateEndpointSubnetId string = ''

@description('VNet resource ID (required when privateEndpointSubnetId is provided, for DNS zone link)')
param vnetId string = ''

var skuConfig = {
  dev: { name: 'Basic', family: 'C', capacity: 0 }
  staging: { name: 'Basic', family: 'C', capacity: 0 }    // 250 MB
  prod: { name: 'Standard', family: 'C', capacity: 1 }     // 1 GB
}

resource redis 'Microsoft.Cache/redis@2024-04-01-preview' = if (provisionRedis) {
  name: 'redis-invoice-${environment}'
  location: location
  properties: {
    sku: {
      name: skuConfig[environment].name
      family: skuConfig[environment].family
      capacity: skuConfig[environment].capacity
    }
    enableNonSslPort: false
    minimumTlsVersion: '1.2'
    redisConfiguration: {
      'maxmemory-policy': 'volatile-lru'
      'maxfragmentationmemory-reserved': environment == 'prod' ? '100' : '50'
      'maxmemory-reserved': environment == 'prod' ? '100' : '50'
    }
    publicNetworkAccess: privateEndpointSubnetId != '' ? 'Disabled' : 'Enabled'
  }
}

@description('Redis host name')
output hostName string = provisionRedis ? redis.properties.hostName : ''

@description('Redis primary key (SSL)')
output primaryKey string = provisionRedis ? redis.listKeys().primaryKey : ''

@description('Redis SSL port')
output sslPort int = 6380

// Private Endpoint for Redis (only when provisioned AND privateEndpointSubnetId is provided)
// Production Graduation: Redis Basic/Standard supports private endpoints without SKU change.
// Cost: ~$0.014/hr (~$10/mo) for the private endpoint on top of Redis cost.
resource redisPrivateEndpoint 'Microsoft.Network/privateEndpoints@2023-11-01' = if (provisionRedis && privateEndpointSubnetId != '') {
  name: 'pe-redis-invoice-${environment}'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'redis-connection'
        properties: {
          privateLinkServiceId: redis.id
          groupIds: ['redisCache']
        }
      }
    ]
  }
}

// Private DNS Zone for Redis
resource redisPrivateDnsZone 'Microsoft.Network/privateDnsZones@2020-06-01' = if (provisionRedis && privateEndpointSubnetId != '') {
  name: 'privatelink.redis.cache.windows.net'
  location: 'global'
}

// Link DNS zone to VNet
resource redisDnsZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2020-06-01' = if (provisionRedis && privateEndpointSubnetId != '') {
  parent: redisPrivateDnsZone
  name: 'link-redis'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}
