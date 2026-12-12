"use client";

import { useState, useEffect, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";

interface Note {
  id: string;
  title: string;
  content: string;
  created_at: string;
  updated_at: string;
}

interface User {
  id: string;
  email: string;
  name: string;
  role: string;
  mfaEnabled: boolean;
  isActing: boolean;
}

export default function DashboardPage() {
  const router = useRouter();
  const [user, setUser] = useState<User | null>(null);
  const [notes, setNotes] = useState<Note[]>([]);
  const [title, setTitle] = useState("");
  const [content, setContent] = useState("");
  const [editing, setEditing] = useState<string | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    Promise.all([
      fetch("/api/auth/me").then((r) => r.json()),
      fetch("/api/notes").then((r) => r.json()),
    ]).then(([meData, notesData]) => {
      if (meData.user) setUser(meData.user);
      if (notesData.notes) setNotes(notesData.notes);
      setLoading(false);
    }).catch(() => {
      router.push("/login");
    });
  }, [router]);

  async function handleLogout() {
    await fetch("/api/auth/logout", { method: "POST" });
    router.push("/login");
  }

  async function handleSubmit(e: FormEvent) {
    e.preventDefault();
    setError("");

    if (editing) {
      const res = await fetch(`/api/notes/${editing}`, {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ title, content }),
      });
      const data = await res.json();
      if (!res.ok) { setError(data.error); return; }
      setNotes(notes.map((n) => (n.id === editing ? { ...n, ...data.note } : n)));
      setEditing(null);
    } else {
      const res = await fetch("/api/notes", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ title, content }),
      });
      const data = await res.json();
      if (!res.ok) { setError(data.error); return; }
      setNotes([{ ...data.note, created_at: new Date().toISOString(), updated_at: new Date().toISOString() }, ...notes]);
    }

    setTitle("");
    setContent("");
  }

  async function handleDelete(id: string) {
    const res = await fetch(`/api/notes/${id}`, { method: "DELETE" });
    if (res.ok) setNotes(notes.filter((n) => n.id !== id));
  }

  function startEdit(note: Note) {
    setEditing(note.id);
    setTitle(note.title);
    setContent(note.content);
  }

  if (loading) return <div className="container"><p>Loading...</p></div>;

  return (
    <>
      <nav className="nav">
        <span className="nav-brand">Secure Notes</span>
        <div className="nav-links">
          <span style={{ color: "var(--muted)" }}>{user?.name}</span>
          {user?.role === "admin" && <Link href="/admin">Admin</Link>}
          <button className="btn-secondary" onClick={handleLogout} style={{ padding: "4px 12px" }}>
            Logout
          </button>
        </div>
      </nav>
      <main className="container">
        {user?.isActing && (
          <div className="card" style={{ background: "#fff3cd", color: "#856404", marginBottom: 16 }}>
            Acting as another user. Some actions are restricted.
          </div>
        )}

        <h2 style={{ marginBottom: 16 }}>
          {editing ? "Edit Note" : "New Note"}
        </h2>
        <form onSubmit={handleSubmit} style={{ marginBottom: 32 }}>
          <div className="form-group">
            <input
              placeholder="Title"
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              required
            />
          </div>
          <div className="form-group">
            <textarea
              placeholder="Write your note..."
              value={content}
              onChange={(e) => setContent(e.target.value)}
            />
          </div>
          {error && <p className="error">{error}</p>}
          <div style={{ display: "flex", gap: 8 }}>
            <button type="submit">{editing ? "Update" : "Create"}</button>
            {editing && (
              <button type="button" className="btn-secondary" onClick={() => { setEditing(null); setTitle(""); setContent(""); }}>
                Cancel
              </button>
            )}
          </div>
        </form>

        <h2 style={{ marginBottom: 16 }}>Your Notes ({notes.length})</h2>
        {notes.length === 0 && <p style={{ color: "var(--muted)" }}>No notes yet.</p>}
        {notes.map((note) => (
          <div key={note.id} className="card">
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start" }}>
              <h3>{note.title}</h3>
              <div style={{ display: "flex", gap: 8 }}>
                <button className="btn-secondary" style={{ padding: "2px 8px", fontSize: 12 }} onClick={() => startEdit(note)}>
                  Edit
                </button>
                <button className="btn-danger" style={{ padding: "2px 8px", fontSize: 12 }} onClick={() => handleDelete(note.id)}>
                  Delete
                </button>
              </div>
            </div>
            <p style={{ marginTop: 8, color: "var(--muted)" }}>{note.content}</p>
            <p style={{ marginTop: 8, fontSize: 12, color: "var(--muted)" }}>
              Updated {new Date(note.updated_at).toLocaleDateString()}
            </p>
          </div>
        ))}
      </main>
    </>
  );
}
