import Link from "next/link";
import { textButton } from "@/components/ui";

// A page the Lyte build leaves out (lib/lyte.ts LYTE). The page itself is kept; this
// stands in for it until it's switched back on (docs/lyte-gates.md).
export function LyteOff({ title }: { title: string }) {
  return (
    <div className="flex flex-col gap-2">
      <h1 className="text-[22px] font-bold">{title}</h1>
      <p className="text-sm text-muted">This isn&apos;t part of Hololoco right now. Find deals on the map in the app, save them, and use them at the counter.</p>
      <Link href="/" className={`${textButton} self-start`}>
        Back to the start
      </Link>
    </div>
  );
}
