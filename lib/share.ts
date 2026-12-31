// A friend's share link: the lyte_open_share database function.

import { dropFromJson, type DropJson } from "@/lib/drops/json";
import type { PublicDrop } from "@/lib/drops/types";
import { browserClient } from "@/lib/supabase/browser";

/** What a share link opens: the deal (null once it's off the map), and who sent it. */
export type SharedDeal = { code: string; dropId: string; from: string; drop: PublicDrop | null };

export async function openShare(code: string): Promise<SharedDeal | null> {
  const result = await browserClient()?.rpc("lyte_open_share", { code });
  if (!result || result.error || !result.data) return null;
  const deal = result.data as Omit<SharedDeal, "drop"> & { drop: DropJson | null };
  return { ...deal, drop: deal.drop ? dropFromJson(deal.drop) : null };
}
