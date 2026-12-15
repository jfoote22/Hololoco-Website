// The printed counter card: a 4 × 6 inch card (portrait) with the business's name, the
// first-visit deal, the QR code and the short address under it. One SVG, so it prints and
// downloads the same everywhere.

import { counterUrl } from "@/lib/business";
import { qrPath } from "@/lib/qr";

const escape = (text: string) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Splits text into lines of at most `max` characters, at spaces. */
function lines(text: string, max: number, most: number): string[] {
  const out: string[] = [];
  let line = "";
  for (const word of text.split(/\s+/).filter(Boolean)) {
    if (line && (line + " " + word).length > max) {
      out.push(line);
      line = word;
    } else line = line ? `${line} ${word}` : word;
  }
  if (line) out.push(line);
  if (out.length > most) {
    out.length = most;
    out[most - 1] = out[most - 1].replace(/\s*\S*$/, "") + "…";
  }
  return out;
}

export function counterCardSvg(input: {
  code: string;
  business: string;
  counter: string;
  firstVisit: string | null;
  /** The 6 digits for typing in the app when the camera can't scan the code. */
  backupCode?: string | null;
}): string {
  const url = counterUrl(input.code);
  const { path, size } = qrPath(url);
  // 400 × 600 units = 4 × 6 inches at 100 units an inch.
  const qrSide = 240;
  const scale = qrSide / size;
  const qrX = (400 - qrSide) / 2;
  const qrY = 230;
  const name = lines(input.business, 22, 2);
  const deal = input.firstVisit ? lines(input.firstVisit, 30, 2) : ["Scan for deals here"];
  const text = (y: number, value: string, size: number, weight = 400, fill = "#14202b") =>
    `<text x="200" y="${y}" text-anchor="middle" font-family="Outfit, 'DM Sans', Arial, sans-serif" font-size="${size}" font-weight="${weight}" fill="${fill}">${escape(value)}</text>`;
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" width="4in" height="6in" viewBox="0 0 400 600">`,
    `<rect width="400" height="600" rx="18" fill="#ffffff" stroke="#d4dbe1" stroke-width="2"/>`,
    `<rect x="0" y="0" width="400" height="70" rx="18" fill="#0f7c84"/><rect x="0" y="40" width="400" height="30" fill="#0f7c84"/>`,
    text(46, "hololoco", 28, 700, "#ffffff"),
    ...name.map((l, i) => text(112 + i * 30, l, 26, 700)),
    ...deal.map((l, i) => text(112 + name.length * 30 + 10 + i * 24, l, 19, 600, "#0f7c84")),
    `<rect x="${qrX - 14}" y="${qrY - 14}" width="${qrSide + 28}" height="${qrSide + 28}" rx="12" fill="#ffffff" stroke="#14202b" stroke-width="3"/>`,
    `<path transform="translate(${qrX} ${qrY}) scale(${scale})" d="${path}" fill="#14202b" shape-rendering="crispEdges"/>`,
    ...(input.backupCode
      ? [
          text(qrY + qrSide + 42, "Scan with the Hololoco app to redeem", 16, 600),
          text(qrY + qrSide + 70, `or type ${input.backupCode.slice(0, 3)} ${input.backupCode.slice(3)}`, 22, 700, "#0f7c84"),
        ]
      : [
          text(qrY + qrSide + 44, "Scan with your camera", 18, 600),
          text(qrY + qrSide + 68, `or the Hololoco app to redeem`, 15, 400, "#53606b"),
        ]),
    text(578, `${url.replace(/^https:\/\/www\./, "")} · ${input.counter}`, 12, 400, "#53606b"),
    `</svg>`,
  ].join("");
}

/** Opens the card on its own in a new window and asks to print it. */
export function printCard(svg: string, title: string) {
  const win = window.open("", "_blank", "width=520,height=760");
  if (!win) return false;
  win.document.write(
    `<!doctype html><html><head><title>${escape(title)}</title><style>@page{size:4in 6in;margin:0}html,body{margin:0}svg{display:block}</style></head><body>${svg}</body></html>`,
  );
  win.document.close();
  win.focus();
  // A moment for the fonts, then the print dialog.
  setTimeout(() => win.print(), 300);
  return true;
}

/** Saves the card as an SVG file (print shops and most design apps open it). */
export function downloadCard(svg: string, fileName: string) {
  const url = URL.createObjectURL(new Blob([svg], { type: "image/svg+xml" }));
  const a = document.createElement("a");
  a.href = url;
  a.download = fileName;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
