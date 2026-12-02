"use client";

// Staff: community sets people suggested. A set from anyone but staff waits here
// before players see it; changing one sends it back. Its drops are ordinary drops
// in the meantime, each reviewed on its own as usual.

import { useEffect, useState } from "react";
import { useSession } from "@/components/auth/session";
import { inputClass, textButton } from "@/components/ui";
import { typeLabel } from "@/lib/drops/format";
import { timeAgo } from "@/lib/review";
import { listTrailReviews, reviewTrail, type QueuedTrail } from "@/lib/trails";

export function TrailReviews() {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const [loaded, setLoaded] = useState<{ userId: string; sets: QueuedTrail[] | null } | null>(null);
  const [reasons, setReasons] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!userId) return;
    let cancelled = false;
    listTrailReviews()
      .then((sets) => !cancelled && setLoaded({ userId, sets }))
      // Not staff, or no review in this database: show nothing.
      .catch(() => !cancelled && setLoaded({ userId, sets: null }));
    return () => {
      cancelled = true;
    };
  }, [userId]);

  const sets = loaded?.userId === userId ? loaded.sets : null;
  if (!sets) return null;

  async function decide(set: QueuedTrail, approve: boolean) {
    setBusy(set.id);
    setError(null);
    const failed = await reviewTrail(set.id, approve, reasons[set.id] ?? "");
    setBusy(null);
    if (failed) return setError(failed);
    setLoaded((l) => (l?.sets ? { ...l, sets: l.sets.filter((s) => s.id !== set.id) } : l));
  }

  return (
    <section className="flex flex-col gap-2 border-t border-line pt-3" aria-labelledby="set-reviews-heading">
      <h2 id="set-reviews-heading" className="text-base font-semibold">
        {sets.length === 0 ? "No community sets waiting" : `Community sets waiting (${sets.length})`}
      </h2>
      {error && (
        <p role="alert" className="text-sm text-rejected">
          {error}
        </p>
      )}
      <ul className="flex flex-col divide-y divide-line">
        {sets.map((set) => (
          <li key={set.id} className="flex flex-col gap-1.5 py-3 text-sm">
            <span>
              <b className="font-semibold">{set.title}</b> from <b className="font-semibold">{set.maker.name}</b>{" "}
              <span className="text-muted">{timeAgo(set.updatedAt)}</span>
            </span>
            <span className="text-[13px] text-muted">
              {set.stops.length} {set.stops.length === 1 ? "spot" : "spots"} · award: {set.awardTitle} · joined{" "}
              {timeAgo(set.maker.since)}
              {set.maker.strikes > 0 ? ` · ${set.maker.strikes} strike${set.maker.strikes === 1 ? "" : "s"}` : ""}
            </span>
            {set.description && (
              <p className="rounded-lg bg-wash px-3 py-2 break-words whitespace-pre-line">{set.description}</p>
            )}
            {set.stops.length > 0 ? (
              <ol className="flex flex-col">
                {set.stops.map((s) => (
                  <li key={s.dropId} className="flex flex-wrap items-baseline gap-x-2 py-0.5">
                    <span className="font-medium">
                      {s.position}. {s.title}
                    </span>
                    <span className="text-[13px] text-muted">
                      {typeLabel[s.type]}
                      {s.review !== "approved" ? ` · drop ${s.review}` : ""}
                    </span>
                    <a
                      href={`https://www.google.com/maps/search/?api=1&query=${s.lat},${s.lng}`}
                      target="_blank"
                      rel="noreferrer"
                      className="text-[13px] text-accent hover:underline"
                    >
                      Where
                    </a>
                  </li>
                ))}
              </ol>
            ) : (
              <p className="text-muted">No spots yet.</p>
            )}
            <input
              value={reasons[set.id] ?? ""}
              maxLength={300}
              placeholder="Why not, for its maker (optional)"
              aria-label={`Why not approve ${set.title}`}
              onChange={(event) => setReasons((r) => ({ ...r, [set.id]: event.target.value }))}
              className={inputClass}
            />
            <div className="flex flex-wrap gap-x-3">
              <button type="button" disabled={busy === set.id} onClick={() => decide(set, true)} className={textButton}>
                Approve
              </button>
              <button type="button" disabled={busy === set.id} onClick={() => decide(set, false)} className={`${textButton} text-muted`}>
                Turn it down
              </button>
            </div>
          </li>
        ))}
      </ul>
    </section>
  );
}
