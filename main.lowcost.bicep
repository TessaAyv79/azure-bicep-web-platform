// =============================================================================
// main.lowcost.bicep
// CST8918 - Final Project - LOW-COST LIVE DEPLOYMENT VALIDATION VERSION
// Author: Nejla Ayvazoglu
//
// Purpose:
//   This file is a reduced-cost companion to the full main.bicep architecture.
//   It is intended only to prove that the Bicep deployment workflow works on a
//   limited Azure student budget. The full main.bicep remains the design used
//   to demonstrate autoscaling, Application Gateway, SQL geo-failover/read
//   replica, and the complete rubric architecture.
//
// Cost reductions in this validation version:
//   - App Service: B1, 1 instance (instead of P1v3, 2-5 instances)
//   - No Application Gateway v2
//   - No autoscale setting
//   - Azure SQL: Basic, single region (no secondary/failover group)
//   - One StorageV2 account for static assets
//   - Log Analytics + Application Insights retained for monitoring evidence
//
// IMPORTANT: Delete the resource group immediately after screenshots/testing.
// =============================================================================

targetScope = 'resourceGroup'

@description('Azure region for all resources. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Short prefix used to name resources.')
param projectName string = 'virtexai-lowcost'

@description('Administrator login for the Azure SQL server.')
param sqlAdminLogin string = 'sqladmin'

@description('Administrator password for the Azure SQL server. Pass at deploy time; do not commit.')
@secure()
param sqlAdminPassword string

var suffix = uniqueString(resourceGroup().id)
var webAppName = '${projectName}-web-${suffix}'
var sqlServerName = '${projectName}-sql-${suffix}'
var assetsStorageName = toLower(substring(replace('${projectName}asset${suffix}', '-', ''), 0, 24))

// =============================================================================
// MONITORING AND LOGGING
// =============================================================================
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: '${projectName}-logs-ws'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: '${projectName}-appinsights'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
  }
}

// =============================================================================
// NETWORKING
// Kept so the live deployment still demonstrates IaC-created network isolation.
// B1 App Service supports regional VNet integration in supported Azure regions.
// =============================================================================
resource nsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: '${projectName}-nsg'
  location: location
  properties: {
    securityRules: [
      {
        name: 'Allow-HTTPS-Inbound'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '443'
          sourceAddressPrefix: 'Internet'
          destinationAddressPrefix: '*'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: '${projectName}-vnet'
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.10.0.0/16'
      ]
    }
    subnets: [
      {
        name: 'app-subnet'
        properties: {
          addressPrefix: '10.10.1.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
          delegations: [
            {
              name: 'webapp-delegation'
              properties: {
                serviceName: 'Microsoft.Web/serverFarms'
              }
            }
          ]
        }
      }
      {
        name: 'data-subnet'
        properties: {
          addressPrefix: '10.10.2.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
        }
      }
    ]
  }
}

// =============================================================================
// COMPUTE - LOW-COST B1 / ONE INSTANCE
// =============================================================================
resource appServicePlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: '${projectName}-plan'
  location: location
  sku: {
    name: 'B1'
    tier: 'Basic'
    capacity: 1
  }
  properties: {
    reserved: false
  }
}

resource webApp 'Microsoft.Web/sites@2023-12-01' = {
  name: webAppName
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlan.id
    httpsOnly: true
    virtualNetworkSubnetId: vnet.properties.subnets[0].id
    siteConfig: {
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: [
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: appInsights.properties.ConnectionString
        }
        {
          name: 'ASSETS_STORAGE_ACCOUNT'
          value: assetsStorage.name
        }
        {
          name: 'SQL_SERVER_FQDN'
          value: sqlServer.properties.fullyQualifiedDomainName
        }
        {
          name: 'SQL_DATABASE_NAME'
          value: sqlDatabase.name
        }
      ]
    }
  }
}

// =============================================================================
// DATABASE - LOW-COST BASIC / SINGLE REGION
// =============================================================================
resource sqlServer 'Microsoft.Sql/servers@2023-08-01-preview' = {
  name: sqlServerName
  location: location
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
  }
}

resource sqlDatabase 'Microsoft.Sql/servers/databases@2023-08-01-preview' = {
  parent: sqlServer
  name: 'virtexaidb'
  location: location
  sku: {
    name: 'Basic'
    tier: 'Basic'
    capacity: 5
  }
  properties: {
    zoneRedundant: false
    readScale: 'Disabled'
  }
}

// Low-cost validation uses the Azure-services firewall rule.
// The full project README documents that production would use a private endpoint.
resource sqlFirewall 'Microsoft.Sql/servers/firewallRules@2023-08-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// =============================================================================
// STORAGE
// =============================================================================
resource assetsStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: assetsStorageName
  location: location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
  }
}

resource assetsContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  name: '${assetsStorage.name}/default/static-assets'
}

// =============================================================================
// SECURITY - MANAGED IDENTITY + LEAST-PRIVILEGE STORAGE ACCESS
// =============================================================================
var storageBlobDataReaderId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
)

resource assetsRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(assetsStorage.id, webApp.id, storageBlobDataReaderId)
  scope: assetsStorage
  properties: {
    principalId: webApp.identity.principalId
    roleDefinitionId: storageBlobDataReaderId
    principalType: 'ServicePrincipal'
  }
}

// =============================================================================
// MONITORING - CPU ALERT
// =============================================================================
resource cpuAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${projectName}-high-cpu-alert'
  location: 'global'
  properties: {
    severity: 2
    enabled: true
    scopes: [
      appServicePlan.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'HighCpu'
          metricName: 'CpuPercentage'
          metricNamespace: 'Microsoft.Web/serverfarms'
          operator: 'GreaterThan'
          threshold: 80
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
  }
}

// =============================================================================
// OUTPUTS
// =============================================================================
output deploymentMode string = 'LOW-COST LIVE VALIDATION'
output webAppUrl string = 'https://${webApp.properties.defaultHostName}'
output sqlServerFqdn string = sqlServer.properties.fullyQualifiedDomainName
output sqlDatabaseName string = sqlDatabase.name
output assetsStorageAccount string = assetsStorage.name
output vnetName string = vnet.name
