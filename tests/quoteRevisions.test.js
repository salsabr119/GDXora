import { describe, it, expect } from "vitest";
import { numberToEnglishWords as w, amountInEnglishWords } from "../src/lib/tafqeetEn.js";
import { revisionNumber, splitRevision, isLatestRevision, diffLines, diffTotals } from "../src/lib/quoteRevisions.js";
import { resolveDocLang, localName, amountInWords, docDir, docText } from "../src/lib/docLang.js";
import { countFilters, applyFilter } from "../src/lib/filters.js";

describe("English amount in words", () => {
  it.each([
    [0, "zero"], [1, "one"], [11, "eleven"], [20, "twenty"], [21, "twenty-one"], [100, "one hundred"], [115, "one hundred fifteen"],
    [1000, "one thousand"], [1150, "one thousand one hundred fifty"], [12345, "twelve thousand three hundred forty-five"],
    [1000000, "one million"], [2500001, "two million five hundred thousand one"], [1000000000, "one billion"],
  ])("%i → %s", (n, s) => expect(w(n)).toBe(s));

  it("formats SAR with halalas", () => {
    expect(amountInEnglishWords(1150000.5)).toBe("One million one hundred fifty thousand Saudi Riyals and fifty Halalas");
    expect(amountInEnglishWords(1)).toBe("One Saudi Riyal");
    expect(amountInEnglishWords(21.01)).toBe("Twenty-one Saudi Riyals and one Halala");
    expect(amountInEnglishWords(0.25)).toBe("Zero Saudi Riyals and twenty-five Halalas");
    expect(amountInEnglishWords(999999.99)).toBe("Nine hundred ninety-nine thousand nine hundred ninety-nine Saudi Riyals and ninety-nine Halalas");
    expect(amountInEnglishWords(14950)).toBe("Fourteen thousand nine hundred fifty Saudi Riyals");
    expect(amountInEnglishWords(-10.1)).toBe("Ten Saudi Riyals and ten Halalas");      // documents print the magnitude
    expect(amountInEnglishWords(0.005)).toBe("Zero Saudi Riyals and one Halala");      // rounds to the halala
  });
});

describe("revision numbers", () => {
  it("adds a two-digit suffix, more when needed", () => {
    expect(revisionNumber("QUO-00012", 1)).toBe("QUO-00012-R01");
    expect(revisionNumber("QUO-00012", 2)).toBe("QUO-00012-R02");
    expect(revisionNumber("QUO-RYD-00012", 10)).toBe("QUO-RYD-00012-R10");
    expect(revisionNumber("QUO-00012", 120)).toBe("QUO-00012-R120");
    expect(revisionNumber("QUO-00012", 0)).toBe("QUO-00012");
  });
  it("splits a number into base and revision", () => {
    expect(splitRevision("QUO-RYD-00012-R03")).toEqual({ base: "QUO-RYD-00012", revision: 3 });
    expect(splitRevision("QUO-00012")).toEqual({ base: "QUO-00012", revision: 0 });
    expect(splitRevision(revisionNumber("QUO-00001", 7))).toEqual({ base: "QUO-00001", revision: 7 });
  });
  it("superseded is not the latest", () => {
    expect(isLatestRevision({ status: "superseded" })).toBe(false);
    expect(isLatestRevision({ status: "rejected" })).toBe(true);
  });
});

describe("revision diff", () => {
  const before = [
    { item_no: "1", description: "أعمال حفر", unit: "م3", quantity: 100, unit_price: 50, vat_rate: 15 },
    { item_no: "2", description: "خرسانة", unit: "م3", quantity: 20, unit_price: 400, vat_rate: 15 },
    { item_no: "", description: "Site mobilisation", quantity: 1, unit_price: 5000, vat_rate: 15 },
    { item_no: "", description: "Scaffolding", quantity: 1, unit_price: 800, vat_rate: 15 },
  ];
  const after = [
    { item_no: "1", description: "أعمال حفر", unit: "م3", quantity: 120, unit_price: 45, vat_rate: 15 },
    { item_no: "3", description: "عزل مائي", unit: "م2", quantity: 300, unit_price: 25, vat_rate: 15 },
    { item_no: "", description: "  site   MOBILISATION ", quantity: 1, unit_price: 5000, vat_rate: 15 },
    { item_no: "", description: "Scaffolding", quantity: 1, unit_price: 800, vat_rate: 0 },
  ];
  const d = diffLines(before, after);
  it("finds added, removed and changed lines", () => {
    expect(d.added.map((l) => l.item_no)).toEqual(["3"]);
    expect(d.removed.map((l) => l.item_no)).toEqual(["2"]);
    expect(d.changed).toHaveLength(2);
    expect(d.changed[0].fields).toEqual(["quantity", "unit_price"]);
    expect(d.changed[0].delta).toBe(400);                    // 120 × 45 − 100 × 50
    expect(d.changed[1].fields).toEqual(["vat_rate"]);
    expect(d.unchanged).toBe(1);                              // matched by description, whitespace / case ignored
  });
  it("identical revisions have no changes", () => {
    const x = diffLines(before, before.map((l) => ({ ...l, quantity: String(l.quantity) })));
    expect([x.added.length, x.removed.length, x.changed.length, x.unchanged]).toEqual([0, 0, 0, 4]);
  });
  it("pairs repeated descriptions one to one", () => {
    const x = diffLines([{ description: "Labour", quantity: 1, unit_price: 10 }], [{ description: "Labour", quantity: 1, unit_price: 10 }, { description: "Labour", quantity: 2, unit_price: 10 }]);
    expect([x.added.length, x.unchanged]).toEqual([1, 1]);
  });
  it("compares totals", () => {
    expect(diffTotals({ subtotal: 13000, vat_amount: 1950, total: 14950 }, { subtotal: 12900, vat_amount: 1935, total: 14835 }))
      .toEqual({ subtotal: { before: 13000, after: 12900, delta: -100 }, vat_amount: { before: 1950, after: 1935, delta: -15 }, total: { before: 14950, after: 14835, delta: -115 } });
  });
});

describe("document language", () => {
  it("override → company default → bilingual", () => {
    expect(resolveDocLang("en", "ar")).toBe("en");
    expect(resolveDocLang(null, "ar")).toBe("ar");
    expect(resolveDocLang("", undefined)).toBe("bi");
    expect(resolveDocLang("fr", "xx")).toBe("bi");
  });
  it("English names fall back to Arabic", () => {
    expect(localName({ name_ar: "شركة", name_en: "Co" }, "en")).toBe("Co");
    expect(localName({ name_ar: "شركة", name_en: null }, "en")).toBe("شركة");
    expect(localName({ name_ar: "شركة", name_en: "Co" }, "bi")).toBe("شركة");
  });
  it("words, direction and text", () => {
    expect(amountInWords(1, "en")).toBe("One Saudi Riyal");
    expect(amountInWords(1, "bi")).toMatch(/^فقط/);
    expect(docDir("en")).toBe("ltr");
    expect(docDir("bi")).toBe("rtl");
    expect(docText("bi")("الموضوع", "Subject")).toBe("الموضوع / Subject");
  });
});

describe("list scope (latest revision only, «كل المراجعات» chip)", () => {
  const rows = [{ s: "superseded" }, { s: "sent" }, { s: "draft" }];
  const scope = (r) => r.s !== "superseded";
  const filters = [{ key: "sent", test: (r) => r.s === "sent" }, { key: "revisions", unscoped: true, test: () => true }];
  it("counts and shows only rows in scope, except the unscoped chip", () => {
    expect(countFilters(rows, filters, scope)).toEqual({ all: 2, sent: 1, revisions: 3 });
    expect(applyFilter(rows, filters, "", scope)).toHaveLength(2);
    expect(applyFilter(rows, filters, "sent", scope)).toHaveLength(1);
    expect(applyFilter(rows, filters, "revisions", scope)).toHaveLength(3);
  });
  it("without a scope nothing changes", () => {
    expect(countFilters(rows, filters)).toEqual({ all: 3, sent: 1, revisions: 3 });
    expect(applyFilter(rows, filters, "")).toBe(rows);
  });
});
