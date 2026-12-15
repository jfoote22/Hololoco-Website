import type { Metadata } from "next";
import { Suspense } from "react";
import { YourTrails } from "@/components/trails/YourTrails";
import { SheetHeight } from "@/components/map/SheetHeight";
import { LyteOff } from "@/components/LyteOff";
import { LYTE } from "@/lib/lyte";

export const metadata: Metadata = { title: "Hunts and community sets", robots: { index: false, follow: false } };

export default function TrailsScreen() {
  return (
    <>
      <SheetHeight size="full" />
      {LYTE ? (
        <LyteOff title="Hunts and community sets" />
      ) : (
        <Suspense fallback={<p className="text-sm text-muted">Loading…</p>}>
          <YourTrails />
        </Suspense>
      )}
    </>
  );
}
