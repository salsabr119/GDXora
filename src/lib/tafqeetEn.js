// Amount in English words for documents printed in English:
// 1,150,000.50 → «One million one hundred fifty thousand Saudi Riyals and fifty Halalas».
// The Arabic counterpart is tafqeet.js.
const ONES = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
  "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
const TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];
const SCALES = ["", "thousand", "million", "billion", "trillion"];

function below1000(n) {
  const h = Math.floor(n / 100), r = n % 100, parts = [];
  if (h) parts.push(`${ONES[h]} hundred`);
  if (r >= 20) parts.push(r % 10 ? `${TENS[Math.floor(r / 10)]}-${ONES[r % 10]}` : TENS[Math.floor(r / 10)]);
  else if (r) parts.push(ONES[r]);
  return parts.join(" ");
}

/** whole number → lower-case English words (no "and"): 1150 → "one thousand one hundred fifty" */
export function numberToEnglishWords(n) {
  n = Math.floor(Math.abs(Number(n) || 0));
  if (n === 0) return "zero";
  const groups = [];
  for (let i = 0; n > 0; i++, n = Math.floor(n / 1000)) {
    const g = n % 1000;
    if (g) groups.unshift(i ? `${below1000(g)} ${SCALES[i]}` : below1000(g));
  }
  return groups.join(" ");
}

const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);

/** «One million … Saudi Riyals and fifty Halalas» (singular for one) */
export function amountInEnglishWords(amount, { currency = ["Saudi Riyal", "Saudi Riyals"], sub = ["Halala", "Halalas"] } = {}) {
  const v = Math.round(Math.abs(Number(amount) || 0) * 100);
  const whole = Math.floor(v / 100), frac = v % 100;
  let s = `${numberToEnglishWords(whole)} ${whole === 1 ? currency[0] : currency[1]}`;
  if (frac) s += ` and ${numberToEnglishWords(frac)} ${frac === 1 ? sub[0] : sub[1]}`;
  return cap(s);
}
