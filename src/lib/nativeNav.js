// Android back button in the mobile app (pure, tested): close an open dialog, else go back, and on the
// portal home (or the sign-in page) leave the app instead of walking back through old pages.
const ROOTS = new Set(["", "#", "#/", "#/me", "#/me/", "#/login"]);

/** @returns "close-modal" | "exit" | "back" */
export function backAction(hash, modalOpen) {
  if (modalOpen) return "close-modal";
  return ROOTS.has(String(hash || "").split("?")[0]) ? "exit" : "back";
}
