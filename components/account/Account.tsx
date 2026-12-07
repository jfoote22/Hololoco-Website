"use client";

// Your account: sign out, or delete it. Deleting removes the account and everything of
// it at once (the database deletes the profile's rows with it). The app stores ask for this
// page: it's the web way to delete an account made in the app.

import Link from "next/link";
import { useState } from "react";
import { SignIn } from "@/components/auth/SignIn";
import { signOut, useSession } from "@/components/auth/session";
import { inputClass, labelClass, secondaryButton } from "@/components/ui";
import { browserClient } from "@/lib/supabase/browser";

export function Account() {
  const session = useSession();
  const [typed, setTyped] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [deleted, setDeleted] = useState(false);

  async function remove() {
    const client = browserClient();
    if (!client) return setError("Accounts aren't switched on here yet.");
    setBusy(true);
    setError(null);
    const { error: failed } = await client.rpc("delete_my_account");
    if (failed) {
      setBusy(false);
      return setError("Couldn't delete it. Try again in a moment.");
    }
    await signOut();
    setBusy(false);
    setDeleted(true);
  }

  if (deleted)
    return (
      <div role="status" className="flex flex-col gap-2">
        <h1 className="text-[22px] font-bold">Your account is deleted</h1>
        <p className="text-sm">Everything in it is gone. Thanks for playing.</p>
      </div>
    );

  return (
    <>
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Your account</h1>
        <p className="text-sm text-muted">The same account works in the app and here.</p>
      </div>
      {session.status === "loading" && <p className="text-sm text-muted">Loading…</p>}
      {session.status === "signed-out" && (
        <SignIn next="/account" lead="Sign in to the account you want to manage or delete." />
      )}
      {session.status === "signed-in" && (
        <>
          <p className="text-sm">
            Signed in as <b>{session.user.email ?? "you"}</b>.{" "}
            <button type="button" onClick={() => void signOut()} className="font-medium text-accent hover:underline">
              Sign out
            </button>
          </p>
          <section className="flex flex-col gap-2 rounded-lg border border-line p-3" aria-labelledby="delete-heading">
            <h2 id="delete-heading" className="text-base font-semibold">Delete your account</h2>
            <p className="text-sm">
              This deletes your account and everything in it, at once and for good: your profile, drops, collected
              items, coupons, friends, notes and history, and for a business, its counter cards and ladder. Coupons other
              people already collected from your drops stay theirs. See <Link href="/legal" className="font-medium text-accent hover:underline">Privacy</Link>.
            </p>
            <label className={labelClass}>
              Type DELETE to confirm
              <input value={typed} autoComplete="off" onChange={(e) => setTyped(e.target.value)} className={inputClass} />
            </label>
            {error && <p role="alert" className="text-sm text-rejected">{error}</p>}
            <button
              type="button"
              disabled={busy || typed.trim().toUpperCase() !== "DELETE"}
              onClick={() => void remove()}
              className={`${secondaryButton} border-rejected text-rejected`}
            >
              {busy ? "Deleting…" : "Delete my account"}
            </button>
          </section>
        </>
      )}
    </>
  );
}
