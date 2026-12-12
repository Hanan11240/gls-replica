import "server-only";
import { z } from "zod";

const isProduction = process.env.NODE_ENV === "production";

const uuidRegex =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const envSchema = z
  .object({
    NODE_ENV: z
      .enum(["development", "production", "test"])
      .default("development"),

    AUTH_SECRET: z.string().min(32, "AUTH_SECRET must be at least 32 characters"),

    MFA_ENCRYPTION_KEY: z
      .string()
      .refine(
        (v) => {
          try {
            return Buffer.from(v, "base64").length === 32;
          } catch {
            return false;
          }
        },
        { message: "MFA_ENCRYPTION_KEY must be 32 bytes base64-encoded" },
      ),

    CLIENT_ID: z.string().regex(uuidRegex, "CLIENT_ID must be a valid UUID"),

    DATABASE_URL: z.string().min(1, "DATABASE_URL is required"),

    DATABASE_NAME: z.string().min(1).default("notes_dev"),
    DATABASE_ROLE: z.string().min(1).default("notes_app"),

    SITE_URL: z.string().url("SITE_URL must be a valid URL"),

    FRONT_DOOR_ID: z.string().default(""),

    CRON_SECRET: z.string().min(1, "CRON_SECRET is required"),

    AZURE_STORAGE_CONNECTION_STRING: z.string().default(""),
    AZURE_STORAGE_CONTAINER: z.string().default(""),

    BUILD_COMMIT: z.string().default("dev"),
    DEPLOYMENT_ENV: z.string().default("development"),

    MOCK_MODE: z.string().optional(),
    ALLOW_DEMO: z.string().optional(),
    MIGRATION_DATABASE_URL: z.string().optional(),
  })
  .superRefine((data, ctx) => {
    if (data.AUTH_SECRET === data.MFA_ENCRYPTION_KEY) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "MFA_ENCRYPTION_KEY must differ from AUTH_SECRET",
        path: ["MFA_ENCRYPTION_KEY"],
      });
    }

    if (isProduction) {
      if (
        !data.DATABASE_URL.includes("sslmode=") &&
        !data.DATABASE_URL.includes("ssl=")
      ) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "DATABASE_URL must include sslmode for production",
          path: ["DATABASE_URL"],
        });
      }

      if (!data.SITE_URL.startsWith("https://")) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "SITE_URL must use HTTPS in production",
          path: ["SITE_URL"],
        });
      }

      if (!data.FRONT_DOOR_ID) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "FRONT_DOOR_ID is required in production",
          path: ["FRONT_DOOR_ID"],
        });
      }

      if (data.MOCK_MODE) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "MOCK_MODE is not allowed in production",
          path: ["MOCK_MODE"],
        });
      }

      if (data.ALLOW_DEMO) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "ALLOW_DEMO is not allowed in production",
          path: ["ALLOW_DEMO"],
        });
      }

      if (data.MIGRATION_DATABASE_URL) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "MIGRATION_DATABASE_URL must not be set in production web environment",
          path: ["MIGRATION_DATABASE_URL"],
        });
      }
    }
  });

export type RuntimeConfig = z.infer<typeof envSchema>;

let _config: RuntimeConfig | null = null;

export function getConfig(): RuntimeConfig {
  if (_config) return _config;

  const result = envSchema.safeParse(process.env);
  if (!result.success) {
    const messages = result.error.issues
      .map((i) => `  ${i.path.join(".")}: ${i.message}`)
      .join("\n");
    throw new Error(`Invalid environment configuration:\n${messages}`);
  }

  _config = result.data;
  return _config;
}

export function publicSiteOrigin(): string {
  return new URL(getConfig().SITE_URL).origin;
}
