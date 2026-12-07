import type { Metadata } from "next";
import { Suspense } from "react";
import { SheetHeight } from "@/components/map/SheetHeight";
import { Account } from "@/components/account/Account";

export const metadata: Metadata = {
  title: "Your account",
  description: "Sign out, or delete your Hololoco account and everything in it.",
};

export default function AccountScreen() {
  return (
    <>
      <SheetHeight size="full" />
      <Suspense fallback={<p className="text-sm text-muted">Loading…</p>}>
        <Account />
      </Suspense>
    </>
  );
}
