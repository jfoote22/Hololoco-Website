import type { Metadata } from "next";
import { SheetHeight } from "@/components/map/SheetHeight";
import { ShareLanding } from "@/components/share/ShareLanding";

// A friend's share link (made in the app): the deal on the map, who sent it, and the app.
// The link is opened in the browser, so a preview in a chat app doesn't count as an open.

// The code is in the URL, so the page waits for it: the map in the layout reads it.
export const instant = false;

export const metadata: Metadata = {
  title: "A deal from a friend",
  description: "A friend sent you a deal on Hololoco. Save it, then use it at the counter.",
  robots: { index: false, follow: false },
};

export default async function ShareScreen({ params }: PageProps<"/s/[code]">) {
  const { code } = await params;
  return (
    <>
      <SheetHeight size="full" />
      <ShareLanding code={code} />
    </>
  );
}
