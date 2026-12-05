import { beforeEach, describe, expect, it, vi } from "vitest";
import { GET } from "../route";
import { NextRequest } from "next/server";

// Mock Firebase Admin
vi.mock("@/lib/firebase/admin", () => ({
  getAppCheck: vi.fn(),
}));

vi.mock("@/lib/ratelimit", () => ({
  authRateLimiter: {
    limit: vi.fn().mockResolvedValue({ success: true }),
  },
}));

describe("GET /api/security/attestation", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    process.env.FIREBASE_APP_ID_ANDROID = "android-app-id";
    process.env.FIREBASE_APP_ID_IOS = "ios-app-id";
    process.env.LATEST_APP_VERSION = "3.0.8";
    process.env.MIN_APP_VERSION = "3.0.8";
  });

  it("returns error when App Check token is missing", async () => {
    process.env.ENFORCE_APP_CHECK = "true";
    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(false);
    expect(data.appCheckError).toBe("Missing mandatory App Check token");
  });

  it("returns error when App Check verifier is unavailable", async () => {
    process.env.ENFORCE_APP_CHECK = "true";
    const { getAppCheck } = await import("@/lib/firebase/admin");
    vi.mocked(getAppCheck).mockReturnValue(null as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "some-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(false);
    expect(data.appCheckError).toBe("Security Infrastructure Offline");
  });

  it("verifies valid token and extracts claims", async () => {
    const { getAppCheck } = await import("@/lib/firebase/admin");
    const mockDecoded = {
      appId: "android-app-id",
      token: {
        iss: "https://firebaseappcheck.googleapis.com/424804867878",
        sub: "android-app-id",
        aud: ["projects/ghostclass-123"],
        exp: 123456789,
        iat: 123456000,
        app_id: "android-app-id",
        custom_claim: "hello",
      },
    };
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue(mockDecoded),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(true);
    expect(data.appId).toBe("android-app-id");
    expect(data.details.custom_claim).toBe("hello");
    expect(data.details.issuer).toBe(mockDecoded.token.iss);
    expect(data.details.exp).toBeUndefined(); // Sensitive key filtered
    expect(data.latestVersion).toBe("3.0.8");
    expect(data.minVersion).toBe("3.0.8");
  });

  it("handles unauthorized App ID", async () => {
    const { getAppCheck } = await import("@/lib/firebase/admin");
    const mockDecoded = {
      appId: "rogue-app-id",
      token: { iss: "test" },
    };
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue(mockDecoded),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(false);
    expect(data.criticalRisk).toBe(true);
    expect(data.appCheckError).toBe("Unauthorized Application");
  });

  it("handles verification failure", async () => {
    const { getAppCheck } = await import("@/lib/firebase/admin");
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockRejectedValue(new Error("Token expired")),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "expired-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(false);
    expect(data.appCheckError).toBe("Security Verification Failed");
  });

  it("clamps latestVersion to minVersion when latestVersion is older than minVersion", async () => {
    process.env.LATEST_APP_VERSION = "4.2.9";
    process.env.MIN_APP_VERSION = "4.7.0";

    const { getAppCheck } = await import("@/lib/firebase/admin");
    const mockDecoded = {
      appId: "android-app-id",
      token: {
        iss: "test-iss",
        sub: "android-app-id",
        aud: ["projects/ghostclass-123"],
        exp: 123456789,
        iat: 123456000,
        app_id: "android-app-id",
      },
    };
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue(mockDecoded),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.verified).toBe(true);
    expect(data.minVersion).toBe("4.7.0");
    expect(data.latestVersion).toBe("4.7.0"); // Clamped to minVersion
  });

  it("keeps latestVersion when it is newer than minVersion", async () => {
    process.env.LATEST_APP_VERSION = "4.7.1";
    process.env.MIN_APP_VERSION = "4.7.0";

    const { getAppCheck } = await import("@/lib/firebase/admin");
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue({
        appId: "android-app-id",
        token: { iss: "test-iss", app_id: "android-app-id" },
      }),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.minVersion).toBe("4.7.0");
    expect(data.latestVersion).toBe("4.7.1");
  });

  it("uses MIN_APP_VERSION when present", async () => {
    process.env.LATEST_APP_VERSION = "4.2.9";
    process.env.MIN_APP_VERSION = "4.3.0";

    const { getAppCheck } = await import("@/lib/firebase/admin");
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue({
        appId: "android-app-id",
        token: { iss: "test-iss", app_id: "android-app-id" },
      }),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.minVersion).toBe("4.3.0");
    expect(data.latestVersion).toBe("4.3.0");
  });

  it("falls back latestVersion to MIN_APP_VERSION when LATEST_APP_VERSION is unset", async () => {
    delete process.env.LATEST_APP_VERSION;
    process.env.MIN_APP_VERSION = "4.7.2";

    const { getAppCheck } = await import("@/lib/firebase/admin");
    vi.mocked(getAppCheck).mockReturnValue({
      verifyToken: vi.fn().mockResolvedValue({
        appId: "android-app-id",
        token: { iss: "test-iss", app_id: "android-app-id" },
      }),
    } as never);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "X-Firebase-AppCheck": "valid-token",
      },
    });

    const res = await GET(req);
    const data = await res.json();

    expect(data.minVersion).toBe("4.7.2");
    expect(data.latestVersion).toBe("4.7.2");
  });

  it("returns 429 when rate limit is exceeded", async () => {
    const { authRateLimiter } = await import("@/lib/ratelimit");
    vi.mocked(authRateLimiter.limit).mockResolvedValueOnce({
      success: false,
    } as any);

    const req = new NextRequest("http://localhost/api/security/attestation", {
      method: "GET",
      headers: {
        "x-forwarded-for": "203.0.113.1",
      },
    });

    const res = await GET(req);
    expect(res.status).toBe(429);
    const data = await res.json();
    expect(data.error).toBe(
      "Too many attestation requests. Please try again later.",
    );
  });
});
