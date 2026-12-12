import Link from "next/link";

export default function Home() {
  return (
    <main>
      <div className="hero">
        <h1>Secure Notes</h1>
        <p>
          A production-grade notes app demonstrating Azure deployment, multi-tenant isolation,
          MFA, rate limiting, and defense-in-depth security patterns.
        </p>
        <div className="hero-actions">
          <Link href="/login" className="btn">
            Sign In
          </Link>
          <Link href="/signup" className="btn btn-secondary">
            Create Account
          </Link>
        </div>
      </div>
    </main>
  );
}
