// shared-foundation.bicep — Multi-tenant shared infrastructure
// Created once; individual businesses added via business.bicep.
// Provides: VNet, shared PostgreSQL server, shared App Service Plan,
// shared Front Door profile, Ops Key Vault, Log Analytics, Private DNS.

targetScope = 'resourceGroup'

@description('Short lowercase prefix for all shared resources (e.g. "notes")')
@minLength(2)
@maxLength(12)
param appName string

@description('Azure region')
param location string = resourceGroup().location

@description('PostgreSQL administrator login')
param pgAdminLogin string = '${toLower(appName)}_admin'

@description('PostgreSQL administrator password')
@secure()
param pgAdminPassword string

@description('Action group resource ID for metric alerts (leave empty to skip)')
param actionGroupId string = ''

var prefix = toLower(appName)

// ─── Networking ────────────────────────────────────────────────────────────────

resource vnet 'Microsoft.Network/virtualNetworks@2024-01-01' = {
  name: 'vnet-${prefix}'
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.40.0.0/16'] }
    subnets: [
      {
        name: 'app'
        properties: {
          addressPrefix: '10.40.0.0/24'
          delegations: [
            { name: 'appServiceDelegation', properties: { serviceName: 'Microsoft.Web/serverFarms' } }
          ]
        }
      }
      {
        name: 'postgres'
        properties: {
          addressPrefix: '10.40.1.0/24'
          delegations: [
            { name: 'postgresDelegation', properties: { serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers' } }
          ]
        }
      }
      {
        name: 'private-endpoints'
        properties: { addressPrefix: '10.40.2.0/24' }
      }
    ]
  }
}

// ─── Private DNS Zones ─────────────────────────────────────────────────────────

resource dnsPostgres 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.postgres.database.azure.com'
  location: 'global'
}

resource dnsPostgresLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsPostgres
  name: 'vnet-pg-link'
  location: 'global'
  properties: { virtualNetwork: { id: vnet.id }, registrationEnabled: false }
}

resource dnsBlob 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.blob.core.windows.net'
  location: 'global'
}

resource dnsBlobLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsBlob
  name: 'vnet-blob-link'
  location: 'global'
  properties: { virtualNetwork: { id: vnet.id }, registrationEnabled: false }
}

resource dnsVault 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.vaultcore.azure.net'
  location: 'global'
}

resource dnsVaultLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsVault
  name: 'vnet-kv-link'
  location: 'global'
  properties: { virtualNetwork: { id: vnet.id }, registrationEnabled: false }
}

// ─── Shared PostgreSQL Server ──────────────────────────────────────────────────

resource pgServer 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: 'pg-${prefix}'
  location: location
  sku: { name: 'Standard_B2s', tier: 'Burstable' }
  properties: {
    version: '16'
    administratorLogin: pgAdminLogin
    administratorLoginPassword: pgAdminPassword
    storage: { storageSizeGB: 32, autoGrow: 'Enabled' }
    backup: { backupRetentionDays: 7, geoRedundantBackup: 'Disabled' }
    network: {
      delegatedSubnetResourceId: vnet.properties.subnets[1].id
      privateDnsZoneArmResourceId: dnsPostgres.id
      publicNetworkAccess: 'Disabled'
    }
    highAvailability: { mode: 'Disabled' }
  }
}

// ─── Shared App Service Plan ───────────────────────────────────────────────────

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: 'plan-${prefix}'
  location: location
  kind: 'linux'
  sku: { name: 'B2', tier: 'Basic' }
  properties: { reserved: true }
}

// ─── Shared Front Door Profile ─────────────────────────────────────────────────

resource fdProfile 'Microsoft.Cdn/profiles@2024-02-01' = {
  name: 'fd-${prefix}'
  location: 'global'
  sku: { name: 'Standard_AzureFrontDoor' }
}

// ─── Log Analytics ─────────────────────────────────────────────────────────────

resource logWorkspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${prefix}'
  location: location
  properties: { retentionInDays: 30, sku: { name: 'PerGB2018' } }
}

// ─── Ops Key Vault (shared admin credentials — apps NEVER access this) ─────────

resource opsKeyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: take('kv-${prefix}-ops-${uniqueString(resourceGroup().id)}', 24)
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    publicNetworkAccess: 'Disabled'
    networkAcls: { defaultAction: 'Deny', bypass: 'AzureServices' }
  }
}

resource opsSecretPgLogin 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: opsKeyVault
  name: 'pg-admin-login'
  properties: { value: pgAdminLogin }
}

resource opsSecretPgPassword 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: opsKeyVault
  name: 'pg-admin-password'
  properties: { value: pgAdminPassword }
}

// ─── Shared Metric Alerts ──────────────────────────────────────────────────────

resource alertFdHealth 'Microsoft.Insights/metricAlerts@2018-03-01' = if (actionGroupId != '') {
  name: 'alert-${prefix}-fd-origin-health'
  location: 'global'
  properties: {
    severity: 1
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    scopes: [fdProfile.id]
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        { name: 'OriginHealthLow', metricName: 'OriginHealthPercentage', operator: 'LessThan', threshold: 90, timeAggregation: 'Average', criterionType: 'StaticThresholdCriterion' }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

resource alertFd5xx 'Microsoft.Insights/metricAlerts@2018-03-01' = if (actionGroupId != '') {
  name: 'alert-${prefix}-fd-5xx'
  location: 'global'
  properties: {
    severity: 2
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    scopes: [fdProfile.id]
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        { name: 'FrontDoor5xx', metricName: 'Percentage5XXX', operator: 'GreaterThan', threshold: 5, timeAggregation: 'Average', criterionType: 'StaticThresholdCriterion' }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

resource alertDbFail 'Microsoft.Insights/metricAlerts@2018-03-01' = if (actionGroupId != '') {
  name: 'alert-${prefix}-db-failures'
  location: 'global'
  properties: {
    severity: 2
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    scopes: [pgServer.id]
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        { name: 'DbConnectionFailures', metricName: 'connections_failed', operator: 'GreaterThan', threshold: 5, timeAggregation: 'Total', criterionType: 'StaticThresholdCriterion' }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

// ─── Outputs ───────────────────────────────────────────────────────────────────

output vnetId string = vnet.id
output appSubnetId string = vnet.properties.subnets[0].id
output privateEndpointSubnetId string = vnet.properties.subnets[2].id
output pgServerName string = pgServer.name
output pgServerFqdn string = pgServer.properties.fullyQualifiedDomainName
output pgAdminLogin string = pgAdminLogin
output planId string = plan.id
output fdProfileName string = fdProfile.name
output fdProfileId string = fdProfile.id
output frontDoorId string = fdProfile.properties.frontDoorId
output logWorkspaceId string = logWorkspace.id
output opsKeyVaultName string = opsKeyVault.name
output dnsBlobId string = dnsBlob.id
output dnsVaultId string = dnsVault.id
