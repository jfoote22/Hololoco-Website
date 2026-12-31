// Where to get the app. Until it's on Google Play, Android phones can install the APK from
// the app repository's newest GitHub release (its file must be named Hololoco.apk).

export const PLAY = process.env.NEXT_PUBLIC_PLAY_STORE_URL ?? "";
export const APP_STORE = process.env.NEXT_PUBLIC_APP_STORE_URL ?? "";

export const APK = "https://github.com/jfoote22/Hololoco-MobileApp/releases/latest/download/Hololoco.apk";

/** Only in the browser: call it after the page has loaded. */
export const isAndroid = () => /android/i.test(navigator.userAgent);
