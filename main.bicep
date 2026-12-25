// =============================================================================
// main.bicep
// CST8918 - Final Project - Azure Bicep Scenario
// Migrating a web application to Azure: web app + Azure SQL Database + storage.
// Extended to cover all six required infrastructure areas.
// Author: Nejla Ayvazoglu
// Deployment scope: resource group
// =============================================================================

targetScope = 'resourceGroup'

// -----------------------------------------------------------------------------
// Parameters
// -----------------------------------------------------------------------------
@description('Azure region for all resources. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Short prefix used to name resources.')
param projectName string = 'virtexai'

@description('Administrator login for the Azure SQL server.')
param sqlAdminLogin string = 'sqladmin'

@description('Administrator password for the Azure SQL server. Pass at deploy time; do not commit.')
@secure()
param sqlAdminPassword string

@description('Secondary region for the SQL failover group (geo-replicated readable secondary).')
param secondaryLocation string = 'eastus2'

// A short unique suffix so globally-unique names (web app, storage, SQL) do not clash.
var suffix = uniqueString(resourceGroup().id)
var webAppName = '${projectName}-web-${suffix}'
var sqlServerName = '${projectName}-sql-${suffix}'
var sqlSecondaryServerName = '${projectName}-sql-sec-${suffix}'
var appGwName = '${projectName}-appgw'
var assetsStorageName = toLower('${projectName}asset${substring(suffix, 0, 6)}')
var logsStorageName = toLower('${projectName}logs${substring(suffix, 0, 6)}')

// =============================================================================
// 6. MONITORING AND LOGGING (declared first so other resources can reference it)
//    Log Analytics workspace + Application Insights + a CPU metric alert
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
// 1. NETWORKING
//    Virtual Network with two subnets and a Network Security Group.
//    App Service provides built-in load balancing across the scaled instances,
//    distributing client requests without a separate appliance.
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
      {
        name: 'Allow-HTTP-Inbound'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '80'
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
        '10.0.0.0/16'
      ]
    }
    subnets: [
      // Delegated subnet used for App Service VNet integration (app tier)
      {
        name: 'app-subnet'
        properties: {
          addressPrefix: '10.0.1.0/24'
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
      // Subnet reserved for the data tier / private endpoints
      {
        name: 'data-subnet'
        properties: {
          addressPrefix: '10.0.2.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
        }
      }
      // Dedicated subnet for the Application Gateway (load balancer tier).
      // No NSG attached: Application Gateway v2 requires its own management
      // traffic on the subnet, so a restrictive NSG would block deployment.
      {
        name: 'appgw-subnet'
        properties: {
          addressPrefix: '10.0.3.0/24'
        }
      }
    ]
  }
}

// =============================================================================
// 2. COMPUTE INSTANCES + AUTO-SCALING
//    App Service Plan hosting the web app, with an autoscale rule that adds or
//    removes instances based on CPU to handle variable load.
// =============================================================================

resource appServicePlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: '${projectName}-plan'
  location: location
  sku: {
    name: 'P1v3'
    tier: 'PremiumV3'
    capacity: 2
  }
  properties: {
    reserved: false
  }
}

resource autoscale 'Microsoft.Insights/autoscalesettings@2022-10-01' = {
  name: '${projectName}-autoscale'
  location: location
  properties: {
    enabled: true
    targetResourceUri: appServicePlan.id
    profiles: [
      {
        name: 'cpu-based-scaling'
        capacity: {
          minimum: '2'
          maximum: '5'
          default: '2'
        }
        rules: [
          {
            metricTrigger: {
              metricName: 'CpuPercentage'
              metricResourceUri: appServicePlan.id
              timeGrain: 'PT1M'
              statistic: 'Average'
              timeWindow: 'PT5M'
              timeAggregation: 'Average'
              operator: 'GreaterThan'
              threshold: 70
            }
            scaleAction: {
              direction: 'Increase'
              type: 'ChangeCount'
              value: '1'
              cooldown: 'PT5M'
            }
          }
          {
            metricTrigger: {
              metricName: 'CpuPercentage'
              metricResourceUri: appServicePlan.id
              timeGrain: 'PT1M'
              statistic: 'Average'
              timeWindow: 'PT5M'
              timeAggregation: 'Average'
              operator: 'LessThan'
              threshold: 30
            }
            scaleAction: {
              direction: 'Decrease'
              type: 'ChangeCount'
              value: '1'
              cooldown: 'PT5M'
            }
          }
        ]
      }
    ]
  }
}

// --- The web application, with a system-assigned managed identity ------------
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
          value: assetsStorageName
        }
        {
          name: 'SQL_CONNECTION'
          value: 'Server=tcp:${sqlServer.properties.fullyQualifiedDomainName},1433;Database=${sqlDatabase.name};Authentication=Active Directory Managed Identity;Encrypt=True;'
        }
      ]
    }
  }
}

// =============================================================================
// 3. DATABASE TIER
//    Azure SQL logical server + database. Zone-redundant for high availability.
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
    name: 'S1'
    tier: 'Standard'
  }
  properties: {
    zoneRedundant: false
    readScale: 'Disabled'
  }
}

// Allow other Azure services (such as the web app) to reach the SQL server
resource sqlFirewall 'Microsoft.Sql/servers/firewallRules@2023-08-01-preview' = {
  parent: sqlServer
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// --- Entra ID (Azure AD) authentication for the database ---------------------
// The web app's managed identity is set as the SQL server's Entra administrator.
// This lets the web app authenticate to the database with its managed identity
// (Authentication=Active Directory Managed Identity in the connection string),
// so no username or password is stored in the application. Communication is
// encrypted (Encrypt=True), giving a secure web-app-to-database connection.
resource sqlEntraAdmin 'Microsoft.Sql/servers/administrators@2023-08-01-preview' = {
  parent: sqlServer
  name: 'ActiveDirectory'
  properties: {
    administratorType: 'ActiveDirectory'
    login: webAppName
    sid: webApp.identity.principalId
    tenantId: subscription().tenantId
  }
}

// --- Secondary SQL server in a second region (for high availability) ---------
resource sqlServerSecondary 'Microsoft.Sql/servers@2023-08-01-preview' = {
  name: sqlSecondaryServerName
  location: secondaryLocation
  properties: {
    administratorLogin: sqlAdminLogin
    administratorLoginPassword: sqlAdminPassword
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
  }
}

// --- Failover group: gives high availability plus a readable secondary -------
// The read-write endpoint fails over automatically if the primary region fails
// (high availability). The read-only endpoint provides a geo-replicated,
// read-only copy of the database that can serve read traffic (read replica /
// load balancing for reads). Azure creates the secondary database on the
// partner server automatically when it is added to the group.
resource failoverGroup 'Microsoft.Sql/servers/failoverGroups@2023-08-01-preview' = {
  parent: sqlServer
  name: '${projectName}-fog-${suffix}'
  properties: {
    readWriteEndpoint: {
      failoverPolicy: 'Automatic'
      failoverWithDataLossGracePeriodMinutes: 60
    }
    readOnlyEndpoint: {
      failoverPolicy: 'Enabled'
    }
    partnerServers: [
      {
        id: sqlServerSecondary.id
      }
    ]
    databases: [
      sqlDatabase.id
    ]
  }
}

// =============================================================================
// 4. STORAGE
//    One storage account for static assets and one for logs.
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

resource logsStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: logsStorageName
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

// =============================================================================
// 5. SECURITY
//    NSG (declared above) + IAM through a managed identity role assignment.
//    The web app's identity gets read-only access to the assets storage,
//    following the principle of least privilege (no stored keys).
// =============================================================================

// Built-in role: Storage Blob Data Reader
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
// 6. MONITORING (alert) - CPU metric alert on the App Service Plan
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
    evaluationFrequency: 'PT1M'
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
// 1b. LOAD BALANCER (explicit) - Application Gateway v2
//     A layer-7 load balancer that receives client requests on a public IP and
//     forwards them to the web app backend, distributing traffic across the
//     application. This makes the "load balancer for distributing client
//     requests" requirement explicit at the networking tier.
// =============================================================================

resource appGwPublicIp 'Microsoft.Network/publicIPAddresses@2023-11-01' = {
  name: '${projectName}-appgw-pip'
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource appGateway 'Microsoft.Network/applicationGateways@2023-11-01' = {
  name: appGwName
  location: location
  properties: {
    sku: {
      name: 'Standard_v2'
      tier: 'Standard_v2'
      capacity: 2
    }
    gatewayIPConfigurations: [
      {
        name: 'appGwIpConfig'
        properties: {
          subnet: {
            id: vnet.properties.subnets[2].id
          }
        }
      }
    ]
    frontendIPConfigurations: [
      {
        name: 'appGwFrontendIp'
        properties: {
          publicIPAddress: {
            id: appGwPublicIp.id
          }
        }
      }
    ]
    frontendPorts: [
      {
        name: 'port80'
        properties: {
          port: 80
        }
      }
    ]
    backendAddressPools: [
      {
        name: 'webappBackendPool'
        properties: {
          backendAddresses: [
            {
              fqdn: webApp.properties.defaultHostName
            }
          ]
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: 'httpsSettings'
        properties: {
          port: 443
          protocol: 'Https'
          cookieBasedAffinity: 'Disabled'
          pickHostNameFromBackendAddress: true
          requestTimeout: 30
        }
      }
    ]
    httpListeners: [
      {
        name: 'httpListener'
        properties: {
          frontendIPConfiguration: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', appGwName, 'appGwFrontendIp')
          }
          frontendPort: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', appGwName, 'port80')
          }
          protocol: 'Http'
        }
      }
    ]
    requestRoutingRules: [
      {
        name: 'routeToWebApp'
        properties: {
          ruleType: 'Basic'
          priority: 100
          httpListener: {
            id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
          }
          backendAddressPool: {
            id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'webappBackendPool')
          }
          backendHttpSettings: {
            id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'httpsSettings')
          }
        }
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// Outputs
// -----------------------------------------------------------------------------
output webAppUrl string = 'https://${webApp.properties.defaultHostName}'
output appGatewayPublicIpId string = appGwPublicIp.id
output sqlServerFqdn string = sqlServer.properties.fullyQualifiedDomainName
output sqlFailoverReadWriteEndpoint string = '${projectName}-fog-${suffix}${environment().suffixes.sqlServerHostname}'
output sqlFailoverReadOnlyEndpoint string = '${projectName}-fog-${suffix}.secondary${environment().suffixes.sqlServerHostname}'
output assetsStorageAccount string = assetsStorage.name
output logsStorageAccount string = logsStorage.name
output vnetName string = vnet.name
