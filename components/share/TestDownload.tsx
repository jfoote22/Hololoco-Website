"use client";

// The app, for people a share link reaches before it's on Google Play: on an Android phone,
// the test version to install by hand; anywhere else, what's coming. Shown only once the
// deal has loaded in the browser, so it can ask which phone this is.

import { primaryButton, secondaryButton, textButton } from "@/components/ui";
import { APK, isAndroid } from "@/lib/download";

/** For the app to find the first time it opens: an install by hand can't carry the deal itself. */
function copyLink(code: string) {
  // Some in-app browsers have no clipboard, or refuse: step 3 covers them.
  navigator.clipboard?.writeText(`https://www.hololoco.com/s/${code}`).catch(() => {});
}

export function TestDownload({ code }: { code: string }) {
  const openLink = `hololoco://s/${code}`;
  if (!isAndroid())
    return (
      <>
        <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">
          The Hololoco app is coming soon to Google Play and the App Store. There&apos;s an early test version for Android: open this link on an
          Android phone to get it.
        </p>
        <a href={openLink} className={`${textButton} self-start`}>
          Already have the app? Open this deal
        </a>
      </>
    );
  return (
    <>
      <a href={APK} onClick={() => copyLink(code)} className={primaryButton}>
        Download the Android test version
      </a>
      <a href={openLink} className={secondaryButton}>
        I have the app: open this deal
      </a>
      <div className="flex flex-col gap-1.5 rounded-lg bg-wash px-3 py-2.5 text-sm">
        <ol className="flex list-decimal flex-col gap-1 pl-4">
          <li>
            Download it (about 42 MB), then open the file. Chrome may say &ldquo;File might be harmful&rdquo;, as it does for apps from outside
            Google Play.
          </li>
          <li>Android asks you to allow installs from your browser, and may warn you, because it isn&apos;t from Google Play.</li>
          <li>
            Open the app, and it takes you to this deal. (Download also copies this deal&apos;s link, so the app can find it.) If it doesn&apos;t,
            come back here and tap &ldquo;I have the app&rdquo;.
          </li>
        </ol>
        <p className="text-[13px] text-muted">
          This is an early test version, so expect rough edges. Installing it is your choice. It doesn&apos;t update itself: new versions are
          downloaded here.
        </p>
      </div>
    </>
  );
}
