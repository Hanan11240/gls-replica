// business.bicep — Per-business resources on shared foundation
// Each business gets its own: database, runtime login, App Service, Blob Storage,
// Key Vault, Front Door endpoint, Application Insights, Logic Apps, metric alerts.

targetScope = 'resourceGroup'

// ─── Parameters ────────────────────────────────────────────────────────────────

@description('Short lowercase business prefix (e.g. "acme")')
@minLength(2)
@maxLength(12)
param businessPrefix string

@description('Shared app name prefix from foundation')
param appName string

@description('Azure region')
param location string = resourceGroup().location

@description('Client UUID bound into sessions and storage paths')
param clientId string = newGuid()

@description('Shared App Service Plan resource ID')
param planId string

@description('Shared VNet app subnet ID')
param appSubnetId string

@description('Shared VNet private-endpoints subnet ID')
param privateEndpointSubnetId string

@description('Shared PostgreSQL server name')
param pgServerName string

@description('Shared Front Door profile name')
param fdProfileName string

@description('Shared Front Door ID (UUID)')
param frontDoorId string

@description('Shared Log Analytics workspace ID')
param logWorkspaceId string

@description('Shared private DNS zone ID for blobs')
param dnsBlobId string

@description('Shared private DNS zone ID for Key Vault')
param dnsVaultId string

@description('Custom domain (leave empty for *.azurefd.net)')
param customDomain string = ''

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

@description('Keep existing Key Vault secrets on redeployment')
param keepExistingSecrets bool = true

@description('Enable scheduled Logic App jobs')
param scheduledJobsEnabled bool = false

@description('GitHub org/account for OIDC')
param githubOrg string = ''

@description('GitHub repository for OIDC')
param githubRepo string = ''

@description('GitHub environment for OIDC')
param githubEnvironment string = 'staging'

@description('Action group resource ID for alerts (leave empty to skip)')
param actionGroupId string = ''

@description('Node.js version')
param nodeVersion string = '22-lts'

var prefix = toLower(businessPrefix)
var pgDatabaseName = '${toLower(appName)}_client_${prefix}_staging'
var pgRuntimeLogin = '${toLower(appName)}_app_${prefix}_staging'
var blobContainerName = '${toLower(appName)}-${clientId}'

// ─── Database on shared server ─────────────────────────────────────────────────

resource pgServer 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' existing = {
  name: pgServerName
}

resource pgDatabase 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = {
  parent: pgServer
  name: pgDatabaseName
  properties: { charset: 'UTF8', collation: 'en_US.utf8' }
}

// ─── Blob Storage ──────────────────────────────────────────────────────────────

var storageAccountName = take(replace('st${prefix}${uniqueString(resourceGroup().id, prefix)}', '-', ''), 24)

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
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
    subnet: { id: privateEndpointSubnetId }
    privateLinkServiceConnections: [
      { name: 'blob', properties: { privateLinkServiceId: storageAccount.id, groupIds: ['blob'] } }
    ]
  }
}

resource blobPeDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-01-01' = {
  parent: blobPe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      { name: 'blob', properties: { privateDnsZoneId: dnsBlobId } }
    ]
  }
}

// ─── Key Vault ─────────────────────────────────────────────────────────────────

var kvName = take('kv-${prefix}-${uniqueString(resourceGroup().id, prefix)}', 24)

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: kvName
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
    subnet: { id: privateEndpointSubnetId }
    privateLinkServiceConnections: [
      { name: 'vault', properties: { privateLinkServiceId: keyVault.id, groupIds: ['vault'] } }
    ]
  }
}

resource kvPeDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-01-01' = {
  parent: kvPe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      { name: 'vault', properties: { privateDnsZoneId: dnsVaultId } }
    ]
  }
}

// Secrets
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
    value: 'postgresql://${toLower(appName)}_admin:PLACEHOLDER_USE_OPS_VAULT@${pgServer.properties.fullyQualifiedDomainName}:5432/${pgDatabaseName}?sslmode=verify-full'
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

// ─── App Service ───────────────────────────────────────────────────────────────

resource webApp 'Microsoft.Web/sites@2024-04-01' = {
  name: 'app-${prefix}'
  location: location
  kind: 'app,linux'
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: planId
    httpsOnly: true
    virtualNetworkSubnetId: appSubnetId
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
          headers: { 'x-azure-fdid': [frontDoorId] }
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
        { name: 'FRONT_DOOR_ID', value: frontDoorId }
        { name: 'SITE_URL', value: customDomain != '' ? 'https://${customDomain}' : 'https://${fdEndpoint.properties.hostName}' }
        { name: 'AZURE_STORAGE_CONTAINER', value: blobContainerName }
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

// Per-secret RBAC — app identity reads ONLY runtime secrets
var kvSecretsUserRole = '4633458b-17de-408a-b874-0445c86b69e6'
var webIdentityId = webApp.identity.principalId

resource rbacDbUrl 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretDbUrl.id, webIdentityId, kvSecretsUserRole)
  scope: secretDbUrl
  properties: { roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole), principalId: webIdentityId, principalType: 'ServicePrincipal' }
}

resource rbacAuthSecret 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretAuthSecret.id, webIdentityId, kvSecretsUserRole)
  scope: secretAuthSecret
  properties: { roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole), principalId: webIdentityId, principalType: 'ServicePrincipal' }
}

resource rbacMfaKey 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretMfaKey.id, webIdentityId, kvSecretsUserRole)
  scope: secretMfaKey
  properties: { roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole), principalId: webIdentityId, principalType: 'ServicePrincipal' }
}

resource rbacStorageConn 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretStorageConn.id, webIdentityId, kvSecretsUserRole)
  scope: secretStorageConn
  properties: { roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole), principalId: webIdentityId, principalType: 'ServicePrincipal' }
}

resource rbacCron 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(secretCron.id, webIdentityId, kvSecretsUserRole)
  scope: secretCron
  properties: { roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRole), principalId: webIdentityId, principalType: 'ServicePrincipal' }
}

// ─── Front Door endpoint on shared profile ─────────────────────────────────────

resource fdProfile 'Microsoft.Cdn/profiles@2024-02-01' existing = {
  name: fdProfileName
}

resource fdEndpoint 'Microsoft.Cdn/profiles/afdEndpoints@2024-02-01' = {
  parent: fdProfile
  name: 'fde-${prefix}'
  location: 'global'
  properties: { enabledState: 'Enabled' }
}

resource fdOriginGroup 'Microsoft.Cdn/profiles/originGroups@2024-02-01' = {
  parent: fdProfile
  name: 'og-${prefix}'
  properties: {
    loadBalancingSettings: { sampleSize: 4, successfulSamplesRequired: 3 }
    healthProbeSettings: { probePath: '/api/health', probeRequestType: 'GET', probeProtocol: 'Https', probeIntervalInSeconds: 60 }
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

resource fdCustomDomain 'Microsoft.Cdn/profiles/customDomains@2024-02-01' = if (customDomain != '') {
  parent: fdProfile
  name: replace(customDomain, '.', '-')
  properties: {
    hostName: customDomain
    tlsSettings: { certificateType: 'ManagedCertificate', minimumTlsVersion: 'TLS12' }
  }
}

// ─── Application Insights ──────────────────────────────────────────────────────

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'ai-${prefix}'
  location: location
  kind: 'web'
  properties: { Application_Type: 'web', WorkspaceResourceId: logWorkspaceId }
}

// ─── Logic Apps ────────────────────────────────────────────────────────────────

resource cronCleanup 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'logic-${prefix}-daily-cleanup'
  location: location
  properties: {
    state: scheduledJobsEnabled ? 'Enabled' : 'Disabled'
    definition: {
      '$schema': 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
      contentVersion: '1.0.0.0'
      triggers: { daily: { type: 'Recurrence', recurrence: { frequency: 'Day', interval: 1, schedule: { hours: [6], minutes: [0] }, timeZone: 'AUS Eastern Standard Time' } } }
      actions: { callCleanup: { type: 'Http', inputs: { method: 'POST', uri: customDomain != '' ? 'https://${customDomain}/api/cron/cleanup' : 'https://${fdEndpoint.properties.hostName}/api/cron/cleanup', headers: { Authorization: 'Bearer @{parameters(\'cronSecret\')}' } }, runtimeConfiguration: { secureData: { properties: ['inputs', 'outputs'] } } } }
      parameters: { cronSecret: { type: 'SecureString' } }
    }
    parameters: { cronSecret: { value: cronSecret } }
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
      triggers: { hourly: { type: 'Recurrence', recurrence: { frequency: 'Hour', interval: 1 } } }
      actions: { callProcessing: { type: 'Http', inputs: { method: 'POST', uri: customDomain != '' ? 'https://${customDomain}/api/cron/processing' : 'https://${fdEndpoint.properties.hostName}/api/cron/processing', headers: { Authorization: 'Bearer @{parameters(\'cronSecret\')}' } }, runtimeConfiguration: { secureData: { properties: ['inputs', 'outputs'] } } } }
      parameters: { cronSecret: { type: 'SecureString' } }
    }
    parameters: { cronSecret: { value: cronSecret } }
  }
}

// ─── Metric Alerts ─────────────────────────────────────────────────────────────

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
        { name: 'App5xxCount', metricName: 'Http5xx', operator: 'GreaterThan', threshold: 5, timeAggregation: 'Total', criterionType: 'StaticThresholdCriterion' }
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
        { name: 'CronRunsFailed', metricName: 'RunsFailed', operator: 'GreaterThan', threshold: 0, timeAggregation: 'Total', criterionType: 'StaticThresholdCriterion' }
      ]
    }
    autoMitigate: true
    actions: [{ actionGroupId: actionGroupId }]
  }
}

// ─── GitHub OIDC (optional) ────────────────────────────────────────────────────

resource deployIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = if (githubOrg != '') {
  name: 'id-deploy-${prefix}'
  location: location
}

resource deployFedCred 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = if (githubOrg != '') {
  parent: deployIdentity
  name: 'github-${githubRepo}-${githubEnvironment}'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: 'repo:${githubOrg}/${githubRepo}:environment:${githubEnvironment}'
    audiences: ['api://AzureADTokenExchange']
  }
}

var websiteContributorRole = 'de139f84-1756-47ae-9be6-808fbbe84772'

resource rbacDeploy 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (githubOrg != '') {
  name: guid(webApp.id, deployIdentity.id, websiteContributorRole)
  scope: webApp
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', websiteContributorRole)
    principalId: deployIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ─── Outputs ───────────────────────────────────────────────────────────────────

output webAppName string = webApp.name
output webAppDefaultHostName string = webApp.properties.defaultHostName
output webAppIdentityId string = webIdentityId
output keyVaultName string = keyVault.name
output storageAccountName string = storageAccount.name
output frontDoorEndpoint string = fdEndpoint.properties.hostName
output pgDatabaseName string = pgDatabaseName
output pgRuntimeLogin string = pgRuntimeLogin
output clientId string = clientId
output appInsightsConnectionString string = appInsights.properties.ConnectionString
