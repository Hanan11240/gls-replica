"use client";

import { useState, useEffect } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";

interface User {
  id: string;
  email: string;
  name: string;
  role: string;
  active: boolean;
  mfa_enabled: boolean;
  created_at: string;
}

interface CurrentUser {
  id: string;
  role: string;
  mfaEnabled: boolean;
  isActing: boolean;
}

export default function AdminPage() {
  const router = useRouter();
  const [currentUser, setCurrentUser] = useState<CurrentUser | null>(null);
  const [users, setUsers] = useState<User[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    Promise.all([
      fetch("/api/auth/me").then((r) => r.json()),
      fetch("/api/admin/users").then((r) => r.json()),
    ]).then(([meData, usersData]) => {
      if (meData.user?.role !== "admin") {
        router.push("/dashboard");
        return;
      }
      setCurrentUser(meData.user);
      if (usersData.users) setUsers(usersData.users);
      setLoading(false);
    }).catch(() => {
      router.push("/login");
    });
  }, [router]);

  async function handleActAs(targetId: string) {
    const res = await fetch("/api/auth/me", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action: "act-as", targetUserId: targetId }),
    });

    if (res.ok) {
      router.push("/dashboard");
    } else {
      const data = await res.json();
      setError(data.error || "Failed to act as user");
    }
  }

  if (loading) return <div className="container"><p>Loading...</p></div>;

  return (
    <>
      <nav className="nav">
        <span className="nav-brand">Secure Notes</span>
        <div className="nav-links">
          <Link href="/dashboard">Dashboard</Link>
          <Link href="/admin/mfa">MFA Setup</Link>
        </div>
      </nav>
      <main className="container">
        <h1 style={{ marginBottom: 8 }}>Admin Panel</h1>
        <p style={{ color: "var(--muted)", marginBottom: 24 }}>
          MFA: {currentUser?.mfaEnabled ? (
            <span className="badge badge-active">Enabled</span>
          ) : (
            <span className="badge">Not set up — <Link href="/admin/mfa">Enable MFA</Link></span>
          )}
        </p>

        {error && <p className="error" style={{ marginBottom: 16 }}>{error}</p>}

        <h2 style={{ marginBottom: 16 }}>Users ({users.length})</h2>
        <table style={{ width: "100%", borderCollapse: "collapse" }}>
          <thead>
            <tr style={{ borderBottom: "2px solid var(--border)" }}>
              <th style={{ textAlign: "left", padding: 8 }}>Name</th>
              <th style={{ textAlign: "left", padding: 8 }}>Email</th>
              <th style={{ textAlign: "left", padding: 8 }}>Role</th>
              <th style={{ textAlign: "left", padding: 8 }}>MFA</th>
              <th style={{ textAlign: "left", padding: 8 }}>Actions</th>
            </tr>
          </thead>
          <tbody>
            {users.map((user) => (
              <tr key={user.id} style={{ borderBottom: "1px solid var(--border)" }}>
                <td style={{ padding: 8 }}>{user.name}</td>
                <td style={{ padding: 8 }}>{user.email}</td>
                <td style={{ padding: 8 }}>
                  <span className={`badge ${user.role === "admin" ? "badge-admin" : ""}`}>
                    {user.role}
                  </span>
                </td>
                <td style={{ padding: 8 }}>
                  {user.mfa_enabled ? "Yes" : "No"}
                </td>
                <td style={{ padding: 8 }}>
                  {user.role !== "admin" && user.id !== currentUser?.id && (
                    <button
                      className="btn-secondary"
                      style={{ padding: "2px 8px", fontSize: 12 }}
                      onClick={() => handleActAs(user.id)}
                    >
                      Act as
                    </button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </main>
    </>
  );
}
