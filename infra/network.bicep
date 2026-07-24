// VNet with subnets for Container Apps (inbound) and Private Endpoints (outbound).
// Cost: VNet and subnets are free. Private endpoint subnet costs nothing until endpoints are created.
//
// Production Graduation Path:
//   When private endpoints are enabled (prod.parameters.json), the private-endpoints subnet
//   hosts private endpoints for Key Vault, ACR, Redis, and Service Bus.
//   No additional VNet changes needed — the subnet is already provisioned.

@description('Environment name: dev, staging, or prod')
param environment string

@description('Location for the VNet')
param location string = resourceGroup().location

resource vnet 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: 'vnet-invoice-${environment}'
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.0.0.0/16'
      ]
    }
    subnets: [
      {
        name: 'snet-container-apps'
        properties: {
          addressPrefix: '10.0.0.0/23'          // Large block for container scaling (512 IPs)
          delegations: [
            {
              name: 'container-apps-delegation'
              properties: {
                serviceName: 'Microsoft.App/environments'
              }
            }
          ]
        }
      }
      {
        name: 'snet-private-endpoints'
        properties: {
          addressPrefix: '10.0.2.0/24'           // 256 private endpoint IPs
          privateEndpointNetworkPolicies: 'Disabled'
        }
      }
    ]
  }
}

@description('VNet resource ID')
output vnetId string = vnet.id

@description('Container Apps subnet resource ID')
output containerAppsSubnetId string = vnet.properties.subnets[0].id

@description('Private endpoints subnet resource ID')
output privateEndpointsSubnetId string = vnet.properties.subnets[1].id
