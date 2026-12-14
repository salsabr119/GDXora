import { describe, it, expect } from "vitest";
import { shareText } from "../src/lib/format.js";

// the text that accompanies a shared invoice PDF (InvoiceView «مشاركة»)
const title = { ar: "فاتورة ضريبية", en: "Tax Invoice" };
const org = { legal_name: null, name_ar: "شركة المثال", name_en: "Example Co" };

describe("shareText()", () => {
  it("Arabic: Arabic title, Arabic name, riyal amount", () => {
    expect(shareText({ title, number: "INV-00007", org, total: 1150, lang: "ar" }))
      .toEqual({ title: "فاتورة ضريبية INV-00007", text: "فاتورة ضريبية INV-00007 — شركة المثال — 1,150.00 ر.س" });
  });
  it("English: English title and trade name, SAR", () => {
    const r = shareText({ title, number: "INV-00007", org, total: 1150, lang: "en" });
    expect(r.title).toBe("Tax Invoice INV-00007");
    expect(r.text).toBe("Tax Invoice INV-00007 — Example Co — 1,150.00 SAR");
  });
  it("the legal name wins in both languages; missing parts are skipped", () => {
    expect(shareText({ title, number: "INV-1", org: { ...org, legal_name: "شركة المثال المحدودة" }, total: 0, lang: "en" }).text)
      .toBe("Tax Invoice INV-1 — شركة المثال المحدودة — 0.00 SAR");
    expect(shareText({ title, number: null, org: null, total: 5, lang: "ar" }).text).toBe("فاتورة ضريبية — 5.00 ر.س");
  });
});
