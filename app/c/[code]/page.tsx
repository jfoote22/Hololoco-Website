import type { Metadata } from "next";
import { SheetHeight } from "@/components/map/SheetHeight";
import { CounterLanding, type CounterPage } from "@/components/business/CounterLanding";
import { serverClient } from "@/lib/supabase/server";

// A counter card's QR code, scanned with a phone's camera: the business, its first-visit
// deal and offers, and how to get the app. Each scan is counted (once a visitor a day).

// Every card's page is made when it's asked for (the code is in the URL), so it may wait
// for the URL: the map in the layout reads it.
export const instant = false;

async function load(code: string): Promise<CounterPage | null> {
  const client = await serverClient();
  if (!client) return null;
  const { data, error } = await client.rpc("counter_page", { code });
  if (error || !data) return null;
  return data as CounterPage;
}

export async function generateMetadata({ params }: PageProps<"/c/[code]">): Promise<Metadata> {
  const page = await load((await params).code);
  return {
    title: page ? `${page.business} on Hololoco` : "Counter card",
    description: page?.firstVisit ? `${page.firstVisit.savings} on your first visit to ${page.business}.` : undefined,
  };
}

export default async function CounterScreen({ params }: PageProps<"/c/[code]">) {
  const { code } = await params;
  const page = await load(code);
  return (
    <>
      <SheetHeight size="full" />
      <CounterLanding code={code} page={page} />
    </>
  );
}
