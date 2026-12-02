// A section that folds away under its title: a collection's items, a trail's stops,
// a group of drops. Tapping the title opens or closes it.

import type { ReactNode } from "react";

export function Fold({
  title,
  detail,
  open = false,
  children,
}: {
  title: ReactNode;
  /** A line under the title, shown open or closed. */
  detail?: ReactNode;
  /** Open to start with. */
  open?: boolean;
  children: ReactNode;
}) {
  return (
    <details open={open} className="group rounded-lg border border-line">
      <summary className="flex min-h-11 cursor-pointer list-none items-center justify-between gap-3 p-3 [&::-webkit-details-marker]:hidden">
        <span className="flex min-w-0 flex-col gap-0.5">
          <span className="text-base font-semibold">{title}</span>
          {detail && <span className="text-sm text-muted">{detail}</span>}
        </span>
        <svg
          width="20"
          height="20"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          strokeWidth="1.8"
          strokeLinecap="round"
          strokeLinejoin="round"
          aria-hidden="true"
          className="shrink-0 text-muted transition-transform group-open:rotate-180"
        >
          <path d="m6 9 6 6 6-6" />
        </svg>
      </summary>
      <div className="flex flex-col gap-2 border-t border-line px-3 pb-3 pt-2">{children}</div>
    </details>
  );
}
