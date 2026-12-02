"use client";

// Collections: sets of collectible objects people find on the map. Anyone can make
// them, within their plan. Each item is one of your object drops, a limited edition:
// you choose its rarity and how many copies will ever exist. Players who hold one
// of each get the collection's award, numbered in the order they finished.

import Link from "next/link";
import { useEffect, useState } from "react";
import { SignIn } from "@/components/auth/SignIn";
import { useSession } from "@/components/auth/session";
import { Fold } from "@/components/Fold";
import { choiceCard, inputClass, labelClass, primaryButton, secondaryButton, textButton } from "@/components/ui";
import {
  deleteCollection,
  myCollections,
  rarityName,
  saveCollection,
  STYLES,
  type Collection,
  type CollectionInput,
  type MyCollections,
} from "@/lib/collections";

const blankForm = (): CollectionInput => ({ title: "", description: "", style: "series", awardTitle: "" });

const formFrom = (c: Collection): CollectionInput => ({
  id: c.id,
  title: c.title,
  description: c.description,
  style: c.style,
  awardTitle: c.awardTitle,
});

const styleName = (style: Collection["style"]) => STYLES.find((s) => s.id === style)?.name ?? style;

/** "up to 10", or "any number of" with no limit. */
const upTo = (n: number | null, what: string) => (n === null ? `any number of ${what}` : `up to ${n.toLocaleString("en-US")} ${what}`);

export function YourCollections() {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const [version, setVersion] = useState(0);
  const [loaded, setLoaded] = useState<{ userId: string; mine: MyCollections | null } | null>(null);
  const [form, setForm] = useState<CollectionInput | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirming, setConfirming] = useState<string | null>(null);

  useEffect(() => {
    if (!userId) return;
    let cancelled = false;
    myCollections().then((mine) => !cancelled && setLoaded({ userId, mine }));
    return () => {
      cancelled = true;
    };
  }, [userId, version]);

  const mine = loaded?.userId === userId ? loaded.mine : undefined;
  const limits = mine?.limits;
  const atLimit = Boolean(mine && limits?.collections !== null && mine.collections.length >= (limits?.collections ?? 0));

  function change(update: Partial<CollectionInput>) {
    setForm((f) => (f ? { ...f, ...update } : f));
  }

  async function save() {
    if (!form) return;
    if (!form.title.trim()) return setError("Give the collection a name.");
    setBusy(true);
    setError(null);
    const saved = await saveCollection({
      ...form,
      title: form.title.trim(),
      description: form.description.trim(),
      awardTitle: form.awardTitle.trim(),
    });
    setBusy(false);
    if ("error" in saved) return setError(saved.error);
    setForm(null);
    setVersion((v) => v + 1);
  }

  async function remove(id: string) {
    setBusy(true);
    const failed = await deleteCollection(id);
    setBusy(false);
    setConfirming(null);
    if (failed) return setError(failed);
    setVersion((v) => v + 1);
  }

  return (
    <>
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Collections</h1>
        <p className="text-sm text-muted">
          Sets of collectible objects that people find on the map. Each item is a limited edition: you choose its rarity
          and how many copies will ever exist. People who collect one of each get the collection&apos;s award, numbered in
          the order they finished.
        </p>
      </div>

      {session.status === "loading" && <p className="text-sm text-muted">Loading…</p>}
      {session.status === "signed-out" && <SignIn next="/collections" lead="Sign in to make collections." />}
      {userId && mine === undefined && <p className="text-sm text-muted">Loading your collections…</p>}
      {userId && mine === null && <p className="text-sm text-rejected">Couldn&apos;t load your collections. Try again in a moment.</p>}

      {limits && (
        <p className="text-sm text-muted">
          Your plan: {upTo(limits.collections, limits.collections === 1 ? "collection" : "collections")}, with{" "}
          {upTo(limits.items, "items")} each and {upTo(limits.copies, "copies")} of an item.{" "}
          {limits.copies !== null && (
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
          New collection
        </button>
      )}
      {mine && !form && atLimit && (
        <p className="text-sm text-muted">
          You have as many collections as your plan allows.{" "}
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
          <h2 className="text-base font-semibold">{form.id ? "Edit the collection" : "New collection"}</h2>
          <label className={labelClass}>
            Name
            <input value={form.title} maxLength={60} onChange={(e) => change({ title: e.target.value })} className={inputClass} />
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

          <fieldset className="flex flex-col gap-2">
            <legend className="mb-2 text-sm font-semibold">Style</legend>
            {STYLES.map((style) => (
              <label key={style.id} className={choiceCard}>
                <input
                  type="radio"
                  name="style"
                  checked={form.style === style.id}
                  onChange={() => change({ style: style.id })}
                  className="mt-1 accent-accent"
                />
                <span className="text-sm">
                  <b className="block">{style.name}</b>
                  <span className="text-muted">{style.line}</span>
                </span>
              </label>
            ))}
          </fieldset>

          <label className={labelClass}>
            The award for finishing it
            <input
              value={form.awardTitle}
              maxLength={60}
              placeholder={form.title.trim() ? `${form.title.trim()} complete` : "Like \"Mural master\""}
              onChange={(e) => change({ awardTitle: e.target.value })}
              className={inputClass}
            />
            <span className="text-xs font-normal text-muted">
              People who hold one of each item get it, numbered in the order they finished, with 100 XP.
            </span>
          </label>

          <div className="flex gap-2">
            <button type="button" onClick={() => setForm(null)} className={`${secondaryButton} flex-1`}>
              Cancel
            </button>
            <button type="submit" disabled={busy} className={`${primaryButton} flex-[2]`}>
              {busy ? "Saving…" : form.id ? "Save changes" : "Make the collection"}
            </button>
          </div>
        </form>
      )}

      {mine && mine.collections.length === 0 && !form && (
        <p className="text-sm text-muted">No collections yet. Make one, then add objects to it.</p>
      )}

      {mine?.collections.map((c) => {
        const collected = c.items.reduce((n, i) => n + i.collected, 0);
        const full = (limits?.items !== null && c.items.length >= (limits?.items ?? 0)) || (c.style === "limited" && c.items.length >= 1);
        return (
          <Fold
            key={c.id}
            open={mine.collections.length === 1}
            title={c.title}
            detail={
              <>
                {styleName(c.style)} · {c.items.length} {c.items.length === 1 ? "item" : "items"} ·{" "}
                {collected.toLocaleString("en-US")} {collected === 1 ? "copy" : "copies"} collected · {c.finished} finished
              </>
            }
          >
            {c.description && <p className="text-sm">{c.description}</p>}
            <p className="text-sm text-muted">Award: {c.awardTitle}</p>

            {c.items.length > 0 && (
              <ol className="flex flex-col">
                {c.items.map((item) => (
                  <li key={item.dropId} className="flex items-center justify-between gap-2 border-t border-line py-2 text-sm">
                    <span>
                      <b className="font-semibold">
                        {item.position} of {c.items.length}: {item.title}
                      </b>
                      <span className="block text-muted">
                        {rarityName(item.rarity)} · {item.collected} of {item.copies.toLocaleString("en-US")} collected ·{" "}
                        {item.onMap ? "on the map from afar" : "hidden until close"}
                        {item.review === "pending" ? " · waiting for review" : item.review === "rejected" ? " · not approved" : ""}
                        {item.collected >= item.copies ? " · all collected" : item.paused ? " · paused" : ""}
                      </span>
                    </span>
                    <Link href={`/add?edit=${item.dropId}`} className={textButton}>
                      Edit
                    </Link>
                  </li>
                ))}
              </ol>
            )}

            <div className="flex flex-wrap gap-x-4">
              {!full && (
                <Link href={`/add?collection=${c.id}`} className={textButton}>
                  Add an item
                </Link>
              )}
              <button
                type="button"
                onClick={() => {
                  setError(null);
                  setForm(formFrom(c));
                }}
                className={textButton}
              >
                Edit
              </button>
              {collected === 0 &&
                (confirming === c.id ? (
                  <button type="button" disabled={busy} onClick={() => void remove(c.id)} className={`${textButton} text-rejected`}>
                    Delete it? Its objects stay on the map.
                  </button>
                ) : (
                  <button type="button" onClick={() => setConfirming(c.id)} className={textButton}>
                    Delete
                  </button>
                ))}
            </div>
          </Fold>
        );
      })}
    </>
  );
}
