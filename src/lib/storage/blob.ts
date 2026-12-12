import "server-only";
import {
  BlobServiceClient,
  StorageSharedKeyCredential,
  generateBlobSASQueryParameters,
  BlobSASPermissions,
  SASProtocol,
} from "@azure/storage-blob";
import { getConfig } from "@/lib/security/runtime-config";
import { randomUUID } from "crypto";

function getContainerClient() {
  const config = getConfig();
  if (!config.AZURE_STORAGE_CONNECTION_STRING || !config.AZURE_STORAGE_CONTAINER) {
    throw new Error("Azure Storage not configured");
  }
  const blobService = BlobServiceClient.fromConnectionString(
    config.AZURE_STORAGE_CONNECTION_STRING,
  );
  return blobService.getContainerClient(config.AZURE_STORAGE_CONTAINER);
}

function clientPrefix(): string {
  return `clients/${getConfig().CLIENT_ID}`;
}

function validateBlobPath(blobPath: string): void {
  const prefix = clientPrefix();
  if (!blobPath.startsWith(prefix + "/")) {
    throw new Error(`Blob path must start with ${prefix}/ — refusing cross-client access`);
  }

  // Block path traversal
  if (blobPath.includes("..") || blobPath.includes("//")) {
    throw new Error("Invalid blob path");
  }
}

export async function uploadFile(
  content: Buffer,
  contentType: string,
  originalName: string,
): Promise<{ fileId: string; blobPath: string }> {
  const container = getContainerClient();
  const fileId = randomUUID();
  const blobPath = `${clientPrefix()}/${fileId}/${originalName}`;

  validateBlobPath(blobPath);

  const blockBlob = container.getBlockBlobClient(blobPath);
  await blockBlob.upload(content, content.length, {
    blobHTTPHeaders: { blobContentType: contentType },
  });

  return { fileId, blobPath };
}

export async function deleteFile(blobPath: string): Promise<void> {
  validateBlobPath(blobPath);
  const container = getContainerClient();
  const blockBlob = container.getBlockBlobClient(blobPath);
  await blockBlob.deleteIfExists();
}

export async function generateDownloadUrl(blobPath: string): Promise<string> {
  validateBlobPath(blobPath);
  const config = getConfig();
  const blobService = BlobServiceClient.fromConnectionString(
    config.AZURE_STORAGE_CONNECTION_STRING,
  );
  const container = blobService.getContainerClient(config.AZURE_STORAGE_CONTAINER);
  const blockBlob = container.getBlockBlobClient(blobPath);

  // Parse credential from connection string for SAS generation
  const connParts = config.AZURE_STORAGE_CONNECTION_STRING.split(";");
  const accountName = connParts.find((p) => p.startsWith("AccountName="))?.split("=")[1];
  const accountKey = connParts.find((p) => p.startsWith("AccountKey="))?.split("=").slice(1).join("=");

  if (!accountName || !accountKey) {
    // Fallback: use the blob URL directly (for managed identity / SAS-based connections)
    return blockBlob.url;
  }

  const sharedKey = new StorageSharedKeyCredential(accountName, accountKey);
  const sasExpiry = new Date(Date.now() + 60 * 60 * 1000); // 1 hour

  const sasToken = generateBlobSASQueryParameters(
    {
      containerName: config.AZURE_STORAGE_CONTAINER,
      blobName: blobPath,
      permissions: BlobSASPermissions.parse("r"),
      expiresOn: sasExpiry,
      protocol: SASProtocol.Https,
    },
    sharedKey,
  ).toString();

  return `${blockBlob.url}?${sasToken}`;
}
