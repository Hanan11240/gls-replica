import { NextResponse, type NextRequest } from "next/server";

const PUBLIC_API_PATHS = new Set([
  "/api/health",
  "/api/readiness",
  "/api/auth/login",
  "/api/auth/signup",
  "/api/cron/cleanup",
]);

const PUBLIC_PAGE_PATHS = new Set(["/", "/login", "/signup"]);

const MUTATING_METHODS = new Set(["POST", "PUT", "PATCH", "DELETE"]);

export function middleware(request: NextRequest) {
  const { pathname } = request.nextUrl;
  const response = NextResponse.next();

  // Security headers on all responses
  response.headers.set("X-Frame-Options", "DENY");
  response.headers.set("X-Content-Type-Options", "nosniff");
  response.headers.set("Referrer-Policy", "strict-origin-when-cross-origin");

  if (process.env.NODE_ENV === "production") {
    response.headers.set(
      "Strict-Transport-Security",
      "max-age=63072000; includeSubDomains; preload",
    );
  }

  // Front Door ID validation in production
  const frontDoorId = process.env.FRONT_DOOR_ID;
  if (process.env.NODE_ENV === "production" && frontDoorId) {
    const requestFdId = request.headers.get("x-azure-fdid");
    if (requestFdId !== frontDoorId) {
      return new NextResponse("Forbidden", { status: 403 });
    }
  }

  // CSRF: origin check for mutating API requests
  if (pathname.startsWith("/api/") && MUTATING_METHODS.has(request.method)) {
    // Skip origin check for cron endpoints (use bearer token instead)
    if (!pathname.startsWith("/api/cron/")) {
      const origin = request.headers.get("origin");
      const siteUrl = process.env.SITE_URL;

      if (!origin) {
        return NextResponse.json(
          { error: "Missing Origin header" },
          { status: 403 },
        );
      }

      if (siteUrl) {
        const expectedOrigin = new URL(siteUrl).origin;
        if (origin !== expectedOrigin) {
          return NextResponse.json(
            { error: "Origin mismatch" },
            { status: 403 },
          );
        }
      }
    }
  }

  // API cache headers
  if (pathname.startsWith("/api/")) {
    response.headers.set("Cache-Control", "private, no-store");
  }

  // Extract client IP (trust X-Azure-SocketIP only when Front Door verified)
  if (process.env.NODE_ENV === "production" && frontDoorId) {
    const socketIp = request.headers.get("x-azure-socketip");
    if (socketIp) {
      response.headers.set("x-real-ip", socketIp);
    }
  }

  // Session check for protected pages
  if (!pathname.startsWith("/api/") && !pathname.startsWith("/_next/")) {
    if (!PUBLIC_PAGE_PATHS.has(pathname)) {
      const sessionCookie = request.cookies.get("notes_session");
      if (!sessionCookie?.value) {
        const loginUrl = new URL("/login", request.url);
        loginUrl.searchParams.set("next", pathname);
        return NextResponse.redirect(loginUrl);
      }
    }
  }

  return response;
}

export const config = {
  matcher: [
    "/((?!_next/static|_next/image|favicon.ico|robots.txt|sitemap.xml).*)",
  ],
};
