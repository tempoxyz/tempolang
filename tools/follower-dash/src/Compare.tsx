import { Button, style } from '@tempoxyz/ds'
import { useMemo, useState } from 'react'
import { ms } from './format'
import type { Bench, Blk } from './stream'

/** Stages of a tempolang block, from the st= field of its blk line (microseconds). */
export const LAYERS = [
  { key: 'checks', label: 'Decode & checks', pick: (s: number[]) => s[0]! + s[1]! + s[2]!, color: 'olive' },
  { key: 'senders', label: 'Senders', pick: (s: number[]) => s[3]!, color: 'purple' },
  { key: 'exec', label: 'Execution', pick: (s: number[]) => s[4]! + s[5]! + s[6]!, color: 'cyan' },
  { key: 'roots', label: 'Receipts & state root', pick: (s: number[]) => s[7]! + s[8]!, color: 'blue' },
  { key: 'commit', label: 'Commit', pick: (s: number[]) => s[9]!, color: 'violet' },
  { key: 'cert', label: 'Certificate check', pick: (s: number[]) => s[10]!, color: 'magenta' },
] as const
type Hue = (typeof LAYERS)[number]['color']

const median = (xs: number[]) => {
  if (!xs.length) return 0
  const a = [...xs].sort((x, y) => x - y)
  return a[Math.floor(a.length / 2)]!
}
const pctl = (xs: number[], p: number) => {
  if (!xs.length) return 0
  const a = [...xs].sort((x, y) => x - y)
  return a[Math.min(a.length - 1, Math.floor(p * a.length))]!
}
const W = 1000
const H = 240

function Swatch(props: { hue: Hue | 'primary'; dashed?: boolean; label: string; value?: string }) {
  return (
    <li {...styles.legendItem()}>
      <span {...(props.hue === 'primary' ? styles.swatchPrimary() : hues[props.hue]())}>
        <svg aria-hidden="true" height="10" viewBox="0 0 16 10" width="16">
          {props.dashed ? <line stroke="currentColor" strokeDasharray="3 3" strokeWidth="2" x1="0" x2="16" y1="5" y2="5" /> : <rect fill="currentColor" height="10" rx="2" width="16" />}
        </svg>
      </span>
      <span>{props.label}</span>
      {props.value && <span {...styles.legendValue()}>{props.value}</span>}
    </li>
  )
}

function Axis(props: { yMax: number; x0: number; x1: number }) {
  return (
    <>
      <span {...styles.axisTop()}>{ms(props.yMax)}</span>
      <span {...styles.axisMid()}>{ms(props.yMax / 2)}</span>
      <span {...styles.axisLeft()}>{props.x0.toLocaleString('en-US')}</span>
      <span {...styles.axisRight()}>{props.x1.toLocaleString('en-US')}</span>
    </>
  )
}

/** Stacked area: where each block's import time goes, x block number, y ms. */
export function StageStack(props: { blks: Blk[] }) {
  const [cert, setCert] = useState(false)
  const [hover, setHover] = useState<number | null>(null)
  const rows = props.blks.filter((b) => b.st && b.st.length >= 11)
  const layers = cert ? LAYERS : LAYERS.filter((l) => l.key !== 'cert')
  const data = useMemo(() => rows.map((b) => ({ n: b.n, v: layers.map((l) => l.pick(b.st!) / 1000) })), [rows, layers])
  if (data.length < 2) return <div {...styles.empty()}>Appears once the follower prints per-block stage times</div>
  const totals = data.map((d) => d.v.reduce((a, b) => a + b, 0))
  const yMax = Math.max(0.5, pctl(totals, 0.98) * 1.15)
  const x0 = data[0]!.n
  const x1 = data[data.length - 1]!.n
  const X = (n: number) => ((n - x0) / Math.max(1, x1 - x0)) * W
  const Y = (v: number) => H - (Math.min(v, yMax) / yMax) * (H - 6)
  const cum = data.map((d) => {
    let acc = 0
    return d.v.map((v) => (acc += v))
  })
  const polys = layers.map((_, li) => {
    const top = data.map((d, i) => X(d.n).toFixed(1) + ',' + Y(cum[i]![li]!).toFixed(1))
    const bot = data.map((d, i) => X(d.n).toFixed(1) + ',' + Y(li ? cum[i]![li - 1]! : 0).toFixed(1)).reverse()
    return top.concat(bot).join(' ')
  })
  const h = hover != null ? data[hover] : null
  const meds = layers.map((_, li) => median(data.map((d) => d.v[li]!)))
  return (
    <div>
      <div {...styles.toolbar()}>
        <ul {...styles.legend()}>
          {layers.map((l, i) => (
            <Swatch hue={l.color} key={l.key} label={l.label} value={ms(h ? h.v[i]! : meds[i]!)} />
          ))}
        </ul>
        <Button onClick={() => setCert(!cert)} size="small" variant="secondary">
          {cert ? 'Hide certificate check' : 'Show certificate check'}
        </Button>
      </div>
      <div {...styles.wrap()} onMouseLeave={() => setHover(null)} onMouseMove={(e) => {
        const r = e.currentTarget.getBoundingClientRect()
        const n = x0 + ((e.clientX - r.left) / r.width) * (x1 - x0)
        let best = 0
        for (let i = 0; i < data.length; i++) if (Math.abs(data[i]!.n - n) < Math.abs(data[best]!.n - n)) best = i
        setHover(best)
      }}>
        <svg aria-label="Per-block import time by stage" preserveAspectRatio="none" role="img" viewBox={'0 0 ' + W + ' ' + H} {...styles.svg()}>
          <line x1="0" x2={W} y1={Y(yMax / 2)} y2={Y(yMax / 2)} {...styles.grid()} />
          {polys.map((p, i) => (
            <g key={layers[i]!.key} {...hues[layers[i]!.color]()}>
              <polygon fill="currentColor" opacity="0.85" points={p} />
            </g>
          ))}
          {h && <line x1={X(h.n)} x2={X(h.n)} y1="0" y2={H} {...styles.cursor()} />}
        </svg>
        <Axis x0={x0} x1={x1} yMax={yMax} />
      </div>
      <p {...styles.caption()}>
        {h ? 'Block ' + h.n.toLocaleString('en-US') + ': ' + ms(h.v.reduce((a, b) => a + b, 0)) + ' total. ' : 'Median of each stage over the last ' + data.length + ' blocks. Hover for one block. '}
        Spikes above the 98th percentile are clipped.
      </p>
    </div>
  )
}

function rollingMedian(xs: number[], k: number) {
  return xs.map((_, i) => median(xs.slice(Math.max(0, i - k + 1), i + 1)))
}

/** Lines: tempolang per block (rolling median) against the benchmark node's 30-second p50, by block number. */
export function CompareLines(props: { blks: Blk[]; bench: Bench[]; pod: string }) {
  const rows = props.blks.filter((b) => b.st && b.st.length >= 11 && b.us != null)
  if (rows.length < 2) return <div {...styles.empty()}>Appears once the follower prints per-block stage times</div>
  const x0 = rows[0]!.n
  const x1 = rows[rows.length - 1]!.n
  const noCert = rows.map((b) => (b.us! - b.st![10]!) / 1000)
  const withCert = rows.map((b) => b.us! / 1000)
  const rmNo = rollingMedian(noCert, 15)
  const rmWith = rollingMedian(withCert, 15)
  const bench = props.bench.filter((b) => b.n >= x0 - 120 && b.n <= x1 + 120)
  const yMax = Math.max(0.5, Math.max(...rmWith, ...bench.map((b) => b.total)) * 1.2)
  const X = (n: number) => Math.max(0, Math.min(W, ((n - x0) / Math.max(1, x1 - x0)) * W))
  const Y = (v: number) => H - (Math.min(v, yMax) / yMax) * (H - 6)
  const line = (ys: number[]) => rows.map((b, i) => X(b.n).toFixed(1) + ',' + Y(ys[i]!).toFixed(1)).join(' ')
  const step: string[] = []
  bench.forEach((b, i) => {
    const nx = i + 1 < bench.length ? bench[i + 1]!.n : x1
    step.push(X(b.n).toFixed(1) + ',' + Y(b.total).toFixed(1), X(nx).toFixed(1) + ',' + Y(b.total).toFixed(1))
  })
  const ours = median(noCert)
  const theirs = median(bench.map((b) => b.total))
  return (
    <div>
      <ul {...styles.legend()}>
        <Swatch hue="primary" label="tempolang import, without certificate check" value={ms(ours)} />
        <Swatch dashed hue="primary" label="tempolang with certificate check" value={ms(median(withCert))} />
        <Swatch hue="magenta" label={props.pod + ' (fastest internal node) new_payload p50'} value={bench.length ? ms(theirs) : '–'} />
      </ul>
      <div {...styles.wrap()}>
        <svg aria-label="tempolang against the fastest internal node" preserveAspectRatio="none" role="img" viewBox={'0 0 ' + W + ' ' + H} {...styles.svg()}>
          <line x1="0" x2={W} y1={Y(yMax / 2)} y2={Y(yMax / 2)} {...styles.grid()} />
          <polyline points={line(noCert)} {...styles.raw()} />
          <polyline points={line(rmWith)} vectorEffect="non-scaling-stroke" {...styles.dashed()} />
          <polyline points={line(rmNo)} vectorEffect="non-scaling-stroke" {...styles.line()} />
          {step.length > 0 && (
            <g {...hues.magenta()}>
              <polyline fill="none" points={step.join(' ')} stroke="currentColor" strokeWidth="2.5" vectorEffect="non-scaling-stroke" />
            </g>
          )}
        </svg>
        <Axis x0={x0} x1={x1} yMax={yMax} />
      </div>
      <p {...styles.caption()}>
        Our lines are 15-block rolling medians over each block's own time (faint line). The benchmark updates every 30 seconds (about 60 blocks), so it steps.
      </p>
    </div>
  )
}

/** Side-by-side stacked bars: median stage times, tempolang against the benchmark. */
export function StageBars(props: { blks: Blk[]; bench: Bench[]; pod: string }) {
  const rows = props.blks.filter((b) => b.st && b.st.length >= 11 && b.us != null)
  const recent = props.bench.slice(-60)
  if (rows.length < 2 || !recent.length) return <div {...styles.empty()}>Waiting for both sides</div>
  const m = (f: (s: number[]) => number) => median(rows.map((b) => f(b.st!) / 1000))
  const t = {
    exec: m((s) => s[4]! + s[5]! + s[6]!),
    root: m((s) => s[7]! + s[8]!),
    other: m((s) => s[0]! + s[1]! + s[2]! + s[3]! + s[9]!),
    cert: m((s) => s[10]!),
  }
  const totalT = median(rows.map((b) => (b.us! - b.st![10]!) / 1000))
  const bx = { exec: median(recent.map((b) => b.exec)), root: median(recent.map((b) => b.root)), total: median(recent.map((b) => b.total)) }
  const b = { ...bx, other: Math.max(0, bx.total - bx.exec - bx.root) }
  const max = Math.max(t.exec + t.root + t.other + t.cert, b.exec + b.root + b.other) * 1.05
  const ratio = b.total / Math.max(1e-6, totalT)
  const Bar = (p: { name: string; segs: { hue: Hue; v: number; label: string }[]; total: number }) => (
    <div {...styles.barRow()}>
      <div {...styles.barHead()}>
        <span {...styles.barName()}>{p.name}</span>
        <span {...styles.legendValue()}>{ms(p.total)}</span>
      </div>
      <div {...styles.barTrack()}>
        {p.segs.map((s) => (
          <div key={s.label} style={{ width: (s.v / max) * 100 + '%' }} title={s.label + ' ' + ms(s.v)} {...hues[s.hue]()}>
            <div {...styles.seg()} />
          </div>
        ))}
      </div>
    </div>
  )
  return (
    <div>
      <p {...styles.verdict()}>
        tempolang is <strong>{ratio >= 1 ? ratio.toFixed(2) + '× faster' : (1 / ratio).toFixed(2) + '× slower'}</strong> per block than {props.pod}, without the certificate check.
      </p>
      <Bar name="tempolang" total={totalT} segs={[{ hue: 'cyan', v: t.exec, label: 'Execution' }, { hue: 'blue', v: t.root, label: 'Receipts & state root' }, { hue: 'violet', v: t.other, label: 'Other' }, { hue: 'magenta', v: t.cert, label: 'Certificate check' }]} />
      <Bar name={props.pod} total={b.total} segs={[{ hue: 'cyan', v: b.exec, label: 'Execution' }, { hue: 'blue', v: b.root, label: 'State root' }, { hue: 'violet', v: b.other, label: 'Other' }]} />
      <ul {...styles.legend()}>
        <Swatch hue="cyan" label="Execution" value={ms(t.exec) + ' vs ' + ms(b.exec)} />
        <Swatch hue="blue" label="State root" value={ms(t.root) + ' vs ' + ms(b.root)} />
        <Swatch hue="violet" label="Other" value={ms(t.other) + ' vs ' + ms(b.other)} />
        <Swatch hue="magenta" label="Certificate check (tempolang only)" value={ms(t.cert)} />
      </ul>
      <p {...styles.caption()}>
        Medians over our last {rows.length} blocks and the benchmark's last {recent.length} samples. The Rust node's execution and state root partly overlap, and it checks certificates in its consensus layer, outside new_payload.
      </p>
    </div>
  )
}

const hues = {
  olive: style({ color: 'accent.olive.background' }),
  purple: style({ color: 'accent.purple.background' }),
  cyan: style({ color: 'accent.cyan.background' }),
  blue: style({ color: 'accent.blue.background' }),
  violet: style({ color: 'accent.violet.background' }),
  magenta: style({ color: 'accent.magenta.background' }),
}

namespace styles {
  export const wrap = style({ height: '240', marginBlockEnd: '8', marginBlockStart: '12', position: 'relative' })
  export const svg = style({ color: 'content.primary', display: 'block', height: '100% !custom', overflow: 'visible', width: '100% !custom' })
  export const grid = style({ stroke: 'currentColor !custom', strokeDasharray: '4 6 !custom', opacity: '0.25 !custom', vectorEffect: 'non-scaling-stroke !custom' })
  export const cursor = style({ stroke: 'currentColor !custom', opacity: '0.5 !custom', vectorEffect: 'non-scaling-stroke !custom' })
  export const line = style({ fill: 'none !custom', stroke: 'currentColor !custom', strokeWidth: '2.5 !custom' })
  export const dashed = style({ fill: 'none !custom', stroke: 'currentColor !custom', strokeDasharray: '5 4 !custom', strokeWidth: '1.5 !custom', opacity: '0.7 !custom' })
  export const raw = style({ fill: 'none !custom', stroke: 'currentColor !custom', strokeWidth: '1 !custom', opacity: '0.18 !custom', vectorEffect: 'non-scaling-stroke !custom' })
  export const axisTop = style({ color: 'content.secondary', insetInlineStart: '0', position: 'absolute', top: '0', typography: 'mono.m1' })
  export const axisMid = style({ color: 'content.secondary', insetInlineStart: '0', position: 'absolute', top: '50% !custom', typography: 'mono.m1' })
  export const axisLeft = style({ color: 'content.secondary', insetInlineStart: '0', position: 'absolute', top: '100% !custom', typography: 'mono.m1' })
  export const axisRight = style({ color: 'content.secondary', insetInlineEnd: '0', position: 'absolute', top: '100% !custom', typography: 'mono.m1' })
  export const toolbar = style({ alignItems: 'flex-start', display: 'flex', flexWrap: 'wrap', gap: '12', justifyContent: 'space-between' })
  export const legend = style({ columnGap: '16', display: 'flex', flexWrap: 'wrap', listStyle: 'none', margin: '0', padding: '0', rowGap: '4' })
  export const legendItem = style({ alignItems: 'center', columnGap: '6', display: 'flex', typography: 'body.b3' })
  export const legendValue = style({ color: 'content.secondary', fontVariantNumeric: 'tabular-nums !custom', typography: 'mono.m1' })
  export const swatchPrimary = style({ color: 'content.primary', display: 'inline-flex' })
  export const caption = style({ color: 'content.secondary', margin: '0', marginBlockStart: '24', typography: 'body.b3' })
  export const verdict = style({ margin: '0', marginBlockEnd: '12', typography: 'body.b2' })
  export const barRow = style({ display: 'flex', flexDirection: 'column', marginBlockEnd: '12', rowGap: '4' })
  export const barHead = style({ display: 'flex', justifyContent: 'space-between', typography: 'body.b3' })
  export const barName = style({ typography: 'body.b3Strong' })
  export const barTrack = style({ backgroundColor: 'background.secondary', borderRadius: '3xs', display: 'flex', height: '24', overflow: 'hidden' })
  export const seg = style({ backgroundColor: 'currentColor !custom', height: '100% !custom' })
  export const empty = style({
    alignItems: 'center', borderColor: 'line.secondary', borderRadius: 'xs', borderStyle: 'dashed', borderWidth: 'regular', color: 'content.secondary',
    display: 'flex', height: '240', justifyContent: 'center', marginBlockStart: '12', padding: '16', textAlign: 'center', typography: 'body.b3',
  })
}
