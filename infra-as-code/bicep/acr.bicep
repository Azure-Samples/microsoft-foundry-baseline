targetScope = 'resourceGroup'

/*
  Deploy an Azure Container Registry used as the deployment medium for the chat web app and the hosted agent.

  Premium SKU is required because private endpoints (Azure Private Link) are only supported on
  Premium registries; Basic and Standard cannot host a private endpoint. This keeps the registry
  reachable only over the workload's private network, consistent with this architecture's
  private-by-default posture.
*/

@description('This is the base name for each Azure resource name (6-8 chars)')
@minLength(6)
@maxLength(8)
param baseName string

@description('The region in which this architecture is deployed. Should match the region of the resource group.')
@minLength(1)
param location string = resourceGroup().location

@description('The name of the existing Foundry account that hosts the agent project pulling images from this registry.')
@minLength(2)
param existingFoundryName string

@description('The name of the existing Foundry project. Used to establish deployment ordering.')
@minLength(2)
param existingFoundryProjectName string

@description('The name of the existing User Managed Identity for the Foundry project. The hosted agent runtime pulls images using this identity, so it is granted image-pull roles on this registry.')
@minLength(1)
param existingAgentUserManagedIdentityName string

@description('The name of the existing virtual network that hosts the ACR private endpoint.')
@minLength(1)
param virtualNetworkName string

@description('The name of the subnet that private endpoints in the workload surface in.')
@minLength(1)
param privateEndpointsSubnetName string

var acrName = 'acr${baseName}'

// ---- Existing resources ----

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2025-07-01' existing = {
  name: virtualNetworkName

  resource privateEndpointsSubnet 'subnets' existing = {
    name: privateEndpointsSubnetName
  }
}

resource foundry 'Microsoft.CognitiveServices/accounts@2026-05-15-preview' existing = {
  name: existingFoundryName

  resource project 'projects' existing = {
    name: existingFoundryProjectName
  }
}

// The Foundry project uses a user-assigned managed identity (not a system-assigned one), so the
// image-pull roles are granted to this identity's principalId — the same pattern used elsewhere in
// this solution (e.g. ai-foundry-project.bicep). A project identity has no principalId of its own.
resource agentUserManagedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2025-05-31-preview' existing = {
  name: existingAgentUserManagedIdentityName
}

resource acrPrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  name: 'privatelink.azurecr.io'
}

@description('Built-in Role: [Container Registry Repository Reader](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles#container-registry-repository-reader)')
resource acrReaderRole 'Microsoft.Authorization/roleDefinitions@2022-05-01-preview' existing = {
  name: 'b93aa761-3e63-49ed-ac28-beffa264f7ac'
  scope: subscription()
}

@description('Built-in Role: [AcrPull](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles#acrpull)')
resource acrPullRole 'Microsoft.Authorization/roleDefinitions@2022-05-01-preview' existing = {
  name: '7f951dda-4ed3-4680-a7ca-43fe172d538d'
  scope: subscription()
}

// ---- New resources ----

@description('Azure Container Registry that hosts the container images for the chat web app and the hosted agent. Premium SKU is required for private endpoint support.')
resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: acrName
  location: location
  sku: {
    name: 'Premium'
  }
  properties: {
    adminUserEnabled: false
    publicNetworkAccess: 'Disabled' // Private-by-default: the registry is reachable only through its private endpoint.
    zoneRedundancy: 'Disabled'
  }
}

@description('Private endpoint that surfaces the container registry in the workload virtual network, so the web app and the Foundry Agent Service can pull images over the private network.')
resource acrPrivateEndpoint 'Microsoft.Network/privateEndpoints@2025-07-01' = {
  name: 'pe-acr'
  location: location
  properties: {
    subnet: {
      id: virtualNetwork::privateEndpointsSubnet.id
    }
    customNetworkInterfaceName: 'nic-acr'
    privateLinkServiceConnections: [
      {
        name: 'pe-acr'
        properties: {
          privateLinkServiceId: acr.id
          groupIds: [
            'registry'
          ]
        }
      }
    ]
  }

  resource acrDnsZoneGroup 'privateDnsZoneGroups' = {
    name: 'acr'
    properties: {
      privateDnsZoneConfigs: [
        {
          name: 'acr'
          properties: {
            privateDnsZoneId: acrPrivateDnsZone.id
          }
        }
      ]
    }
  }
}

@description('Grant the Foundry project managed identity Container Registry Repository Reader permission so the hosted agent runtime can pull its image.')
resource acrReaderRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: acr
  name: guid(acr.id, agentUserManagedIdentity.id, acrReaderRole.id)
  properties: {
    roleDefinitionId: acrReaderRole.id
    principalType: 'ServicePrincipal'
    principalId: agentUserManagedIdentity.properties.principalId
  }
}

@description('Grant the Foundry project managed identity AcrPull permission so the hosted agent runtime can pull its image.')
resource acrPullRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: acr
  name: guid(acr.id, agentUserManagedIdentity.id, acrPullRole.id)
  properties: {
    roleDefinitionId: acrPullRole.id
    principalType: 'ServicePrincipal'
    principalId: agentUserManagedIdentity.properties.principalId
  }
}

// ---- Outputs ----

@description('The name of the container registry.')
output acrName string = acr.name

@description('The login server for the container registry, used to reference images and with az acr build.')
output acrLoginServer string = acr.properties.loginServer