// Company letterhead (الورق الرسمي): a blank A4 page the company uploads as a
// PDF or an image. It is turned into one A4 JPEG in the browser, stored in
// org_letterhead, and drawn behind every page of the printable documents.
import { useEffect, useState } from "react";
import { supabase, run, getOrg } from "../supabase.js";
import { sealFitSize, SEAL_EDGE, SEAL_STORED_MAX } from "./ess.js";

export const A4_PX = { w: 794, h: 1123 };          // document width/height at 96 dpi
const OUT = { w: 1240, h: 1754 };                    // stored image: A4 at 150 dpi
export const MM = A4_PX.w / 210;                     // screen pixels per millimetre

/** PDF (first page) or image → A4 JPEG data URL */
export async function fileToLetterhead(file) {
  const canvas = document.createElement("canvas");
  canvas.width = OUT.w; canvas.height = OUT.h;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#ffffff"; ctx.fillRect(0, 0, OUT.w, OUT.h);
  if (file.type === "application/pdf" || /\.pdf$/i.test(file.name)) {
    const pdfjs = await import("pdfjs-dist");
    pdfjs.GlobalWorkerOptions.workerSrc = new URL("pdfjs-dist/build/pdf.worker.min.mjs", import.meta.url).toString();
    const doc = await pdfjs.getDocument({ data: new Uint8Array(await file.arrayBuffer()) }).promise;
    const page = await doc.getPage(1);
    const base = page.getViewport({ scale: 1 });
    const viewport = page.getViewport({ scale: OUT.w / base.width });
    const tmp = document.createElement("canvas");
    tmp.width = Math.round(viewport.width); tmp.height = Math.round(viewport.height);
    await page.render({ canvasContext: tmp.getContext("2d"), viewport }).promise;
    ctx.drawImage(tmp, 0, 0, OUT.w, Math.min(OUT.h, tmp.height * (OUT.w / tmp.width)));
    await doc.destroy();
  } else {
    const img = await new Promise((ok, bad) => {
      const i = new Image();
      i.onload = () => ok(i); i.onerror = () => bad(new Error("unsupported image"));
      i.src = URL.createObjectURL(file);
    });
    // fit the width; an image taller than A4 is cut at the bottom
    ctx.drawImage(img, 0, 0, OUT.w, img.height * (OUT.w / img.width));
    URL.revokeObjectURL(img.src);
  }
  return canvas.toDataURL("image/jpeg", 0.85);
}

const cache = new Map();   // "org|branch" → letterhead row | null
export function forgetLetterhead() {
  const org = getOrg();
  for (const k of [...cache.keys()]) if (k === org || k.startsWith(`${org}|`)) cache.delete(k);
}

/**
 * the letterhead a document prints on (null when none), loaded once per session:
 * the branch's own letterhead (branch_letterhead) when the document has a branch that has one,
 * otherwise the company's
 */
export function useLetterhead(branchId) {
  const org = getOrg();
  const key = `${org}|${branchId || ""}`;
  const [lh, setLh] = useState(() => (cache.has(key) ? cache.get(key) : undefined));
  useEffect(() => {
    if (cache.has(key)) { setLh(cache.get(key)); return; }
    let live = true;
    (async () => {
      const own = branchId ? await run(supabase.from("branch_letterhead").select("*").eq("branch_id", branchId).maybeSingle()).catch(() => null) : null;
      return own || await run(supabase.from("org_letterhead").select("*").maybeSingle());
    })()
      .then((row) => { cache.set(key, row || null); if (live) setLh(row || null); })
      .catch(() => { if (live) setLh(null); });
    return () => { live = false; };
  }, [key]);   // eslint-disable-line react-hooks/exhaustive-deps
  return lh;
}

/** style for an .a4 page drawn on the letterhead: background on every page, content inside the margins */
export function letterheadStyle(lh) {
  if (!lh) return undefined;
  const top = Number(lh.top_mm) * MM, bottom = Number(lh.bottom_mm) * MM, side = Number(lh.side_mm) * MM;
  return {
    backgroundImage: `url(${lh.image_data})`, backgroundSize: `${A4_PX.w}px ${A4_PX.h}px`, backgroundRepeat: "repeat-y",
    padding: `${top}px ${side}px ${bottom}px`,
  };
}

/**
 * signature / stamp image (0051, stored like the letterhead: a data URL in the database) → { data, width, height }:
 * resized to SEAL_EDGE px at most; a PNG stays PNG so its transparency is kept, a JPEG stays JPEG.
 * Shrunk further until the stored size fits SEAL_STORED_MAX.
 */
export async function fileToSeal(file) {
  const img = await new Promise((ok, bad) => {
    const i = new Image();
    i.onload = () => ok(i); i.onerror = () => bad(new Error("unsupported image"));
    i.src = URL.createObjectURL(file);
  });
  const png = file.type !== "image/jpeg" && !/\.jpe?g$/i.test(file.name || "");
  let edge = SEAL_EDGE, out = null, size = null;
  try {
    for (let k = 0; k < 6; k += 1) {
      size = sealFitSize(img.naturalWidth, img.naturalHeight, edge);
      const c = document.createElement("canvas");
      c.width = size.w; c.height = size.h;
      const ctx = c.getContext("2d");
      if (!png) { ctx.fillStyle = "#ffffff"; ctx.fillRect(0, 0, size.w, size.h); }
      ctx.drawImage(img, 0, 0, size.w, size.h);
      out = c.toDataURL(png ? "image/png" : "image/jpeg", 0.88);
      if (out.length <= SEAL_STORED_MAX) break;
      edge = Math.round(edge * 0.75);
    }
  } finally {
    URL.revokeObjectURL(img.src);
  }
  if (!out || out.length > SEAL_STORED_MAX) throw new Error("image too large");
  return { data: out, width: size.w, height: size.h };
}

/** any file → data URL (the attested copy of a letter is kept as-is) */
export function fileToDataUrl(file) {
  return new Promise((ok, bad) => {
    const r = new FileReader();
    r.onload = () => ok(String(r.result));
    r.onerror = () => bad(r.error || new Error("cannot read the file"));
    r.readAsDataURL(file);
  });
}
