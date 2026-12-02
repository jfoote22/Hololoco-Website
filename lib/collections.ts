// Collections: sets of collectible objects that anyone makes. Each item is one of
// the person's object drops, with its number in the collection, a rarity and how
// many copies will ever exist. The database enforces every rule (the collections
// migration); this reads and changes them from the browser and puts its answers
// into plain words.

import { browserClient } from "@/lib/supabase/browser";
import { errorText } from "@/lib/drops/mine";

export type CollectibleRarity = "common" | "uncommon" | "rare" | "ultra_rare" | "legendary";

export const RARITIES: { id: CollectibleRarity; name: string }[] = [
  { id: "common", name: "Common" },
  { id: "uncommon", name: "Uncommon" },
  { id: "rare", name: "Rare" },
  { id: "ultra_rare", name: "Ultra rare" },
  { id: "legendary", name: "Legendary" },
];

export const rarityName = (rarity: CollectibleRarity) => RARITIES.find((r) => r.id === rarity)?.name ?? rarity;

export type CollectionStyle = "series" | "tiered" | "limited" | "custom";

/** The templates a collection can follow: what they're like, and what they suggest for each item. */
export const STYLES: { id: CollectionStyle; name: string; line: string }[] = [
  { id: "series", name: "Series", line: "Every item is equal: the same rarity and the same number of copies, like 10 characters, 1 to 10." },
  { id: "tiered", name: "Tiered", line: "Many commons, fewer uncommons and rares, and the fewest legendaries. Rarer items get fewer copies." },
  { id: "limited", name: "Limited edition", line: "A single item with only a few copies, like an anniversary pin." },
  { id: "custom", name: "Custom", line: "Any mix of rarities and copies you like." },
];

/**
 * Tiered collections: suggested copies for a rarity, out of the most the plan
 * allows. Each step rarer has fewer: all, a third, a tenth, a thirtieth, a hundredth.
 */
export function suggestedCopies(rarity: CollectibleRarity, most: number): number {
  const share = { common: 1, uncommon: 1 / 3, rare: 1 / 10, ultra_rare: 1 / 30, legendary: 1 / 100 }[rarity];
  return Math.max(1, Math.floor(most * share));
}

export type CollectionItem = {
  dropId: string;
  title: string;
  position: number;
  rarity: CollectibleRarity;
  copies: number;
  /** On the map from afar, or hidden until a player is in range. */
  onMap: boolean;
  /** Copies captured so far. */
  collected: number;
  objectId: string | null;
  review: "pending" | "approved" | "rejected";
  paused: boolean;
};

export type Collection = {
  id: string;
  title: string;
  description: string;
  style: CollectionStyle;
  awardTitle: string;
  createdAt: string;
  /** How many people have finished it. */
  finished: number;
  items: CollectionItem[];
};

/** What the person's plan allows. Null: no limit (staff). */
export type CollectionLimits = { collections: number | null; items: number | null; copies: number | null };

export type MyCollections = { limits: CollectionLimits; collections: Collection[] };

export type CollectionInput = { id?: string; title: string; description: string; style: CollectionStyle; awardTitle: string };

/** Plain words for what the database said no to. */
export function collectionErrorText(error: { message?: string; code?: string } | null): string {
  const message = error?.message ?? "";
  if (message.includes("limit_collections"))
    return "You have as many collections as your plan allows. Ask for a bigger plan on Your plan.";
  if (message.includes("limit_collection_items"))
    return "This collection has as many items as your plan allows. Ask for a bigger plan on Your plan.";
  if (message.includes("limit_copies"))
    return "That's more copies than your plan allows for one item. Ask for a bigger plan, or contact us for more.";
  if (message.includes("limited_one_item")) return "A limited edition holds one item. Choose another style for more.";
  if (message.includes("collectible_in_use"))
    return "People have collected copies already, so its collection and rarity stay as they are.";
  if (message.includes("edition_closed"))
    return "People have collected copies already, so the number of copies can't go up. It can only end sooner.";
  if (message.includes("copies_below_collected")) return "More copies than that have been collected already.";
  if (message.includes("collection_in_use"))
    return "People have collected from this collection, so it stays. You can still change its name and description.";
  if (message.includes("collection_title")) return "Give the collection a name of up to 60 characters.";
  if (message.includes("collection_description")) return "Keep the description to 400 characters.";
  if (message.includes("award_title")) return "Keep the award's name to 60 characters.";
  if (message.includes("collection_not_found")) return "That collection isn't one of yours, or it's been deleted.";
  if (message.includes("collectible_objects_only")) return "Only objects can be collectibles.";
  if (message.includes("bad_copies")) return "Choose how many copies there will be: at least 1.";
  return errorText(error);
}

export async function myCollections(): Promise<MyCollections | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_collections");
  if (error || !data) return null;
  return data as MyCollections;
}

export async function saveCollection(input: CollectionInput): Promise<Collection | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Collections aren't switched on here yet." };
  const { data, error } = await client.rpc("save_collection", { payload: input });
  if (error) return { error: collectionErrorText(error) };
  return data as Collection;
}

export async function deleteCollection(id: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Collections aren't switched on here yet.";
  const { error } = await client.rpc("delete_collection", { collection_id: id });
  return error ? collectionErrorText(error) : null;
}

export async function setCollectible(
  dropId: string,
  collectionId: string,
  rarity: CollectibleRarity,
  copies: number,
  onMap: boolean,
): Promise<Collection | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Collections aren't switched on here yet." };
  const { data, error } = await client.rpc("set_collectible", {
    drop_id: dropId,
    collection_id: collectionId,
    rarity,
    copies,
    on_map: onMap,
  });
  if (error) return { error: collectionErrorText(error) };
  return data as Collection;
}

export async function unsetCollectible(dropId: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return null;
  const { error } = await client.rpc("unset_collectible", { drop_id: dropId });
  return error ? collectionErrorText(error) : null;
}
