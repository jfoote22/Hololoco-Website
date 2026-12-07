// Hololoco's privacy notice and terms of use, in plain words. A draft for a lawyer to review
// before the map opens to the public. The app's privacy screen says the same in short, and
// PRIVACY_VERSION goes up whenever what's kept changes (people are asked to agree again).

import Link from "next/link";

export const PRIVACY_VERSION = 1;
export const UPDATED = "December 5, 2026";

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section className="flex flex-col gap-1.5">
      <h3 className="text-base font-semibold">{title}</h3>
      <div className="flex flex-col gap-1.5 text-sm leading-relaxed">{children}</div>
    </section>
  );
}

export function Privacy() {
  return (
    <article className="flex flex-col gap-4" aria-labelledby="privacy-heading">
      <div className="flex flex-col gap-1">
        <h2 id="privacy-heading" className="text-[20px] font-bold">Privacy</h2>
        <p className="text-[13px] text-muted">Updated {UPDATED}. Draft: a lawyer is reviewing it before Hololoco opens to the public.</p>
      </div>
      <p className="rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
        <b>The short version:</b> we keep only what the game needs. We never sell anything about you, there are no ads,
        and we don&apos;t track you across other apps or websites. Location for alerts stays on your phone. You can
        delete your account, and everything with it, at any time.
      </p>
      <Section title="What we keep">
        <ul className="flex list-disc flex-col gap-1 pl-5">
          <li>Your account: your email address (to sign in), the name and handle you choose, and that you confirmed you&apos;re 18 or older if you post.</li>
          <li>What you do in Hololoco: what you collect, redeem, trade or give, your friends and notes, quests and XP.</li>
          <li>Where you were when you collect, pick up, leave or redeem something: that one spot, to check you&apos;re really there. We keep your last collecting spot to spot impossible jumps. We don&apos;t keep a history of where you&apos;ve been.</li>
          <li>What you post: drops, photos and 3D models, and reports you send.</li>
          <li>For businesses: your counter cards, coupons and the visit counts they produce, and your billing details (kept by Stripe, not us).</li>
        </ul>
      </Section>
      <Section title="Location">
        <p>
          The map needs your location while you use the app, to show what&apos;s near you. When you collect or redeem
          something, the spot is sent to check you&apos;re there.
        </p>
        <p>
          If you turn on nearby alerts, your phone watches for the places where you hold coupons and tells you when
          you&apos;re close: that happens on your phone, and your location isn&apos;t sent anywhere. Now and then it asks
          Hololoco for new deals in your area, sending a rough spot (to about a kilometre), which isn&apos;t kept.
        </p>
      </Section>
      <Section title="What businesses see">
        <p>
          When you redeem a business&apos;s coupon, it sees your handle, which visit it was, and, if a friend gave you a
          pass-on coupon, that friend&apos;s handle. It sees totals of how many people came back. It doesn&apos;t see your
          email, your location or anything else you do.
        </p>
      </Section>
      <Section title="Who helps us run it">
        <p>
          Supabase (our database and sign-in), Vercel (this website), Mapbox (maps and directions), Stripe (business
          payments), our email provider (sign-in codes and the weekly business email), and Anthropic (an automatic check
          of what people post, before it goes on the map). Each gets only what its job needs and may not use it for
          anything else.
        </p>
      </Section>
      <Section title="Never sold">
        <p>We don&apos;t sell or rent anything about you, to anyone, and we don&apos;t use it for advertising.</p>
      </Section>
      <Section title="Deleting your account">
        <p>
          In the app, go to Me, then Delete account; or <Link href="/account" className="font-medium text-accent hover:underline">delete it here</Link>.
          Your account, profile, drops, items, friends, notes and history are deleted at once. Coupons other people already
          collected from your drops stay theirs. Backups are kept for up to 7 days.
        </p>
      </Section>
      <Section title="Ages">
        <p>Hololoco is for people 13 and older. Posting on the map, and business accounts, need you to be 18 or older.</p>
      </Section>
      <Section title="Questions">
        <p>
          Write to us through the <Link href="/report" className="font-medium text-accent hover:underline">contact form</Link>.
          If this notice changes what we keep, the app asks you to agree again.
        </p>
      </Section>
    </article>
  );
}

export function Terms() {
  return (
    <article className="flex flex-col gap-4" aria-labelledby="terms-heading">
      <div className="flex flex-col gap-1">
        <h2 id="terms-heading" className="text-[20px] font-bold">Terms of use</h2>
        <p className="text-[13px] text-muted">Updated {UPDATED}. Draft: a lawyer is reviewing it before Hololoco opens to the public.</p>
      </div>
      <Section title="Playing">
        <p>
          Hololoco is a map of things to find: messages, objects, and coupons from local businesses. Be where you say you
          are: faking your location, using more than one account to get more coupons, or selling coupons isn&apos;t
          allowed, and can close your account.
        </p>
        <p>Watch where you&apos;re going. Don&apos;t go onto private property or anywhere unsafe to reach a drop.</p>
      </Section>
      <Section title="Coupons">
        <p>
          A coupon is the business&apos;s promise, not Hololoco&apos;s. Each has the business&apos;s terms, can run out,
          and can&apos;t be exchanged for cash. A business may refuse a coupon that was faked or misused. Pass-on coupons
          are for a friend&apos;s first visit only.
        </p>
      </Section>
      <Section title="Posting">
        <p>
          You&apos;re responsible for what you post. Nothing illegal, hateful, sexual, violent, misleading, or that
          shares someone else&apos;s private details. Drops are checked before they go on the map, and anyone can report
          one. We may remove anything that breaks these rules, and close accounts that keep breaking them.
        </p>
      </Section>
      <Section title="Businesses">
        <p>
          Businesses must honour the coupons they put on the map while they&apos;re live, describe them truthfully, and
          follow the law for promotions where they are. Billing is $20 a month, or $0 a month plus $2 for each return
          visit, as chosen on Your plan; it&apos;s charged by Stripe, and you can cancel at any time.
        </p>
      </Section>
      <Section title="Giveaways">
        <p>
          Nobody pays to play or to find a drop. Rarer drops are harder to find; finding one is never guaranteed.
        </p>
      </Section>
      <Section title="The service">
        <p>
          Hololoco is provided as it is. We work to keep it running and accurate but can&apos;t promise it always will be,
          and we aren&apos;t responsible for what businesses or other people do. These terms may change; if they change
          in a way that matters, we&apos;ll tell you in the app.
        </p>
      </Section>
    </article>
  );
}
