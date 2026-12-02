import type { Metadata } from "next";
import { Suspense } from "react";
import { YourTrails } from "@/components/trails/YourTrails";
import { SheetHeight } from "@/components/map/SheetHeight";

export const metadata: Metadata = { title: "Hunts and community sets", robots: { index: false, follow: false } };

export default function TrailsScreen() {
  return (
    <>
      <SheetHeight size="full" />
      <Suspense fallback={<p className="text-sm text-muted">Loading…</p>}>
        <YourTrails />
      </Suspense>
    </>
  );
}
