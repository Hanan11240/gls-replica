"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";

export default function MfaSetupPage() {
  const router = useRouter();
  const [step, setStep] = useState<"init" | "verify" | "done">("init");
  const [totpUri, setTotpUri] = useState("");
  const [recoveryCodes, setRecoveryCodes] = useState<string[]>([]);
  const [code, setCode] = useState("");
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);

  async function handleSetup() {
    setLoading(true);
    setError("");

    try {
      const res = await fetch("/api/admin/mfa/setup", { method: "POST" });
      const data = await res.json();

      if (!res.ok) {
        setError(data.error || "Setup failed");
        return;
      }

      setTotpUri(data.totpUri);
      setRecoveryCodes(data.recoveryCodes);
      setStep("verify");
    } catch {
      setError("Network error");
    } finally {
      setLoading(false);
    }
  }

  async function handleVerify() {
    setLoading(true);
    setError("");

    try {
      const res = await fetch("/api/admin/mfa/verify", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ code, isRecoveryCode: false }),
      });
      const data = await res.json();

      if (!res.ok) {
        setError(data.error || "Verification failed");
        return;
      }

      setStep("done");
    } catch {
      setError("Network error");
    } finally {
      setLoading(false);
    }
  }

  return (
    <>
      <nav className="nav">
        <span className="nav-brand">Secure Notes</span>
        <div className="nav-links">
          <Link href="/admin">Admin</Link>
          <Link href="/dashboard">Dashboard</Link>
        </div>
      </nav>
      <main className="container" style={{ maxWidth: 500, marginTop: 40 }}>
        <h1 style={{ marginBottom: 24 }}>MFA Setup</h1>

        {step === "init" && (
          <div>
            <p style={{ marginBottom: 16 }}>
              Set up two-factor authentication to secure your administrator account.
              You will need an authenticator app (Google Authenticator, Authy, etc.).
            </p>
            <button onClick={handleSetup} disabled={loading}>
              {loading ? "Setting up..." : "Start MFA Setup"}
            </button>
            {error && <p className="error">{error}</p>}
          </div>
        )}

        {step === "verify" && (
          <div>
            <div className="card" style={{ marginBottom: 16 }}>
              <h3 style={{ marginBottom: 8 }}>1. Scan this URI in your authenticator app</h3>
              <p style={{ fontSize: 12, wordBreak: "break-all", color: "var(--muted)" }}>
                {totpUri}
              </p>
            </div>

            <div className="card" style={{ marginBottom: 16 }}>
              <h3 style={{ marginBottom: 8 }}>2. Save your recovery codes</h3>
              <p style={{ fontSize: 14, color: "var(--muted)", marginBottom: 8 }}>
                Store these in a safe place. Each can only be used once.
              </p>
              <div style={{ background: "var(--input-bg)", padding: 12, borderRadius: "var(--radius)", fontFamily: "monospace" }}>
                {recoveryCodes.map((code, i) => (
                  <div key={i}>{code}</div>
                ))}
              </div>
            </div>

            <div className="form-group">
              <label htmlFor="code">3. Enter a code from your authenticator</label>
              <input
                id="code"
                type="text"
                value={code}
                onChange={(e) => setCode(e.target.value)}
                placeholder="000000"
                maxLength={6}
                pattern="[0-9]{6}"
              />
            </div>
            {error && <p className="error">{error}</p>}
            <button onClick={handleVerify} disabled={loading || code.length !== 6}>
              {loading ? "Verifying..." : "Verify & Enable MFA"}
            </button>
          </div>
        )}

        {step === "done" && (
          <div>
            <div className="card" style={{ background: "#d4edda", color: "#155724" }}>
              <h3>MFA Enabled</h3>
              <p>Your administrator account is now protected with two-factor authentication.</p>
            </div>
            <button onClick={() => router.push("/admin")} style={{ marginTop: 16 }}>
              Back to Admin
            </button>
          </div>
        )}
      </main>
    </>
  );
}
