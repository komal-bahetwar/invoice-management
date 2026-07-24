// Persistent Azure Files volume for SQL Server container data.
// Extracted from the original azd-generated resources.bicep.
// Pattern: Storage Account → Azure File Share → Mounted in ACA Environment.
//
// Production Graduation Path (HIGHEST PRIORITY):
//   SQL Server in a container has NO automated backups, NO geo-replication, and NO
//   point-in-time restore. Before handling real tenant data, migrate to Azure SQL Database:
//   1. Provision Azure SQL Database (Basic ~$5/mo or Standard S0 ~$15/mo)
//   2. Update connection string in Key Vault
//   3. Run migrator against new database
//   4. Export/import data from container SQL
//   Cost delta: +$15-30/mo depending on SKU and geo-replication.

@description('Location for the storage account')
param location string = resourceGroup().location

@description('Unique token for storage account naming (6-10 chars, lowercase)')
param resourceToken string = uniqueString(resourceGroup().id)

var sqlVolumeName = take('${toLower('sqlserver')}-${toLower('invoicemanagementapphostea173bfcefsqlserverdata')}', 60)
var storageAccountName = 'vol${resourceToken}'

// Storage account for SQL Server data persistence
resource storageVolume 'Microsoft.Storage/storageAccounts@2022-05-01' = {
  name: storageAccountName
  location: location
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    largeFileSharesState: 'Enabled'
  }
}

// File service (required parent for file shares)
resource storageVolumeFileService 'Microsoft.Storage/storageAccounts/fileServices@2022-05-01' = {
  parent: storageVolume
  name: 'default'
}

// Azure File share for SQL Server data
resource sqlDataFileShare 'Microsoft.Storage/storageAccounts/fileServices/shares@2022-05-01' = {
  parent: storageVolumeFileService
  name: sqlVolumeName
  properties: {
    shareQuota: 1024                          // 1 TB max
    enabledProtocols: 'SMB'
  }
}

@description('Storage account name')
output storageAccountName string = storageVolume.name

@description('Storage account key (for ACA environment mount)')
@secure()
output storageAccountKey string = storageVolume.listKeys().keys[0].value

@description('File share name for SQL data')
output fileShareName string = sqlDataFileShare.name
