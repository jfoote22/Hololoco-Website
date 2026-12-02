"use client";

// Trails: routes through your own drops, in order, like a mural tour or a pub
// crawl. In the app the first stop shows on the map from afar; each next stop shows
// once the one before is collected, with the walking route to it. People who reach
// the end get the trail's award, numbered in the order they finished.

import Link from "next/link";
import { useEffect, useState } from "react";
import { SignIn } from "@/components/auth/SignIn";
import { useSession } from "@/components/auth/session";
import { Fold } from "@/components/Fold";
import { useRoute } from "@/components/map/useRoute";
import { choiceCard, inputClass, labelClass, primaryButton, secondaryButton, textButton } from "@/components/ui";
import { typeLabel } from "@/lib/drops/format";
import { listMyDrops } from "@/lib/drops/mine";
import type { MyDrop } from "@/lib/drops/types";
import {
  addTrailStop,
  deleteTrail,
  KINDS,
  myTrails,
  saveTrail,
  setTrailStops,
  type MyTrails,
  type Trail,
  type TrailInput,
} from "@/lib/trails";

const blankForm = (): TrailInput => ({ title: "", kind: "tour", description: "", awardTitle: "" });

const formFrom = (t: Trail): TrailInput => ({
  id: t.id,
  title: t.title,
  kind: t.kind,
  description: t.description,
  awardTitle: t.awardTitle,
});

/** "up to 10", or "any number of" with no limit. */
const upTo = (n: number | null, what: string) => (n === null ? `any number of ${what}` : `up to ${n.toLocaleString("en-US")} ${what}`);

type Loaded = { userId: string; mine: MyTrails | null; drops: MyDrop[] };

export function YourTrails() {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const [version, setVersion] = useState(0);
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [form, setForm] = useState<TrailInput | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirming, setConfirming] = useState<string | null>(null);
  const [shown, setShown] = useState<string | null>(null);
  const showRoute = useRoute();

  useEffect(() => {
    if (!userId) return;
    let cancelled = false;
    Promise.all([myTrails(), listMyDrops().catch(() => [] as MyDrop[])]).then(
      ([mine, drops]) => !cancelled && setLoaded({ userId, mine, drops }),
    );
    return () => {
      cancelled = true;
    };
  }, [userId, version]);

  const mine = loaded?.userId === userId ? loaded.mine : undefined;
  const limits = mine?.limits;
  const atLimit = Boolean(mine && limits?.trails !== null && mine.trails.length >= (limits?.trails ?? 0));
  // Drops that can still join a trail: not on one already, and not turned down.
  const free = (loaded?.userId === userId ? loaded.drops : []).filter((d) => !d.trail && d.review !== "rejected");

  function change(update: Partial<TrailInput>) {
    setForm((f) => (f ? { ...f, ...update } : f));
  }

  /** Runs a change, then loads everything again. */
  async function run(action: () => Promise<string | null>) {
    setBusy(true);
    setError(null);
    const failed = await action();
    setBusy(false);
    if (failed) return setError(failed);
    setVersion((v) => v + 1);
  }

  async function save() {
    if (!form) return;
    if (!form.title.trim()) return setError("Give it a name.");
    await run(async () => {
      const saved = await saveTrail({
        ...form,
        title: form.title.trim(),
        description: form.description.trim(),
        awardTitle: form.awardTitle.trim(),
      });
      if ("error" in saved) return saved.error;
      setForm(null);
      return null;
    });
  }

  const order = (t: Trail, ids: string[]) =>
    run(async () => {
      const result = await setTrailStops(t.id, ids);
      return "error" in result ? result.error : null;
    });

  function move(t: Trail, at: number, by: -1 | 1) {
    const ids = t.stops.map((s) => s.dropId);
    [ids[at], ids[at + by]] = [ids[at + by], ids[at]];
    void order(t, ids);
  }

  function toggleRoute(t: Trail) {
    if (shown === t.id) {
      setShown(null);
      return showRoute(null);
    }
    setShown(t.id);
    showRoute(t.stops.map((s) => ({ lat: s.lat, lng: s.lng })));
  }

  return (
    <>
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Hunts and community sets</h1>
        <p className="text-sm text-muted">
          Made from your drops. A community set is open: every spot is on the map with the path between them, to collect
          in any order, or it&apos;s one spot on its own. A hunt is a game to unlock as you go: each next stop appears, with
          the way to it, once the one before is collected. People who collect every stop get its award, numbered in the
          order they finished, and 100 XP. You can make both in the app too.
        </p>
      </div>

      {session.status === "loading" && <p className="text-sm text-muted">Loading…</p>}
      {session.status === "signed-out" && <SignIn next="/trails" lead="Sign in to make hunts and community sets." />}
      {userId && mine === undefined && <p className="text-sm text-muted">Loading…</p>}
      {userId && mine === null && <p className="text-sm text-rejected">Couldn&apos;t load them. Try again in a moment.</p>}

      {limits && (
        <p className="text-sm text-muted">
          Your plan: {upTo(limits.trails, limits.trails === 1 ? "hunt or community set" : "hunts and community sets")}, with{" "}
          {upTo(limits.stops, "stops")} each.{" "}
          {limits.stops !== null && (
            <>
              Need more?{" "}
              <Link href="/plan" className="font-medium text-accent hover:underline">
                Contact us
              </Link>
              .
            </>
          )}
        </p>
      )}

      {error && (
        <p role="alert" className="text-sm text-rejected">
          {error}
        </p>
      )}

      {mine && !form && (
        <button
          type="button"
          onClick={() => {
            setError(null);
            setForm(blankForm());
          }}
          disabled={atLimit}
          className={primaryButton}
        >
          New hunt or community set
        </button>
      )}
      {mine && !form && atLimit && (
        <p className="text-sm text-muted">
          You have as many hunts and community sets as your plan allows.{" "}
          <Link href="/plan" className="font-medium text-accent hover:underline">
            See plans
          </Link>
        </p>
      )}

      {form && (
        <form
          className="flex flex-col gap-4 rounded-lg border border-line p-3"
          onSubmit={(event) => {
            event.preventDefault();
            void save();
          }}
        >
          <h2 className="text-base font-semibold">
            {form.id ? "Edit it" : form.kind === "tour" ? "New community set" : "New hunt"}
          </h2>
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-2 text-sm font-semibold">Kind</legend>
            {KINDS.map((k) => (
              <label key={k.id} className={choiceCard}>
                <input
                  type="radio"
                  name="kind"
                  checked={form.kind === k.id}
                  onChange={() => change({ kind: k.id })}
                  className="mt-1 accent-accent"
                />
                <span className="text-sm">
                  <b className="block">{k.name}</b>
                  <span className="text-muted">{k.line}</span>
                </span>
              </label>
            ))}
          </fieldset>
          <label className={labelClass}>
            Name
            <input
              value={form.title}
              maxLength={60}
              placeholder='Like "Murals of East Austin"'
              onChange={(e) => change({ title: e.target.value })}
              className={inputClass}
            />
          </label>
          <label className={labelClass}>
            About it (optional)
            <textarea
              value={form.description}
              maxLength={400}
              rows={2}
              onChange={(e) => change({ description: e.target.value })}
              className={`${inputClass} py-2 leading-normal`}
            />
          </label>
          <label className={labelClass}>
            The award for finishing it
            <input
              value={form.awardTitle}
              maxLength={60}
              placeholder={form.title.trim() ? `${form.title.trim()} complete` : "Like \"Mural walker\""}
              onChange={(e) => change({ awardTitle: e.target.value })}
              className={inputClass}
            />
            <span className="text-xs font-normal text-muted">
              People who collect every stop get it, numbered in the order they finished, with 100 XP.
            </span>
          </label>
          <div className="flex gap-2">
            <button type="button" onClick={() => setForm(null)} className={`${secondaryButton} flex-1`}>
              Cancel
            </button>
            <button type="submit" disabled={busy} className={`${primaryButton} flex-[2]`}>
              {busy ? "Saving…" : form.id ? "Save changes" : form.kind === "tour" ? "Make the set" : "Make the hunt"}
            </button>
          </div>
        </form>
      )}

      {mine && mine.trails.length === 0 && !form && (
        <p className="text-sm text-muted">None yet. Make one, then add your drops to it as stops.</p>
      )}

      {mine?.trails.map((t) => {
        const full = limits?.stops !== null && t.stops.length >= (limits?.stops ?? 0);
        const blocked = t.stops.find((s) => !s.onMap);
        return (
          <Fold
            key={t.id}
            open={mine.trails.length === 1}
            title={t.title}
            detail={`${t.kind === "tour" ? "Community set" : "Hunt"} · ${t.stops.length} ${t.stops.length === 1 ? "stop" : "stops"} · ${t.started} started · ${t.finished} finished${t.review === "pending" ? " · waiting for review" : t.review === "rejected" ? " · not approved" : ""}`}
          >
            {t.review === "pending" && (
              <p className="text-sm text-review">Waiting for Hololoco to check it. Everyone sees it once it&apos;s approved.</p>
            )}
            {t.review === "rejected" && (
              <p className="text-sm text-rejected">
                Not approved{t.reviewReason ? `: ${t.reviewReason}` : "."} Change it to send it again.
              </p>
            )}
            {t.description && <p className="text-sm">{t.description}</p>}
            <p className="text-sm text-muted">Award: {t.awardTitle}</p>
            {t.kind === "trail" && t.stops.length === 1 && <p className="text-sm">Add at least one more stop.</p>}
            {blocked &&
              (t.kind === "tour" ? (
                <p className="text-sm text-review">
                  Stop {blocked.position} isn&apos;t on the map right now, so nobody can finish the set.
                </p>
              ) : (
                <p className="text-sm text-review">
                  Stop {blocked.position} isn&apos;t on the map right now, so nobody can get past stop{" "}
                  {Math.max(blocked.position - 1, 1)}
                  {blocked.position === 1 ? " to start" : ""}.
                </p>
              ))}

            {t.stops.length > 0 && (
              <ol className="flex flex-col">
                {t.stops.map((s, i) => (
                  <li key={s.dropId} className="flex items-center justify-between gap-2 border-t border-line py-1.5 text-sm">
                    <span className="min-w-0">
                      <b className="block truncate font-semibold">
                        {s.position}. {s.title}
                      </b>
                      <span className="block text-muted">
                        {typeLabel[s.type]} ·{" "}
                        {t.kind === "tour" || s.position === 1 ? "shows from afar" : "hidden until the stop before"}
                        {!s.onMap && " · not on the map now"}
                      </span>
                    </span>
                    <span className="flex shrink-0">
                      <button
                        type="button"
                        aria-label={`Move ${s.title} earlier`}
                        disabled={busy || i === 0}
                        onClick={() => move(t, i, -1)}
                        className={`${textButton} px-2 disabled:opacity-30`}
                      >
                        ↑
                      </button>
                      <button
                        type="button"
                        aria-label={`Move ${s.title} later`}
                        disabled={busy || i === t.stops.length - 1}
                        onClick={() => move(t, i, 1)}
                        className={`${textButton} px-2 disabled:opacity-30`}
                      >
                        ↓
                      </button>
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => void order(t, t.stops.filter((x) => x.dropId !== s.dropId).map((x) => x.dropId))}
                        className={`${textButton} text-muted`}
                      >
                        Remove
                      </button>
                    </span>
                  </li>
                ))}
              </ol>
            )}

            {!full && free.length > 0 && (
              <label className={labelClass}>
                Add one of your drops
                <select
                  value=""
                  disabled={busy}
                  onChange={(event) => {
                    const id = event.target.value;
                    if (id)
                      void run(async () => {
                        const result = await addTrailStop(t.id, id);
                        return "error" in result ? result.error : null;
                      });
                  }}
                  className={inputClass}
                >
                  <option value="">Choose a drop</option>
                  {free.map((d) => (
                    <option key={d.id} value={d.id}>
                      {d.title} ({typeLabel[d.type].toLowerCase()})
                    </option>
                  ))}
                </select>
              </label>
            )}

            <div className="flex flex-wrap gap-x-4">
              {!full && (
                <Link href={`/add?trail=${t.id}`} className={textButton}>
                  Add a new stop
                </Link>
              )}
              {t.stops.length > 0 && (
                <button type="button" onClick={() => toggleRoute(t)} className={textButton}>
                  {shown === t.id ? "Hide the route" : "Show on the map"}
                </button>
              )}
              <button
                type="button"
                onClick={() => {
                  setError(null);
                  setForm(formFrom(t));
                }}
                className={textButton}
              >
                Edit
              </button>
              {confirming === t.id ? (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => {
                    setConfirming(null);
                    void run(() => deleteTrail(t.id));
                  }}
                  className={`${textButton} text-rejected`}
                >
                  Delete it? Its drops stay on the map.
                </button>
              ) : (
                <button type="button" onClick={() => setConfirming(t.id)} className={`${textButton} text-muted`}>
                  Delete
                </button>
              )}
            </div>
          </Fold>
        );
      })}
    </>
  );
}
