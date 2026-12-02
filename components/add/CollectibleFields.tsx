"use client";

// An object as an item in one of the person's collections: which collection, how
// rare, and how many copies will ever exist. Every collectible has a cap, up to what
// the plan allows. The collection's style suggests the rest.

import Link from "next/link";
import { useEffect, useState } from "react";
import { useSession } from "@/components/auth/session";
import { choiceCard, inputClass, labelClass, textButton } from "@/components/ui";
import { myCollections, RARITIES, rarityName, STYLES, suggestedCopies, type MyCollections } from "@/lib/collections";
import type { DraftCollectible } from "./draft";

export function CollectibleFields({
  value,
  editing,
  update,
}: {
  value: DraftCollectible;
  /** The drop being edited, if any. */
  editing: string | null;
  update: (change: Partial<DraftCollectible>) => void;
}) {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const [loaded, setLoaded] = useState<{ userId: string; mine: MyCollections | null } | null>(null);

  useEffect(() => {
    if (!userId || !value.on) return;
    let cancelled = false;
    myCollections().then((mine) => !cancelled && setLoaded({ userId, mine }));
    return () => {
      cancelled = true;
    };
  }, [userId, value.on]);

  const mine = loaded?.userId === userId ? loaded.mine : undefined;
  const most = mine?.limits.copies ?? null;
  const collection = mine?.collections.find((c) => c.id === value.collectionId) ?? null;
  const style = STYLES.find((s) => s.id === collection?.style);
  // Others already in the collection: a series matches them; a limited edition has room for one.
  const others = collection?.items.filter((i) => i.dropId !== editing) ?? [];
  const first = others[0];
  const locked = value.collected > 0;

  return (
    <div className="flex flex-col gap-3 rounded-lg border border-line p-3">
      <label className="flex min-h-11 cursor-pointer items-center gap-3 text-sm font-medium">
        <input
          type="checkbox"
          checked={value.on}
          disabled={locked}
          onChange={(event) => update({ on: event.target.checked })}
          className="size-5 accent-accent"
        />
        Make it a collectible
      </label>
      {!value.on && (
        <p className="-mt-2 text-xs text-muted">
          A numbered, limited edition in one of your collections, kept on its own shelf in people&apos;s bags.
        </p>
      )}

      {value.on && session.status === "signed-out" && (
        <p className="text-sm text-muted">Sign in when you publish, then choose its collection on the Collections page.</p>
      )}
      {value.on && userId && mine === undefined && <p className="text-sm text-muted">Loading your collections…</p>}
      {value.on && userId && mine?.collections.length === 0 && (
        <p className="text-sm">
          You don&apos;t have a collection yet.{" "}
          <Link href="/collections" className="font-medium text-accent hover:underline">
            Make one
          </Link>{" "}
          first; this drop stays saved while you do.
        </p>
      )}

      {value.on && mine && mine.collections.length > 0 && (
        <>
          <label className={labelClass}>
            Collection
            <select
              value={value.collectionId ?? ""}
              disabled={locked}
              onChange={(event) => update({ collectionId: event.target.value || null })}
              className={inputClass}
            >
              <option value="">Choose one</option>
              {mine.collections.map((c) => (
                <option key={c.id} value={c.id}>
                  {c.title} ({c.items.length} {c.items.length === 1 ? "item" : "items"})
                </option>
              ))}
            </select>
            {style && <span className="text-xs font-normal text-muted">{style.name}: {style.line}</span>}
          </label>

          {collection?.style === "limited" && others.length > 0 && (
            <p className="text-sm text-rejected">A limited edition holds one item, and this one has it. Choose another collection.</p>
          )}
          {collection?.style === "series" && first && (first.rarity !== value.rarity || first.copies !== value.copies) && !locked && (
            <p className="text-sm">
              In a series, every item matches: {rarityName(first.rarity)}, {first.copies.toLocaleString("en-US")} copies.{" "}
              <button type="button" onClick={() => update({ rarity: first.rarity, copies: first.copies })} className={textButton}>
                Match it
              </button>
            </p>
          )}

          <fieldset className="flex flex-col gap-1">
            <legend className="mb-1 text-sm font-medium">Rarity</legend>
            <div className="flex flex-wrap gap-2">
              {RARITIES.map((r) => (
                <label
                  key={r.id}
                  className={`flex min-h-11 cursor-pointer items-center gap-2 rounded-full border px-3 text-sm ${
                    value.rarity === r.id ? "border-accent bg-accent-wash" : "border-line"
                  } ${locked ? "cursor-default opacity-70" : ""}`}
                >
                  <input
                    type="radio"
                    name="collectible-rarity"
                    checked={value.rarity === r.id}
                    disabled={locked}
                    onChange={() => update({ rarity: r.id })}
                    className="accent-accent"
                  />
                  {r.name}
                </label>
              ))}
            </div>
          </fieldset>

          <label className={labelClass}>
            How many copies will ever exist
            <input
              type="number"
              inputMode="numeric"
              min={Math.max(1, value.collected)}
              max={locked ? value.copies : (most ?? 1000000)}
              value={value.copies || ""}
              onChange={(event) => update({ copies: event.target.value === "" ? 0 : Math.floor(Number(event.target.value)) })}
              className={inputClass}
            />
            <span className="text-xs font-normal text-muted">
              {locked
                ? `${value.collected} collected so far. The rarity and collection stay, and there can only be fewer copies, not more.`
                : most !== null
                  ? `Up to ${most.toLocaleString("en-US")} on your plan. `
                  : "No limit for staff, but there's always a number. "}
              {!locked && most !== null && (
                <>
                  Need more?{" "}
                  <Link href="/plan" className="font-medium text-accent hover:underline">
                    Contact us
                  </Link>
                  .
                </>
              )}
            </span>
          </label>
          {!locked && most !== null && value.copies > most && (
            <p className="text-sm text-rejected">That&apos;s more than your plan allows for one item.</p>
          )}
          {collection?.style === "tiered" && !locked && most !== null && (
            <p className="text-sm">
              Tiered suggests {suggestedCopies(value.rarity, most).toLocaleString("en-US")} copies for {rarityName(value.rarity).toLowerCase()}.{" "}
              <button type="button" onClick={() => update({ copies: suggestedCopies(value.rarity, most) })} className={textButton}>
                Use it
              </button>
            </p>
          )}
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-1 text-sm font-medium">Where it shows</legend>
            <label className={choiceCard}>
              <input
                type="radio"
                name="collectible-shows"
                checked={!value.onMap}
                onChange={() => update({ onMap: false })}
                className="mt-1 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Hidden until someone&apos;s close</b>
                <span className="text-muted">
                  It shows up in the app once a player is in range, and their phone tells them. Good for a hunt.
                </span>
              </span>
            </label>
            <label className={choiceCard}>
              <input
                type="radio"
                name="collectible-shows"
                checked={value.onMap}
                onChange={() => update({ onMap: true })}
                className="mt-1 accent-accent"
              />
              <span className="text-sm">
                <b className="block">On the map from afar</b>
                <span className="text-muted">
                  Players see it from up to 10 km away and can plan a route. Good for things meant to be found, like
                  murals.
                </span>
              </span>
            </label>
            <span className="text-xs text-muted">You can change this any time, even once copies are out.</span>
          </fieldset>
        </>
      )}
    </div>
  );
}
