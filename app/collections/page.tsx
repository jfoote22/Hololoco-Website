import type { Metadata } from "next";
import { Suspense } from "react";
import { YourCollections } from "@/components/collections/YourCollections";
import { SheetHeight } from "@/components/map/SheetHeight";
import { LyteOff } from "@/components/LyteOff";
import { LYTE } from "@/lib/lyte";

export const metadata: Metadata = { title: "Collections", robots: { index: false, follow: false } };

export default function CollectionsScreen() {
  return (
    <>
      <SheetHeight size="full" />
      {LYTE ? (
        <LyteOff title="Collections" />
      ) : (
        <Suspense fallback={<p className="text-sm text-muted">Loading…</p>}>
          <YourCollections />
        </Suspense>
      )}
    </>
  );
}
