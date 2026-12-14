import React from "react";
import { createRoot } from "react-dom/client";
import App from "./App.jsx";
// Fonts are self-hosted (same origin) so the PDF renderer can embed them;
// with cross-origin Google Fonts it fell back to a wider system font and labels overlapped.
import "@fontsource/ibm-plex-sans-arabic/arabic-400.css";
import "@fontsource/ibm-plex-sans-arabic/arabic-500.css";
import "@fontsource/ibm-plex-sans-arabic/arabic-600.css";
import "@fontsource/ibm-plex-sans-arabic/arabic-700.css";
import "@fontsource/poppins/latin-400.css";
import "@fontsource/poppins/latin-500.css";
import "@fontsource/poppins/latin-600.css";
import "@fontsource/poppins/latin-700.css";
import "./styles.css";
import { reloadForNewVersion } from "./lib/staleBuild.js";
import { isNativeApp } from "./lib/ess.js";

// a tab opened before the latest deployment: reload instead of failing
window.addEventListener("vite:preloadError", (e) => { if (reloadForNewVersion()) e.preventDefault(); });

// inside the mobile app only: start route, back button, status bar (a separate chunk the web never loads)
if (isNativeApp()) {
  if (!location.hash || location.hash === "#" || location.hash === "#/") location.replace("#/me");   // the employee app opens on the portal
  import("./mobile/native.js").then((m) => m.setupNative()).catch((e) => console.error(e));
}

createRoot(document.getElementById("root")).render(<React.StrictMode><App /></React.StrictMode>);
