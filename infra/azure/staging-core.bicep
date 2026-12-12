// staging-core.bicep — Standalone single-client deployment
// Provisions: VNet, PostgreSQL, App Service, Front Door, Blob Storage, Key Vault,
// Application Insights, Logic Apps, Metric Alerts, GitHub OIDC identity.

targetScope = 'resourceGroup'

// ─── Parameters ────────────────────────────────────────────────────────────────

@description('Short lowercase name used as prefix for all resources (e.g. "notes")')
@minLength(2)
@maxLength(12)
param appName string

@description('Azure region')
param location string = resourceGroup().location

@description('Custom domain for Front Door (e.g. notes.example.com). Leave empty for default *.azurefd.net.')
param customDomain string = ''

@description('GitHub organization or personal account name')
param githubOrg string

@description('GitHub repository name')
param githubRepo string

@description('GitHub environment name for OIDC federation (default: staging)')
param githubEnvironment string = 'staging'

@description('PostgreSQL administrator password')
@secure()
param adminPassword string

@description('Client UUID — unique identifier bound into sessions and storage paths')
param clientId string = newGuid()

@description('PostgreSQL runtime login password')
@secure()
param runtimePassword string

@description('App session signing secret (>=32 chars)')
@secure()
param authSecret string

@description('MFA encryption key (32 bytes, base64)')
@secure()
param mfaEncryptionKey string

@description('Cron endpoint bearer secret')
@secure()
param cronSecret string

@description('Action group resource ID for metric alerts (leave empty to skip alerts)')
param actionGroupId string = ''

@description('Enable scheduled Logic App jobs')
param scheduledJobsEnabled bool = false

@description('Node.js version for App Service')
param nodeVersion string = '22-lts'

// ─── Variables ─────────────────────────────────────────────────────────────────

var prefix = toLower(appName)
var vnetName = 'vnet-${prefix}'
var pgServerName = 'pg-${prefix}'
var pgDatabaseName = '${prefix}_staging'
var pgRuntimeLogin = '${prefix}_app_staging'
var planName = 'plan-${prefix}'
var webAppName = 'app-${prefix}'
var storageAccountName = replace('st${prefix}${uniqueString(resourceGroup().id)}', '-', '')
var blobContainerName = '${prefix}-${clientId}'
var kvName = 'kv-${prefix}-${uniqueString(resourceGroup().id)}'
var fdProfileName = 'fd-${prefix}'
var fdEndpointName = 'fde-${prefix}'
var logWorkspaceName = 'log-${prefix}'
var appInsightsName = 'ai-${prefix}'
var deployIdentityName = 'id-deploy-${prefix}'
var webIdentityId = webApp.identity.principalId

// ─── Networking ────────────────────────────────────────────────────────────────

resource vnet 'Microsoft.Network/virtualNetworks@2024-01-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.40.0.0/16'] }
    subnets: [
      {
        name: 'app'
        properties: {
          addressPrefix: '10.40.0.0/24'
          delegations: [
            {
              name: 'appServiceDelegation'
              properties: { serviceName: 'Microsoft.Web/serverFarms' }
            }
          ]
        }
      }
      {
        name: 'postgres'
        properties: {
          addressPrefix: '10.40.1.0/24'
          delegations: [
            {
              name: 'postgresDelegation'
              properties: { serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers' }
            }
          ]
        }
      }
      {
        name: 'private-endpoints'
        properties: {
          addressPrefix: '10.40.2.0/24'
        }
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
  name: '${vnetName}-pg-link'
  location: 'global'
  properties: {
    virtualNetwork: { id: vnet.id }
    registrationEnabled: false
  }
}

resource dnsBlob 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.blob.core.windows.net'
  location: 'global'
}

resource dnsBlobLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsBlob
  name: '${vnetName}-blob-link'
  location: 'global'
  properties: {
    virtualNetwork: { id: vnet.id }
    registrationEnabled: false
  }
}

resource dnsVault 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.vaultcore.azure.net'
  location: 'global'
}

resource dnsVaultLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: dnsVault
  name: '${vnetName}-kv-link'
  location: 'global'
  properties: {
    virtualNetwork: { id: vnet.id }
    registrationEnabled: false
  }
}

// ─── PostgreSQL ────────────────────────────────────────────────────────────────

resource pgServer 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: pgServerName
  location: location
  sku: {
    name: 'Standard_B1ms'
    tier: 'Burstable'
  }
  properties: {
    version: '16'
    administratorLogin: '${prefix}_admin'
    administratorLoginPassword: adminPassword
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

resource pgDatabase 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = {
  parent: pgServer
  name: pgDatabaseName
  properties: { charset: 'UTF8', collation: 'en_US.utf8' }
}

// ─── Blob Storage ──────────────────────────────────────────────────────────────

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: take(storageAccountName, 24)
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    publicNetworkAccess: 'Disabled'
    networkAcls: { defaultAction: 'Deny', bypass: 'None' }
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storageAccount
  name: 'default'
  properties: {
    deleteRetentionPolicy: { enabled: true, days: 7 }
    containerDeleteRetentionPolicy: { enabled: true, days: 7 }
  }
}

resource blobContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: blobContainerName
  properties: { publicAccess: 'None' }
}

resource blobPe 'Microsoft.Network/privateEndpoints@2024-01-01' = {
  name: 'pe-blob-${prefix}'
  location: location
  properties: {
    subnet: { id: vnet.properties.subnets[2].id }
    privateLinkServiceConnections: [
      {
        name: 'blob'
        properties: {
          privateLinkServiceId: storageAccount.id
          groupIds: ['blob']
        }
      }
    ]
  }
}

resource blobPeDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-01-01' = {
  parent: blobPe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'blob'
        properties: { privateDnsZoneId: dnsBlob.id }
      }
    ]
  }
}

// ─── Key Vault ─────────────────────────────────────────────────────────────────

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: take(kvName, 24)
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    publicNetworkAccess: 'Disabled'
    networkAcls: { defaultAction: 'Deny', bypass: 'None' }
  }
}

resource kvPe 'Microsoft.Network/privateEndpoints@2024-01-01' = {
  name: 'pe-kv-${prefix}'
  location: location
  properties: {
    subnet: { id: vnet.properties.subnets[2].id }
    privateLinkServiceConnections: [
      {
        name: 'vault'
        properties: {
          privateLinkServiceId: keyVault.id
          groupIds: ['vault']
        }
      }
    ]
  }
}

resource kvPeDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-01-01' = {
  parent: kvPe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'vault'
        properties: { privateDnsZoneId: dnsVault.id }
      }
    ]
  }
}

// Key Vault secrets
resource secretDbUrl 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'database-url'
  properties: {
    value: 'postgresql://${pgRuntimeLogin}:${runtimePassword}@${pgServer.properties.fullyQualifiedDomainName}:5432/${pgDatabaseName}?sslmode=verify-full'
  }
}

resource secretMigrationDbUrl 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'migration-database-url'
  properties: {
    value: 'postgresql://${prefix}_admin:${adminPassword}@${pgServer.properties.fullyQualifiedDomainName}:5432/${pgDatabaseName}?sslmode=verify-full'
  }
}

resource secretAuthSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'auth-secret'
  properties: { value: authSecret }
}

resource secretMfaKey 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'mfa-encryption-key'
  properties: { value: mfaEncryptionKey }
}

resource secretStorageConn 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'azure-storage-connection-string'
  properties: {
    value: 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=core.windows.net'
  }
}

resource secretCron 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: keyVault
  name: 'cron-secret'
  properties: { value: cronSecret }
}

// Per-secret RBAC: app identity reads ONLY runtime secrets (never migration-database-url)
var kvSecretsUserRole = '4633458b-17de-408a-b874-0445c86b69e6' // Key Vault Secrets User

resource rbacDbUrl 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretDbUrl.id, webIdentityId, kvSecretsUserRole)
  scope: secretDbUrl
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole)
    principalId: webIdentityId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAuthSecret 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretAuthSecret.id, webIdentityId, kvSecretsUserRole)
  scope: secretAuthSecret
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole)
    principalId: webIdentityId
    principalType: 'ServicePrincipal'
  }
}

resource rbacMfaKey 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretMfaKey.id, webIdentityId, kvSecretsUserRole)
  scope: secretMfaKey
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole)
    principalId: webIdentityId
    principalType: 'ServicePrincipal'
  }
}

resource rbacStorageConn 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretStorageConn.id, webIdentityId, kvSecretsUserRole)
  scope: secretStorageConn
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole)
    principalId: webIdentityId
    principalType: 'ServicePrincipal'
  }
}

resource rbacCron 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretCron.id, webIdentityId, kvSecretsUserRole)
  scope: secretCron
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole)
    principalId: webIdentityId
    principalType: 'ServicePrincipal'
  }
}

// ─── Logging ───────────────────────────────────────────────────────────────────

resource logWorkspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logWorkspaceName
  location: location
  properties: { retentionInDays: 30, sku: { name: 'PerGB2018' } }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logWorkspace.id
  }
}

// ─── App Service ───────────────────────────────────────────────────────────────

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: planName
  location: location
  kind: 'linux'
  sku: { name: 'B1', tier: 'Basic' }
  properties: { reserved: true }
}

resource webApp 'Microsoft.Web/sites@2024-04-01' = {
  name: webAppName
  location: location
  kind: 'app,linux'
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    virtualNetworkSubnetId: vnet.properties.subnets[0].id
    vnetRouteAllEnabled: true
    siteConfig: {
      linuxFxVersion: 'NODE|${nodeVersion}'
      alwaysOn: true
      http20Enabled: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      healthCheckPath: '/api/health'
      ipSecurityRestrictions: [
        {
          name: 'AllowFrontDoor'
          action: 'Allow'
          priority: 100
          tag: 'ServiceTag'
          ipAddress: 'AzureFrontDoor.Backend'
          headers: {
            'x-azure-fdid': [fdProfile.properties.frontDoorId]
          }
        }
      ]
      ipSecurityRestrictionsDefaultAction: 'Deny'
      scmIpSecurityRestrictionsUseMain: true
      appSettings: [
        { name: 'NODE_ENV', value: 'production' }
        { name: 'DEPLOYMENT_ENV', value: 'staging' }
        { name: 'CLIENT_ID', value: clientId }
        { name: 'DATABASE_NAME', value: pgDatabaseName }
        { name: 'DATABASE_ROLE', value: pgRuntimeLogin }
        { name: 'FRONT_DOOR_ID', value: fdProfile.properties.frontDoorId }
        { name: 'SITE_URL', value: customDomain != '' ? 'https://${customDomain}' : 'https://${fdEndpoint.properties.hostName}' }
        { name: 'AZURE_STORAGE_CONTAINER', value: blobContainerName }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'SCM_DO_BUILD_DURING_DEPLOYMENT', value: 'false' }
        { name: 'DATABASE_URL', value: '@Microsoft.KeyVault(VaultName=${keyVault.name};SecretName=database-url)' }
        { name: 'AUTH_SECRET', value: '@Microsoft.KeyVault(VaultName=${keyVault.name};SecretName=auth-secret)' }
        { name: 'MFA_ENCRYPTION_KEY', value: '@Microsoft.KeyVault(VaultName=${keyVault.name};SecretName=mfa-encryption-key)' }
        { name: 'AZURE_STORAGE_CONNECTION_STRING', value: '@Microsoft.KeyVault(VaultName=${keyVault.name};SecretName=azure-storage-connection-string)' }
        { name: 'CRON_SECRET', value: '@Microsoft.KeyVault(VaultName=${keyVault.name};SecretName=cron-secret)' }
      ]
    }
    clientAffinityEnabled: false
  }
}

resource webAppBasicAuthFtp 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: webApp
  name: 'ftp'
  properties: { allow: false }
}

resource webAppBasicAuthScm 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: webApp
  name: 'scm'
  properties: { allow: false }
}

// ─── Front Door ────────────────────────────────────────────────────────────────

resource fdProfile 'Microsoft.Cdn/profiles@2024-02-01' = {
  name: fdProfileName
  location: 'global'
  sku: { name: 'Standard_AzureFrontDoor' }
}

resource fdEndpoint 'Microsoft.Cdn/profiles/afdEndpoints@2024-02-01' = {
  parent: fdProfile
  name: fdEndpointName
  location: 'global'
  properties: { enabledState: 'Enabled' }
}

resource fdOriginGroup 'Microsoft.Cdn/profiles/originGroups@2024-02-01' = {
  parent: fdProfile
  name: 'og-${prefix}'
  properties: {
    loadBalancingSettings: {
      sampleSize: 4
      successfulSamplesRequired: 3
    }
    healthProbeSettings: {
      probePath: '/api/health'
      probeRequestType: 'GET'
      probeProtocol: 'Https'
      probeIntervalInSeconds: 60
    }
  }
}

resource fdOrigin 'Microsoft.Cdn/profiles/originGroups/origins@2024-02-01' = {
  parent: fdOriginGroup
  name: 'origin-${prefix}'
  properties: {
    hostName: webApp.properties.defaultHostName
    httpPort: 80
    httpsPort: 443
    originHostHeader: webApp.properties.defaultHostName
    priority: 1
    weight: 1000
    enforceCertificateNameCheck: true
  }
}

resource fdRoute 'Microsoft.Cdn/profiles/afdEndpoints/routes@2024-02-01' = {
  parent: fdEndpoint
  name: 'route-${prefix}'
  properties: {
    originGroup: { id: fdOriginGroup.id }
    supportedProtocols: ['Http', 'Https']
    patternsToMatch: ['/*']
    forwardingProtocol: 'HttpsOnly'
    httpsRedirect: 'Enabled'
    linkToDefaultDomain: 'Enabled'
  }
  dependsOn: [fdOrigin]
}

// Custom domain (conditional)
resource fdCustomDomain 'Microsoft.Cdn/profiles/customDomains@2024-02-01' = if (customDomain != '') {
  parent: fdProfile
  name: replace(customDomain, '.', '-')
  properties: {
    hostName: customDomain
    tlsSettings: {
      certificateType: 'ManagedCertificate'
      minimumTlsVersion: 'TLS12'
    }
  }
}

// ─── GitHub OIDC Deployment Identity ───────────────────────────────────────────

resource deployIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: deployIdentityName
  location: location
}

resource deployIdentityFedCred 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  parent: deployIdentity
  name: 'github-${githubRepo}-${githubEnvironment}'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: 'repo:${githubOrg}/${githubRepo}:environment:${githubEnvironment}'
    audiences: ['api://AzureADTokenExchange']
  }
}

var websiteContributorRole = 'de139f84-1756-47ae-9be6-808fbbe84772' // Website Contributor

resource rbacDeploy 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(webApp.id, deployIdentity.id, websiteContributorRole)
  scope: webApp
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', websiteContributorRole)
    principalId: deployIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ─── Logic Apps (Scheduled Cron Jobs) ──────────────────────────────────────────

resource cronCleanup 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-${prefix}-daily-cleanup'
  location: location
  properties: {
    state: scheduledJobsEnabled ? 'Enabled' : 'Disabled'
    definition: {
      '$schema': 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
      contentVersion: '1.0.0.0'
      triggers: {
        daily: {
          type: 'Recurrence'
          recurrence: {
            frequency: 'Day'
            interval: 1
            schedule: { hours: [6], minutes: [0] }
            timeZone: 'AUS Eastern Standard Time'
          }
        }
      }
      actions: {
        callCleanup: {
          type: 'Http'
          inputs: {
            method: 'POST'
            uri: customDomain != '' ? 'https://${customDomain}/api/cron/cleanup' : 'https://${fdEndpoint.properties.hostName}/api/cron/cleanup'
            headers: { Authorization: 'Bearer @{parameters(\'cronSecret\')}' }
          }
          runtimeConfiguration: { secureData: { properties: ['inputs', 'outputs'] } }
        }
      }
      parameters: {
        cronSecret: { type: 'SecureString' }
      }
    }
    parameters: {
      cronSecret: { value: cronSecret }
    }
  }
}

resource cronProcessing 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-${prefix}-hourly-processing'
  location: location
  properties: {
    state: scheduledJobsEnabled ? 'Enabled' : 'Disabled'
    definition: {
      '$schema': 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
      contentVersion: '1.0.0.0'
      triggers: {
        hourly: {
          type: 'Recurrence'
          recurrence: { frequency: 'Hour', interval: 1 }
        }
      }
      actions: {
        callProcessing: {
          type: 'Http'
          inputs: {
            method: 'POST'
            uri: customDomain != '' ? 'https://${customDomain}/api/cron/processing' : 'https://${fdEndpoint.properties.hostName}/api/cron/processing'
            headers: { Authorization: 'Bearer @{parameters(\'cronSecret\')}' }
          }
          runtimeConfiguration: { secureData: { properties: ['inputs', 'outputs'] } }
        }
      }
      parameters: {
        cronSecret: { type: 'SecureString' }
      }
    }
    parameters: {
      cronSecret: { value: cronSecret }
    }
  }
}

// ─── Metric Alerts ─────────────────────────────────────────────────────────────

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
        {
          name: 'OriginHealthLow'
          metricName: 'OriginHealthPercentage'
          operator: 'LessThan'
          threshold: 90
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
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
        {
          name: 'FrontDoor5xx'
          metricName: 'Percentage5XXX'
          operator: 'GreaterThan'
          threshold: 5
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

resource alertApp5xx 'Microsoft.Insights/metricAlerts@2018-03-01' = if (actionGroupId != '') {
  name: 'alert-${prefix}-app-5xx'
  location: 'global'
  properties: {
    severity: 2
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    scopes: [webApp.id]
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'App5xxCount'
          metricName: 'Http5xx'
          operator: 'GreaterThan'
          threshold: 5
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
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
        {
          name: 'DbConnectionFailures'
          metricName: 'connections_failed'
          operator: 'GreaterThan'
          threshold: 5
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

resource alertCronFail 'Microsoft.Insights/metricAlerts@2018-03-01' = if (actionGroupId != '') {
  name: 'alert-${prefix}-cron-failures'
  location: 'global'
  properties: {
    severity: 2
    evaluationFrequency: 'PT1M'
    windowSize: 'PT1H'
    scopes: [cronCleanup.id, cronProcessing.id]
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'CronRunsFailed'
          metricName: 'RunsFailed'
          operator: 'GreaterThan'
          threshold: 0
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

// ─── Outputs ───────────────────────────────────────────────────────────────────

output webAppName string = webApp.name
output webAppDefaultHostName string = webApp.properties.defaultHostName
output webAppIdentityId string = webIdentityId
output frontDoorId string = fdProfile.properties.frontDoorId
output frontDoorEndpoint string = fdEndpoint.properties.hostName
output keyVaultName string = keyVault.name
output keyVaultUri string = keyVault.properties.vaultUri
output storageAccountName string = storageAccount.name
output pgServerFqdn string = pgServer.properties.fullyQualifiedDomainName
output pgDatabaseName string = pgDatabaseName
output pgRuntimeLogin string = pgRuntimeLogin
output clientId string = clientId
output deployIdentityClientId string = deployIdentity.properties.clientId
output appInsightsConnectionString string = appInsights.properties.ConnectionString
