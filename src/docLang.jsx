// Document language on screen: the labels a printed document uses and the «لغة المستند» picker.
// Rules and helpers: src/lib/docLang.js; storage: 0041_quotation_revisions.sql (set_document_language).
import { useApp } from "./ui.jsx";
import { resolveDocLang } from "./lib/docLang.js";

/**
 * label maker of a document: labelFor(mode)("عربي", "English") →
 *   'bi'    Arabic with the English underneath (the customary Saudi look)
 *   'bi-en' English with the Arabic underneath (an English tax invoice keeps its Arabic — ZATCA)
 *   'ar' / 'en' one language
 */
export function labelFor(mode) {
  return function label(ar, en) {
    if (mode === "ar") return <span className="bi"><span>{ar}</span></span>;
    if (mode === "en") return <span className="bi"><span>{en}</span></span>;
    if (mode === "bi-en") return <span className="bi"><span>{en}</span><small dir="rtl">{ar}</small></span>;
    return <span className="bi"><span>{ar}</span><small dir="ltr">{en}</small></span>;
  };
}

/** the language a document prints in (its override, else the company default) */
export function useDocLang(override) {
  const { org } = useApp();
  return resolveDocLang(override, org?.doc_language);
}

export const docLangOptions = (t) => [
  { id: "ar", label: t("عربي", "Arabic") },
  { id: "en", label: "English" },
  { id: "bi", label: t("ثنائي اللغة (عربي + English)", "Bilingual (Arabic + English)") },
];

/**
 * «لغة المستند» — value: the document's override (null = company default); onChange(lang | null).
 * Without onChange (no permission / read-only) it only states the language.
 */
export function DocLangPicker({ value, onChange, disabled, compact }) {
  const { t, org } = useApp();
  const opts = docLangOptions(t);
  const def = opts.find((o) => o.id === resolveDocLang(null, org?.doc_language))?.label;
  if (!onChange) return <span className="muted" style={{ fontSize: 12 }}>{t("لغة المستند:", "Document language:")} {opts.find((o) => o.id === resolveDocLang(value, org?.doc_language))?.label}</span>;
  return (
    <label className="row no-print" style={{ gap: 6, fontSize: compact ? 12 : 13, fontWeight: 400 }}>
      {!compact && <span className="muted">{t("لغة المستند", "Document language")}</span>}
      <select value={value || ""} disabled={disabled} onChange={(e) => onChange(e.target.value || null)} style={{ width: "auto" }}
              aria-label={t("لغة المستند", "Document language")}>
        <option value="">{t(`افتراضي الشركة (${def})`, `Company default (${def})`)}</option>
        {opts.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
      </select>
    </label>
  );
}
