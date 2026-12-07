import type { Metadata } from "next";
import { Suspense } from "react";
import { SheetHeight } from "@/components/map/SheetHeight";
import { PanelWidth } from "@/components/map/PanelWidth";
import { BusinessStudio } from "@/components/business/BusinessStudio";

export const metadata: Metadata = { title: "Your business", robots: { index: false, follow: false } };

export default function BusinessScreen() {
  return (
    <>
      <SheetHeight size="full" />
      <PanelWidth width="wide" />
      <Suspense fallback={<p className="text-sm text-muted">Loading…</p>}>
        <BusinessStudio />
      </Suspense>
    </>
  );
}
