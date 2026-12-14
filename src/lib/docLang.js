// Document language (لغة المستندات): the company default (organizations.doc_language) and a
// per-document override (doc_language on quotations, invoices, progress billings and retention
// claims; null = the company default). 'ar' Arabic · 'en' English (LTR) · 'bi' bilingual.
import { amountInArabicWords } from "./tafqeet.js";
import { amountInEnglishWords } from "./tafqeetEn.js";

export const DOC_LANGS = ["ar", "en", "bi"];
export const isDocLang = (v) => DOC_LANGS.includes(v);

/** the language a document prints in: its own override, else the company default, else bilingual */
export function resolveDocLang(override, orgDefault) {
  if (isDocLang(override)) return override;
  return isDocLang(orgDefault) ? orgDefault : "bi";
}

export const docDir = (lang) => (lang === "en" ? "ltr" : "rtl");

/** a customer / item / project name: the English one in English when there is one, else the Arabic */
export function localName(rec, lang, ar = "name_ar", en = "name_en") {
  if (!rec) return "";
  return (lang === "en" && rec[en]) || rec[ar] || rec[en] || "";
}

/** plain text in the document language (bilingual → «عربي / English») */
export const docText = (lang) => (ar, en) => (lang === "en" ? en : lang === "ar" ? ar : `${ar} / ${en}`);

/** amount in words in the document language (bilingual prints the Arabic) */
export const amountInWords = (v, lang) => (lang === "en" ? amountInEnglishWords(v) : amountInArabicWords(v));

/** currency after an amount */
export const currencyLabel = (lang, code = "SAR") => (code && code !== "SAR" ? code : lang === "en" ? "SAR" : "ر.س");
