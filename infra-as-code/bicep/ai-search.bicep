targetScope = 'resourceGroup'

@description('The region in which this architecture is deployed. Should match the region of the resource group.')
@minLength(1)
param location string = resourceGroup().location

@description('This is the base name for each Azure resource name (6-8 chars)')
@minLength(6)
@maxLength(8)
param baseName string

@description('The name of the workload\'s existing Log Analytics workspace.')
@minLength(4)
param logAnalyticsWorkspaceName string

@description('The resource ID for the subnet that private endpoints in the workload should surface in.')
@minLength(1)
param privateEndpointSubnetResourceId string

@description('Assign your user some roles to support access to the Foundry Agent Service dependencies for troubleshooting post deployment')
@maxLength(36)
@minLength(36)
param debugUserPrincipalId string

@description('The existing User Managed Identity for the Foundry project.')
@minLength(1)
param existingAgentUserManagedIdentityName string

// ---- Existing resources ----

@description('Existing User Managed Identity for the Foundry project.')
resource agentUserManagedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2025-05-31-preview' existing = {
  name: existingAgentUserManagedIdentityName
}

resource aiSearchLinkedPrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  name: 'privatelink.search.windows.net'
}

resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2025-07-01' existing = {
  name: logAnalyticsWorkspaceName
}

resource azureAISearchIndexDataContributorRole 'Microsoft.Authorization/roleDefinitions@2022-05-01-preview' existing = {
  name: '8ebe5a00-799e-43f5-93ac-243d3dce84a7'
  scope: subscription()
}

resource azureAISearchServiceContributorRole 'Microsoft.Authorization/roleDefinitions@2022-05-01-preview' existing = {
  name: '7ca78c08-252a-4471-8644-bb5ff32d4ba0'
  scope: subscription()
}

// ---- New resources ----

resource azureAiSearchService 'Microsoft.Search/searchServices@2026-03-01-preview' = {
  name: 'ais-ai-agent-vector-store-${baseName}'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  sku: {
    name: 'standard'
  }
  properties: {
    disableLocalAuth: true
    authOptions: null
    hostingMode: 'Default'
    partitionCount: 1 // Production readiness change: This can be updated based on the expected data volume and query load.
    replicaCount: 3   // 3 replicas are required for 99.9% availability for read/write operations
    semanticSearch: 'disabled'
    publicNetworkAccess: 'disabled'
    networkRuleSet: {
      bypass: 'AzureServices'
      ipRules: []
    }
  }
}

// Role assignments

@description('Assign your user the Azure AI Search Index Data Contributor role to support troubleshooting post deployment. Not needed for normal operation.')
resource debugUserAISearchIndexDataContributorAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(debugUserPrincipalId, azureAISearchIndexDataContributorRole.id, azureAiSearchService.id)
  scope: azureAiSearchService
  properties: {
    roleDefinitionId: azureAISearchIndexDataContributorRole.id
    principalId: debugUserPrincipalId
    principalType: 'User'
  }
}

@description('Grant the Foundry project managed identity AI Search Contributor user role permissions.')
module projectAISearchContributorAssignment './modules/aiSearchRoleAssignment.bicep' = {
  name: 'projectAISearchContributorAssignmentDeploy'
  params: {
    roleDefinitionId: azureAISearchServiceContributorRole.id
    principalId: agentUserManagedIdentity.properties.principalId
    existingAISearchAccountName: azureAiSearchService.name
  }
}

@description('Grant the Foundry project managed identity AI Search Data Contributor user role permissions.')
module projectAISearchIndexDataContributorAssignment './modules/aiSearchRoleAssignment.bicep' = {
  name: 'projectAISearchIndexDataContributorAssignmentDeploy'
  params: {
    roleDefinitionId: azureAISearchIndexDataContributorRole.id
    principalId: agentUserManagedIdentity.properties.principalId
    existingAISearchAccountName: azureAiSearchService.name
  }
}

// Azure diagnostics

@description('Capture Azure Diagnostics for the Azure AI Search Service.')
resource azureDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'default'
  scope: azureAiSearchService
  properties: {
    workspaceId: logAnalyticsWorkspace.id
    logs: [
      {
        category: 'OperationLogs'
        enabled: true
        retentionPolicy: {
          enabled: false
          days: 0
        }
      }
    ]
  }
}

// Private endpoints

resource aiSearchPrivateEndpoint 'Microsoft.Network/privateEndpoints@2025-07-01' = {
  name: 'pe-ai-agent-search'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetResourceId
    }
    customNetworkInterfaceName: 'nic-ai-agent-search'
    privateLinkServiceConnections: [
      {
        name: 'ai-agent-search'
        properties: {
          privateLinkServiceId: azureAiSearchService.id
          groupIds: [
            'searchService'
          ]
        }
      }
    ]
  }

  resource dnsGroup 'privateDnsZoneGroups' = {
    name: 'ai-agent-search'
    properties: {
      privateDnsZoneConfigs: [
        {
          name: 'ai-agent-search'
          properties: {
            privateDnsZoneId: aiSearchLinkedPrivateDnsZone.id
          }
        }
      ]
    }
  }
}

// Prevent Accidental Changes

resource azureAiSearchServiceLocks 'Microsoft.Authorization/locks@2020-05-01' = {
  scope: azureAiSearchService
  name: '${azureAiSearchService.name}-lock'
  properties: {
    level: 'CanNotDelete'
    notes: 'Prevent deleting; recovery not practical. Hard dependency for your Foundry Agent Service.'
    owners: []
  }
}

// ---- Outputs ----

output aiSearchName string = azureAiSearchService.name
