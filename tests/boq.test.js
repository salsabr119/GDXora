import { describe, it, expect } from "vitest";
import ExcelJS from "exceljs";
import { normCode, validCode, parentCode, codePrefixes, buildTree, visibleRows, defaultExpanded, allGroups, leafOrder, ancestry } from "../src/lib/boqTree.js";
import { headerKey, detectHeader, toNum, boqRowsFromSheet, planBoq, progressFromSheet, progressEntry, readSheetRows, boqWorkbook } from "../src/lib/boqImport.js";
import { parseProjectWorkbook } from "../src/lib/projectImport.js";

const t = (ar) => ar;
const item = (id, parent_id, extra = {}) => ({ id, parent_id, is_group: false, amount: 0, sort: 0, ...extra });

describe("codes", () => {
  it("parent = the prefix up to the last dot", () => {
    expect(parentCode("01.01.22.01.01.00002.0001")).toBe("01.01.22.01.01.00002");
    expect(parentCode("01")).toBeNull();
    expect(codePrefixes("a.b.c")).toEqual(["a.b", "a"]);
    expect(normCode(" ٠١ . ٠٢ ")).toBe("01.02");
    expect(validCode("01.01.0001")).toBe(true);
    for (const bad of ["01..1", ".01", "01.", "0 1"]) expect(validCode(bad)).toBe(false);
  });
});

describe("tree", () => {
  const items = [
    item("g1", null, { is_group: true, wbs_code: "01", description: "أعمال الموقع", sort: 1 }),
    item("g2", "g1", { is_group: true, wbs_code: "01.01", description: "الحفر", sort: 2 }),
    item("a", "g2", { wbs_code: "01.01.0002", description: "حفر صخري", amount: 2000, sort: 4 }),
    item("b", "g2", { wbs_code: "01.01.0001", description: "حفر عادي", amount: 5000, sort: 3, bill_ref: "B1" }),
    item("c", "g1", { wbs_code: "01.02", description: "ردم", amount: 500, sort: 5 }),
    item("g3", null, { is_group: true, wbs_code: "02", description: "عنوان فارغ", sort: 6 }),
    item("d", null, { item_no: "3", description: "بند مسطح", amount: 100, sort: 7 }),
  ];
  const tree = buildTree(items);

  it("orders depth-first by sort and sums headings", () => {
    expect(tree.order.map((x) => x.id)).toEqual(["g1", "g2", "b", "a", "c", "g3", "d"]);
    expect(tree.depth.get("a")).toBe(3);
    expect(tree.totals.get("g2")).toBe(7000);
    expect(tree.totals.get("g1")).toBe(7500);
    expect(tree.totals.get("g3")).toBe(0);
    expect(tree.leaves.get("g1")).toBe(3);
    expect(leafOrder(tree).map((x) => x.id)).toEqual(["b", "a", "c", "d"]);
    expect(ancestry(tree, items[2]).map((x) => x.id)).toEqual(["g1", "g2"]);
  });

  it("shows only open headings' rows", () => {
    const shown = (exp) => visibleRows(tree, exp).map((r) => r.item.id);
    expect(shown(new Set())).toEqual(["g1", "g3", "d"]);
    expect(shown(defaultExpanded(tree, 1))).toEqual(["g1", "g2", "c", "g3", "d"]);
    expect(shown(allGroups(tree))).toEqual(["g1", "g2", "b", "a", "c", "g3", "d"]);
    expect(shown(new Set(["g2"]))).toEqual(["g1", "g3", "d"]);       // a closed parent hides an open child
  });

  it("search shows matches with the headings above them", () => {
    const rows = visibleRows(tree, new Set(), "صخري");
    expect(rows.map((r) => [r.item.id, r.hit])).toEqual([["g1", false], ["g2", false], ["a", true]]);
    expect(visibleRows(tree, new Set(), "b1").map((r) => r.item.id)).toEqual(["g1", "g2", "b"]);     // Bill/Ref
    expect(visibleRows(tree, new Set(), "01.02").map((r) => r.item.id)).toEqual(["g1", "c"]);
  });

  it("handles 5,000 rows in linear time", () => {
    const big = [];
    for (let g = 1; g <= 10; g++) {
      big.push(item(`g${g}`, null, { is_group: true, sort: g * 1e4 }));
      for (let s = 1; s <= 10; s++) {
        big.push(item(`g${g}.${s}`, `g${g}`, { is_group: true, sort: g * 1e4 + s * 100 }));
        for (let i = 1; i <= 49; i++) big.push(item(`g${g}.${s}.${i}`, `g${g}.${s}`, { amount: i, sort: g * 1e4 + s * 100 + i, description: `بند ${i}` }));
      }
    }
    const t0 = performance.now();
    const tr = buildTree(big);
    const all = visibleRows(tr, allGroups(tr));
    const found = visibleRows(tr, new Set(), "بند 49");
    expect(performance.now() - t0).toBeLessThan(500);
    expect(all.length).toBe(5010);
    expect(found.filter((r) => r.hit).length).toBe(100);
    expect(tr.totals.get("g3")).toBe(10 * 1225);
  });
});

describe("Excel rows", () => {
  it("finds the header in Arabic or English and skips the label row under it", () => {
    expect(headerKey("الوصف *")).toBe("description");
    expect(headerKey("Unit Price")).toBe("unit_price");
    expect(headerKey("الكود الهرمي (اختياري)")).toBe("code");
    expect(headerKey("Bill/Ref")).toBe("bill_ref");
    const rows = [["جدول كميات مشروع"], [], ["Code", "Bill/Ref", "Description", "Unit", "Qty", "Rate", "Amount"],
      ["الكود", "المرجع", "الوصف", "الوحدة", "الكمية", "السعر", "الإجمالي"],
      ["01", null, "أعمال", null, null, null, null],
      [" ٠١.٠١ ", "B-1", "حفر", "م3", "١٬٢٠٠", "45", 54000],
      [],
      ["01.02", null, "ردم", "م3", "abc", 10]];
    expect(detectHeader(rows).index).toBe(2);
    const r = boqRowsFromSheet(rows, { t });
    expect(r.rows.map((x) => [x.line, x.code, x.quantity])).toEqual([[5, "01", null], [6, "01.01", 1200], [8, "01.02", null]]);
    expect(r.errors).toEqual([{ line: 8, msg: "«الكمية»: «abc» ليس رقماً" }]);
    expect(toNum("1,250.5")).toBe(1250.5);
    expect(toNum("x")).toBeNaN();
    expect(toNum("")).toBeNull();
  });

  it("no header → one clear error", () => {
    expect(boqRowsFromSheet([["a", "b"]], { t }).errors[0].msg).toContain("لم يُعثر على صف العناوين");
  });
});

describe("planBoq (same rules as import_boq)", () => {
  const row = (line, code, extra = {}) => ({ line, code, bill_ref: null, item_no: null, description: `بند ${code}`, unit: null,
                                            quantity: null, unit_price: null, amount: null, opening_billed_qty: null, ...extra });
  it("derives parents from the nearest code above, headings from their sub-items", () => {
    const p = planBoq([row(2, "01"), row(3, "01.01"), row(4, "01.01.0001", { quantity: 100, unit_price: 50 }),
                       row(5, "01.01.0002", { quantity: 10, unit_price: 200, amount: 2000 }), row(6, "01.02.0001", { quantity: 5, unit_price: 100 }),
                       row(7, "03")], { t });
    expect(p.errors).toEqual([]);
    expect(p.rows.map((r) => [r.code, r.level, r.is_group, r.parent?.code ?? null])).toEqual([
      ["01", 1, true, null], ["01.01", 2, true, "01"], ["01.01.0001", 3, false, "01.01"], ["01.01.0002", 3, false, "01.01"],
      ["01.02.0001", 2, false, "01"], ["03", 1, true, null]]);
    expect(p.rows[0].total).toBe(7500);
    expect(p.summary).toMatchObject({ rows: 6, groups: 3, leaves: 3, levels: 3, total: 7500 });
    expect(p.warnings.map((w) => w.line)).toEqual([7]);              // empty heading
    expect(p.items[2]).toEqual({ line: 4, code: "01.01.0001", bill_ref: null, item_no: null, description: "بند 01.01.0001", unit: null, quantity: 100, unit_price: 50 });
  });

  it("lists every problem on its row", () => {
    const p = planBoq([row(2, "04", { quantity: 1, unit_price: 5 }), row(3, "04.01", { quantity: 1, unit_price: 5 }),
                       row(4, "05", { quantity: 10, unit_price: 3.5, amount: 40 }), row(5, "05", { quantity: 0, unit_price: -1 }),
                       row(6, "x..1", { unit_price: 1, description: "" }), row(7, "06", { quantity: 2, unit_price: 1, opening_billed_qty: 3 })], { t });
    const by = (line) => p.errors.filter((e) => e.line === line).map((e) => e.msg);
    expect(by(2)).toEqual(["البند «04» عنوان له بنود فرعية، فلا يحمل كمية ولا سعراً"]);
    expect(by(4)).toEqual(["الكود «05» مكرر في الملف", "الإجمالي 40 لا يساوي الكمية × السعر (35)"]);
    expect(by(5)).toEqual(["الكود «05» مكرر في الملف", "الكمية يجب أن تكون أكبر من صفر", "سعر الوحدة لا يكون سالباً"]);
    expect(by(6)).toEqual(["الوصف مطلوب", "الكود «x..1» غير صحيح — أجزاء يفصلها نقطة واحدة", "الكمية يجب أن تكون أكبر من صفر"]);
    expect(by(7)).toEqual(["الكمية المفوترة سابقاً (3) أكبر من كمية العقد (2)"]);
  });

  it("amount: tolerance for rate rounding", () => {
    expect(planBoq([row(2, "1", { quantity: 1000, unit_price: 1.23, amount: 1234.5 })], { t }).errors).toEqual([]);   // 4.5 ≤ 5
    expect(planBoq([row(2, "1", { quantity: 1000, unit_price: 1.23, amount: 1236 })], { t }).errors).toHaveLength(1);
  });

  it("add mode uses the project's codes; replace ignores them", () => {
    const existing = [{ id: "h", wbs_code: "01.01", is_group: true, level: 2 }, { id: "l", wbs_code: "01.01.0001", is_group: false, level: 3 }];
    const rows = [row(2, "01.01.0002", { quantity: 1, unit_price: 1 }), row(3, "01.01.0001", { quantity: 1, unit_price: 1 }),
                  row(4, "01.01.0001.1", { quantity: 1, unit_price: 1 })];
    const add = planBoq(rows, { existing, mode: "add", t });
    expect(add.rows[0]).toMatchObject({ level: 3, oldParent: existing[0] });
    expect(add.errors.map((e) => e.msg)).toEqual(["الكود «01.01.0001» موجود مسبقاً في جدول كميات المشروع",
                                                  "البند «01.01.0001» عنوان له بنود فرعية، فلا يحمل كمية ولا سعراً"]);   // both on row 3
    const under = planBoq([row(2, "01.01.0001.1", { quantity: 1, unit_price: 1 })], { existing, mode: "add", t });
    expect(under.errors).toEqual([{ line: 2, msg: "البند الأعلى منه في المشروع بند مسعّر وليس عنواناً" }]);
    expect(planBoq(rows, { existing, mode: "replace", t }).errors.map((e) => e.line)).toEqual([3]);   // 01.01.0001 priced and has a sub-item
  });
});

describe("progress", () => {
  const leaves = [{ id: "i1", wbs_code: "01.01.0001", item_no: "01.01.0001", quantity: 100, description: "حفر" },
                  { id: "i2", wbs_code: null, item_no: "7", quantity: 10, description: "ردم" }];
  it("one entry: quantity or %, within the contract quantity", () => {
    expect(progressEntry(leaves[0], 40, null, t)).toEqual({ entry: { boq_item_id: "i1", cumulative_qty: 40 } });
    expect(progressEntry(leaves[0], null, 50, t)).toEqual({ entry: { boq_item_id: "i1", pct: 50 } });
    expect(progressEntry(leaves[0], 101, null, t).error).toContain("أكبر من كمية العقد");
    expect(progressEntry(leaves[0], null, 120, t).error).toContain("بين 0 و 100");
    expect(progressEntry(leaves[0], -1, null, t).error).toContain("سالبة");
  });
  it("sheet rows matched by id, code or item number", () => {
    const rows = [["id", "الكود", "الوصف", "الكمية التراكمية الجديدة", "نسبة الإنجاز % الجديدة", "ملاحظة"],
      ["i1", "01.01.0001", "حفر", 40, null, "محضر 3"], [null, "7", "ردم", null, "50"], [null, "99", "غير موجود", 1], [null, "7", "مكرر", 2], ["i1", null, null, null, null]];
    const r = progressFromSheet(rows, leaves, { t });
    expect(r.entries).toEqual([{ boq_item_id: "i1", cumulative_qty: 40, note: "محضر 3", line: 2 }, { boq_item_id: "i2", pct: 50, note: undefined, line: 3 }]);
    expect(r.errors.map((e) => e.line)).toEqual([4, 5]);
  });
});

describe("workbooks", () => {
  it("export keeps the hierarchy and reads back to the same tree", async () => {
    const items = [
      { id: "g", parent_id: null, is_group: true, wbs_code: "01", description: "أعمال", sort: 1 },
      { id: "a", parent_id: "g", is_group: false, wbs_code: "01.0001", bill_ref: "B1", description: "حفر", unit: "م3", quantity: 10, unit_price: 5, amount: 50, sort: 2 },
      { id: "b", parent_id: "g", is_group: false, wbs_code: "01.0002", description: "ردم", unit: "م3", quantity: 2.5, unit_price: 4, amount: 10, sort: 3 }];
    const tree = buildTree(items);
    const wb = await boqWorkbook(tree.order, tree.depth, tree.totals, { t, title: "BOQ" });
    const ws = wb.worksheets[0];
    expect(ws.getRow(3).font?.bold).toBe(true);
    expect(ws.getRow(4).outlineLevel).toBe(1);
    expect(ws.getCell(4, 3).alignment.indent).toBe(1);
    expect(ws.getCell(3, 7).value).toBe(60);
    const { rows } = await readSheetRows(await wb.xlsx.writeBuffer());
    const p = planBoq(boqRowsFromSheet(rows, { t }).rows, { t });
    expect(p.errors).toEqual([]);
    expect(p.rows.map((r) => [r.code, r.level, r.is_group, r.bill_ref])).toEqual([["01", 1, true, null], ["01.0001", 2, false, "B1"], ["01.0002", 2, false, null]]);
  });

  it("the BOQ template's example rows must be removed", async () => {
    const wb = await boqWorkbook([], null, null, { t, examples: true });
    const { rows } = await readSheetRows(await wb.xlsx.writeBuffer());
    expect(boqRowsFromSheet(rows, { t }).errors.map((e) => e.line)).toEqual([2, 3, 4, 5]);
  });

  it("the project template takes hierarchy codes in column H and Bill/Ref in I", async () => {
    const wb = new ExcelJS.Workbook();
    await wb.xlsx.readFile("public/templates/project-import.xlsx");
    const ps = wb.getWorksheet("المشروع"), bs = wb.getWorksheet("جدول الكميات");
    expect(bs.getCell(1, 8).value).toContain("الكود الهرمي");
    expect(bs.getCell(1, 9).value).toBe("Bill/Ref");
    ps.eachRow((row) => { const k = row.getCell(5).value; if (k === "name_ar") row.getCell(3).value = "برج"; if (k === "customer") row.getCell(3).value = "شركة العميل"; if (k === "contract_value") row.getCell(3).value = 600; });
    for (let r = 3; r <= 5; r++) for (let c = 1; c <= 9; c++) bs.getCell(r, c).value = null;
    bs.getRow(3).values = [null, "أعمال الموقع", null, null, null, null, null, "01", "BILL-1"];
    bs.getRow(4).values = ["1", "حفر", "م3", 10, 50, null, null, "01.01"];
    bs.getRow(5).values = ["2", "ردم", "م3", 1, 100, null, null, "01.02", "B/2"];
    const r = await parseProjectWorkbook(await wb.xlsx.writeBuffer(), { customers: [{ id: "c1", name_ar: "شركة العميل", label: "شركة العميل" }], t });
    expect(r.errors).toEqual([]);
    expect(r.payload.boq).toEqual([
      { description: "أعمال الموقع", code: "01", bill_ref: "BILL-1" },
      { item_no: "1", description: "حفر", unit: "م3", quantity: 10, unit_price: 50, code: "01.01" },
      { item_no: "2", description: "ردم", unit: "م3", quantity: 1, unit_price: 100, code: "01.02", bill_ref: "B/2" }]);
    expect(r.summary).toMatchObject({ items: 2, headings: 1, total: 600 });
  });
});
