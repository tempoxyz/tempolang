const nf = new Intl.NumberFormat('en-US')
export const int = (n: number | null | undefined) => (n == null ? '–' : nf.format(Math.round(n)))
export const fixed = (n: number | null | undefined, d = 1) => (n == null ? '–' : n.toLocaleString('en-US', { maximumFractionDigits: d, minimumFractionDigits: d }))
/** Milliseconds, switching to seconds at one second. */
export function ms(v: number | null | undefined): string {
  if (v == null) return '–'
  if (Math.abs(v) >= 1000) return fixed(v / 1000, 1) + ' s'
  if (Math.abs(v) < 1) return int(v * 1000) + ' µs'
  return (Math.abs(v) < 10 ? fixed(v, 1) : int(v)) + ' ms'
}
export const usToMs = (v: number | null | undefined) => (v == null ? '–' : ms(v / 1000))
export function duration(s: number | null | undefined): string {
  if (s == null || !isFinite(s) || s < 0) return '–'
  if (s < 90) return Math.round(s) + ' s'
  if (s < 5400) return Math.round(s / 60) + ' min'
  return fixed(s / 3600, 1) + ' h'
}
export function ago(t: number | null | undefined, now: number): string {
  if (t == null) return 'never'
  const s = Math.max(0, now - t)
  return s < 2 ? 'just now' : duration(s) + ' ago'
}
