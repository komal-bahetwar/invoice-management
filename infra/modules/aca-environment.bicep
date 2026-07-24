// Azure Container Apps Environment — VNet-integrated compute host.
// Hosts the Invoice API and SQL Server containers.
// SKU: Consumption-only (included in free tier grant for dev/staging).
//
// Production Graduation:
//   For SLA-backed production, add dedicated workload profiles and 2+ replicas (~$30-50/mo extra).

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for the ACA environment')
param location string = resourceGroup().location

@description('Container Apps subnet resource ID (from network.bicep)')
param containerAppsSubnetId string

@description('Log Analytics customer ID (from app-insights.bicep)')
param logAnalyticsCustomerId string

@description('Log Analytics shared key (from app-insights.bicep)')
@secure()
param logAnalyticsSharedKey string

@description('Storage account name for SQL data volume (from sql-container.bicep)')
param sqlStorageAccountName string

@description('File share name for SQL data (from sql-container.bicep)')
param sqlFileShareName string

@description('Storage account key for SQL data volume')
@secure()
param sqlStorageAccountKey string

resource containerAppEnvironment 'Microsoft.App/managedEnvironments@2024-02-02-preview' = {
  name: 'cae-invoice-${environment}'
  location: location
  properties: {
    vnetConfiguration: {
      infrastructureSubnetId: containerAppsSubnetId
    }
    workloadProfiles: [
      {
        workloadProfileType: 'Consumption'
        name: 'consumption'
      }
    ]
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalyticsCustomerId
        sharedKey: logAnalyticsSharedKey
      }
    }
  }
}

// SQL Server storage mount — connects Azure Files share to ACA environment
resource sqlDataStore 'Microsoft.App/managedEnvironments/storages@2023-05-01' = {
  parent: containerAppEnvironment
  name: 'sqlserver-data'
  properties: {
    azureFile: {
      shareName: sqlFileShareName
      accountName: sqlStorageAccountName
      accountKey: sqlStorageAccountKey
      accessMode: 'ReadWrite'
    }
  }
}

@description('ACA environment name')
output name string = containerAppEnvironment.name

@description('ACA environment resource ID')
output id string = containerAppEnvironment.id

@description('ACA environment default domain')
output defaultDomain string = containerAppEnvironment.properties.defaultDomain

@description('SQL storage mount name')
output sqlStorageMountName string = sqlDataStore.name
