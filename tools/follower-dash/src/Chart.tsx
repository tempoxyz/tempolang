import { style } from '@tempoxyz/ds'

/** A line plot over a fixed-height area; the library has no chart component (see Dashboards: Chart Containers). */
export function LineChart(props: { points: [number, number | null][]; label: string; format: (v: number) => string; empty: string }) {
  const pts = props.points.filter((p): p is [number, number] => p[1] != null && isFinite(p[1]))
  if (pts.length < 2) return <div {...styles.empty()}>{props.empty}</div>
  const xs = pts.map((p) => p[0])
  const ys = pts.map((p) => p[1])
  const x0 = Math.min(...xs), x1 = Math.max(...xs)
  const yMax = Math.max(...ys) * 1.1 || 1
  const W = 1000, H = 200
  const X = (x: number) => (x1 === x0 ? 0 : ((x - x0) / (x1 - x0)) * W)
  const Y = (y: number) => H - (y / yMax) * (H - 8)
  const line = pts.map((p) => X(p[0]).toFixed(1) + ',' + Y(p[1]).toFixed(1)).join(' ')
  const lo = Math.min(...ys), hi = Math.max(...ys)
  return (
    <div {...styles.wrap()}>
      <svg aria-label={props.label + ', between ' + props.format(lo) + ' and ' + props.format(hi)} preserveAspectRatio="none" role="img" viewBox={'0 0 ' + W + ' ' + H} {...styles.svg()}>
        <line x1="0" x2={W} y1={Y(yMax / 1.1 / 2)} y2={Y(yMax / 1.1 / 2)} {...styles.grid()} />
        <polygon points={'0,' + H + ' ' + line + ' ' + W + ',' + H} {...styles.area()} />
        <polyline points={line} vectorEffect="non-scaling-stroke" {...styles.line()} />
      </svg>
      <span {...styles.axisTop()}>{props.format(yMax / 1.1)}</span>
      <span {...styles.axisMid()}>{props.format(yMax / 1.1 / 2)}</span>
    </div>
  )
}

namespace styles {
  export const wrap = style({ height: '200', marginBlockEnd: '12', position: 'relative' })
  export const svg = style({ color: 'content.primary', display: 'block', height: '100% !custom', overflow: 'visible', width: '100% !custom' })
  export const line = style({ fill: 'none !custom', stroke: 'currentColor !custom', strokeWidth: '2 !custom' })
  export const area = style({ fill: 'currentColor !custom', opacity: '0.08 !custom' })
  export const grid = style({ stroke: 'currentColor !custom', strokeDasharray: '4 6 !custom', opacity: '0.25 !custom', vectorEffect: 'non-scaling-stroke !custom' })
  export const axisTop = style({ color: 'content.secondary', insetInlineStart: '0', position: 'absolute', top: '0', typography: 'mono.m1' })
  export const axisMid = style({ color: 'content.secondary', insetInlineStart: '0', position: 'absolute', top: '50% !custom', typography: 'mono.m1' })
  export const empty = style({
    alignItems: 'center',
    borderColor: 'line.secondary',
    borderRadius: 'xs',
    borderStyle: 'dashed',
    borderWidth: 'regular',
    color: 'content.secondary',
    display: 'flex',
    height: '200',
    justifyContent: 'center',
    marginBlockEnd: '12',
    padding: '16',
    textAlign: 'center',
    typography: 'body.b3',
  })
}
