import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "GLS Replica — Secure Notes",
  description: "A Notes app replicating GLS-O deployment and security patterns",
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
