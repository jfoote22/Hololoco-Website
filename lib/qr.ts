// QR codes as SVG paths, for counter cards. Medium error correction, so a scuffed or
// partly covered card still scans.

import QRCode from "qrcode";

/** The code's dark squares as one SVG path, in a square of `size` modules (without the quiet zone). */
export function qrPath(text: string): { path: string; size: number } {
  const qr = QRCode.create(text, { errorCorrectionLevel: "M" });
  const size = qr.modules.size;
  const data = qr.modules.data;
  let path = "";
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      if (data[y * size + x]) path += `M${x} ${y}h1v1h-1z`;
    }
  }
  return { path, size };
}
