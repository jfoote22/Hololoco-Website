// Trails: routes through someone's own drops, in order, like a mural tour or a pub
// crawl. Anyone makes them, within their plan. In the app the first stop shows on
// the map from afar; each next stop shows once the one before is captured, with the
// walking route to it, and the last one gives the trail's award. The database
// enforces every rule (the trails migration); this reads and changes trails from the
// browser and puts its answers into plain words.

import { browserClient } from "@/lib/supabase/browser";
import { errorText } from "@/lib/drops/mine";
import type { DropType, Review } from "@/lib/drops/types";

export type TrailStop = {
  dropId: string;
  title: string;
  type: DropType;
  /** 1 to n, in the order players go. */
  position: number;
  objectId: string | null;
  review: Review;
  paused: boolean;
  /** Live on the map now: approved, not paused, open, for everyone. A stop that isn't holds up everyone after it. */
  onMap: boolean;
  lat: number;
  lng: number;
};

/** trail: a hunt, each stop shown once the one before is captured. tour: a community set, every stop shown, in any order. */
export type TrailKind = "trail" | "tour";

export const KINDS: { id: TrailKind; name: string; line: string }[] = [
  {
    id: "tour",
    name: "Community set",
    line: "Spots to collect in any order, all on the map from the start with the path between them, like Austin's murals. Or one spot on its own, like the bats at the Congress Avenue bridge.",
  },
  {
    id: "trail",
    name: "Hunt",
    line: "A game to unlock as you go: only the first stop shows, and each next one appears, with the way to it, once the one before is collected.",
  },
];

/** A community set from anyone but staff waits for staff to approve it; changing it sends it back. Hunts need no review. */
export type TrailReview = "pending" | "approved" | "rejected";

export type Trail = {
  id: string;
  title: string;
  kind: TrailKind;
  description: string;
  awardTitle: string;
  review: TrailReview;
  /** Why staff turned it down, if they said. */
  reviewReason: string | null;
  createdAt: string;
  /** How many people have captured its first stop, and how many have finished. */
  started: number;
  finished: number;
  stops: TrailStop[];
};

/** What the person's plan allows. Null: no limit (staff). */
export type TrailLimits = { trails: number | null; stops: number | null };

export type MyTrails = { limits: TrailLimits; trails: Trail[] };

export type TrailInput = { id?: string; title: string; kind: TrailKind; description: string; awardTitle: string };

/** Plain words for what the database said no to. */
export function trailErrorText(error: { message?: string; code?: string } | null): string {
  const message = error?.message ?? "";
  if (message.includes("limit_trails")) return "You have as many hunts and community sets as your plan allows. Ask for a bigger plan on Your plan.";
  if (message.includes("limit_trail_stops"))
    return "That's more stops than your plan allows on one. Ask for a bigger plan on Your plan.";
  if (message.includes("stop_in_other_trail")) return "That drop is a stop on another of your hunts or sets. A drop can be in one.";
  if (message.includes("trail_title")) return "Give it a name of up to 60 characters.";
  if (message.includes("trail_description")) return "Keep the description to 400 characters.";
  if (message.includes("award_title")) return "Keep the award's name to 60 characters.";
  if (message.includes("trail_not_found")) return "That isn't one of yours, or it's been deleted.";
  if (message.includes("bad_stops")) return "Each drop can be a stop once.";
  if (message.includes("bad_kind")) return "Choose a hunt or a community set.";
  if (message.includes("not_staff")) return "Only staff review community sets.";
  if (message.includes("reason_too_long")) return "Keep the reason to 300 characters.";
  if (message.includes("not_found")) return "That drop isn't one of yours, or it's been deleted.";
  return errorText(error);
}

export async function myTrails(): Promise<MyTrails | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_trails");
  if (error || !data) return null;
  return data as MyTrails;
}

export async function saveTrail(input: TrailInput): Promise<Trail | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Trails aren't switched on here yet." };
  const { data, error } = await client.rpc("save_trail", { payload: input });
  if (error) return { error: trailErrorText(error) };
  return data as Trail;
}

export async function deleteTrail(id: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Trails aren't switched on here yet.";
  const { error } = await client.rpc("delete_trail", { trail_id: id });
  return error ? trailErrorText(error) : null;
}

/** Sets the trail's stops, in order. */
export async function setTrailStops(id: string, dropIds: string[]): Promise<Trail | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Trails aren't switched on here yet." };
  const { data, error } = await client.rpc("set_trail_stops", { trail_id: id, drop_ids: dropIds });
  if (error) return { error: trailErrorText(error) };
  return data as Trail;
}

/** Staff: a community set waiting for review, with who made it. */
export type QueuedTrail = Trail & {
  updatedAt: string;
  maker: { id: string; name: string; strikes: number; since: string };
};

/** Staff: community sets waiting for review, oldest change first. Throws for anyone else. */
export async function listTrailReviews(): Promise<QueuedTrail[]> {
  const client = browserClient();
  if (!client) return [];
  const { data, error } = await client.rpc("staff_trail_reviews");
  if (error) throw new Error(trailErrorText(error));
  return (data ?? []) as QueuedTrail[];
}

/** Staff: approve a community set, or turn it down with a reason its maker sees. */
export async function reviewTrail(id: string, approve: boolean, reason: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return null;
  const { error } = await client.rpc("review_trail", { trail_id: id, approve, reason: reason.trim() });
  return error ? trailErrorText(error) : null;
}

/** Adds a drop to the end of the trail. Already on it: nothing changes. */
export async function addTrailStop(id: string, dropId: string): Promise<Trail | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Trails aren't switched on here yet." };
  const { data, error } = await client.rpc("add_trail_stop", { trail_id: id, drop_id: dropId });
  if (error) return { error: trailErrorText(error) };
  return data as Trail;
}
