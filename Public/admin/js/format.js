// Numbers and dates the way the page shows them, in Brazilian Portuguese.

const LOCALE = 'pt-BR';
const MONTHS = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];

export function int(n) {
    return Math.round(n).toLocaleString(LOCALE);
}

/** 12,3% */
export function pct(n) {
    return n.toLocaleString(LOCALE, { minimumFractionDigits: 1, maximumFractionDigits: 1 }) + '%';
}

/** Axis ticks: whole numbers in full under 10 thousand, compact from there. */
export function compact(n) {
    if (Math.abs(n) < 10_000) return n.toLocaleString(LOCALE, { maximumFractionDigits: 1 });
    return n.toLocaleString(LOCALE, { notation: 'compact', maximumFractionDigits: 1 });
}

export function share(count, total) {
    return total > 0 ? (count / total) * 100 : 0;
}

/** "2026-12-08" as a date in this computer's time zone. */
export function parseDay(string) {
    const [y, m, d] = string.split('-').map(Number);
    return new Date(y, m - 1, d);
}

/** "2026-12" as the first day of that month. */
export function parseMonth(string) {
    const [y, m] = string.split('-').map(Number);
    return new Date(y, m - 1, 1);
}

/** A date as "2026-12-08", in this computer's time zone. */
export function dayString(date) {
    const pad = (n) => String(n).padStart(2, '0');
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** 08/12 */
export function dayShort(date) {
    return date.toLocaleDateString(LOCALE, { day: '2-digit', month: '2-digit' });
}

/** terça-feira, 8 de dezembro */
export function dayLong(date) {
    return date.toLocaleDateString(LOCALE, { weekday: 'long', day: 'numeric', month: 'long' });
}

/** dez/26 */
export function monthShort(date) {
    return `${MONTHS[date.getMonth()]}/${String(date.getFullYear()).slice(2)}`;
}

/** dezembro de 2026 */
export function monthLong(date) {
    return date.toLocaleDateString(LOCALE, { month: 'long', year: 'numeric' });
}

/** 14:05 */
export function time(date) {
    return date.toLocaleTimeString(LOCALE, { hour: '2-digit', minute: '2-digit' });
}

export function hour(h) {
    return `${String(h).padStart(2, '0')}h`;
}

export function median(values) {
    const sorted = [...values].sort((a, b) => a - b);
    const n = sorted.length;
    if (n === 0) return 0;
    return n % 2 === 0 ? Math.floor((sorted[n / 2 - 1] + sorted[n / 2]) / 2) : sorted[(n - 1) / 2];
}
