// Native shell setup (Capacitor) — loaded by main.jsx only when isNativeApp(); the web build never runs it.
// The app is the same React code as the web portal (#/me/…); this adds the Android back
// button, the status bar and the `gdx-native` class used for safe-area padding (styles.css).
import { App } from "@capacitor/app";
import { StatusBar, Style } from "@capacitor/status-bar";
import { backAction } from "../lib/nativeNav.js";

export async function setupNative() {
  document.documentElement.classList.add("gdx-native");

  App.addListener("backButton", () => {
    const a = backAction(location.hash, Boolean(document.querySelector(".overlay .modal")));
    if (a === "exit") App.exitApp();
    else if (a === "close-modal") window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }));
    else history.back();
  });

  try {
    await StatusBar.setStyle({ style: Style.Dark });
    await StatusBar.setBackgroundColor({ color: "#111111" });
  } catch { /* iOS has no background colour; older WebViews */ }
}
