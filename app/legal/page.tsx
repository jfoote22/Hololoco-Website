import type { Metadata } from "next";
import { SheetHeight } from "@/components/map/SheetHeight";
import { Privacy, Terms } from "@/components/legal/Legal";

export const metadata: Metadata = {
  title: "Privacy and terms",
  description: "What Hololoco keeps, that it's never sold, and the rules for playing and posting.",
};

export default function LegalScreen() {
  return (
    <>
      <SheetHeight size="full" />
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Privacy and terms</h1>
        <nav className="flex gap-3 text-sm font-medium text-accent">
          <a href="#privacy-heading" className="hover:underline">Privacy</a>
          <a href="#terms-heading" className="hover:underline">Terms of use</a>
        </nav>
      </div>
      <Privacy />
      <div className="border-t border-line" />
      <Terms />
    </>
  );
}
