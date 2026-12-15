import { describe, it, expect } from "vitest";
import { publicOrigin } from "../src/lib/publicOrigin.js";

describe("publicOrigin — links that leave the device", () => {
  it("the web app uses its own address", () => {
    expect(publicOrigin({ runtime: {}, env: {}, origin: "https://erp.example.com" })).toBe("https://erp.example.com");
  });
  it("the mobile app (https://localhost, capacitor://localhost) uses the public URL, never localhost", () => {
    for (const origin of ["https://localhost", "capacitor://localhost", "http://localhost:5173"]) {
      expect(publicOrigin({ runtime: {}, env: { VITE_PUBLIC_URL: "https://app.example.com/" }, origin })).toBe("https://app.example.com");
    }
    expect(publicOrigin({ runtime: {}, env: {}, origin: "https://localhost" })).toBe("https://gd-xora.vercel.app");
  });
  it("runtime config (self-hosted) wins over the build-time URL", () => {
    expect(publicOrigin({ runtime: { publicUrl: "https://erp.company.sa" }, env: { VITE_PUBLIC_URL: "https://x.example.com" }, origin: "https://localhost" }))
      .toBe("https://erp.company.sa");
  });
});
