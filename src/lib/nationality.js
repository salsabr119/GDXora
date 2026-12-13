// Nationality: stored as an ISO-3166 alpha-2 code (what GOSI / Mudad / WPS files expect),
// shown under «الجنسية» as the nationality (demonym) in the UI language: سعودي، مصري، هندي… / Saudi, Egyptian, Indian…

// code: [nationality ar, nationality en, country ar, country en]
export const NATIONALITIES = {
  SA: ["سعودي", "Saudi", "السعودية", "Saudi Arabia"],
  EG: ["مصري", "Egyptian", "مصر", "Egypt"],
  IN: ["هندي", "Indian", "الهند", "India"],
  PK: ["باكستاني", "Pakistani", "باكستان", "Pakistan"],
  BD: ["بنغلاديشي", "Bangladeshi", "بنغلاديش", "Bangladesh"],
  PH: ["فلبيني", "Filipino", "الفلبين", "Philippines"],
  NP: ["نيبالي", "Nepali", "نيبال", "Nepal"],
  LK: ["سريلانكي", "Sri Lankan", "سريلانكا", "Sri Lanka"],
  YE: ["يمني", "Yemeni", "اليمن", "Yemen"],
  SD: ["سوداني", "Sudanese", "السودان", "Sudan"],
  JO: ["أردني", "Jordanian", "الأردن", "Jordan"],
  SY: ["سوري", "Syrian", "سوريا", "Syria"],
  LB: ["لبناني", "Lebanese", "لبنان", "Lebanon"],
  PS: ["فلسطيني", "Palestinian", "فلسطين", "Palestine"],
  ID: ["إندونيسي", "Indonesian", "إندونيسيا", "Indonesia"],
  ET: ["إثيوبي", "Ethiopian", "إثيوبيا", "Ethiopia"],
  KE: ["كيني", "Kenyan", "كينيا", "Kenya"],
  UG: ["أوغندي", "Ugandan", "أوغندا", "Uganda"],
  TR: ["تركي", "Turkish", "تركيا", "Türkiye"],
  GB: ["بريطاني", "British", "المملكة المتحدة", "United Kingdom"],
  US: ["أمريكي", "American", "الولايات المتحدة", "United States"],
  IQ: ["عراقي", "Iraqi", "العراق", "Iraq"],
  MA: ["مغربي", "Moroccan", "المغرب", "Morocco"],
  TN: ["تونسي", "Tunisian", "تونس", "Tunisia"],
  DZ: ["جزائري", "Algerian", "الجزائر", "Algeria"],
  AE: ["إماراتي", "Emirati", "الإمارات", "United Arab Emirates"],
  KW: ["كويتي", "Kuwaiti", "الكويت", "Kuwait"],
  BH: ["بحريني", "Bahraini", "البحرين", "Bahrain"],
  QA: ["قطري", "Qatari", "قطر", "Qatar"],
  OM: ["عُماني", "Omani", "عُمان", "Oman"],
  AF: ["أفغاني", "Afghan", "أفغانستان", "Afghanistan"],
  MM: ["ميانماري", "Burmese", "ميانمار", "Myanmar"],
  NG: ["نيجيري", "Nigerian", "نيجيريا", "Nigeria"],
  ER: ["إريتري", "Eritrean", "إريتريا", "Eritrea"],
  SO: ["صومالي", "Somali", "الصومال", "Somalia"],
};

const entry = (code) => NATIONALITIES[String(code ?? "").trim().toUpperCase()];

/** «مصري» / "Egyptian" for "EG"; unknown codes (or free text) come back unchanged, empty → "—" */
export function nationalityName(code, lang = "ar") {
  if (code === null || code === undefined || code === "") return "—";
  const n = entry(code);
  return n ? n[lang === "en" ? 1 : 0] : String(code);
}

/** the country itself («مصر» / "Egypt") */
export function countryName(code, lang = "ar") {
  if (code === null || code === undefined || code === "") return "—";
  const n = entry(code);
  return n ? n[lang === "en" ? 3 : 2] : String(code);
}

/** [{ id: "EG", label: "مصري (EG)" }, …], Saudi first, then by name — the datalist of the nationality code field */
export function nationalityOptions(lang = "ar") {
  return Object.entries(NATIONALITIES).map(([id, n]) => ({ id, name: n[lang === "en" ? 1 : 0] }))
    .sort((a, b) => (a.id === "SA" ? -1 : b.id === "SA" ? 1 : a.name.localeCompare(b.name, lang)))
    .map(({ id, name }) => ({ id, label: `${name} (${id})` }));
}
