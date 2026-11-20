import { useEffect, useRef, useState } from 'react'

export type Blk = { n: number; hash: string; txs: number | null; us: number | null; lag: number | null; fin: string | null; state: string | null; link: string | null; st: number[] | null; bad: string[]; t: number }
export type Bench = { t: number; n: number; total: number; exec: number; root: number; pod: string }
export type BenchMeta = { pod: string | null; ns: string | null; picked: number; ranking: { pod: string; ns: string; p50_ms: number }[] }
export type Quant = { p50: number | null; p95: number | null; max: number | null }
export type Status = {
  t: number
  phase: 'live' | 'catching up' | 'starting' | 'down'
  block: number | null
  tip: number | null
  tip_ts: number | null
  rate: number | null
  load: number
  fetch: [number, number] | null
  live_from: number | null
  window: number
  fin_ok: number
  fin_bad: number
  state_ok: number
  bad_blocks: number
  lag: Quant
  us: Quant
  snapshot: Record<string, string | number> | null
  run: Record<string, string> | null
}
export type Summary = Record<string, string | number> & { raw: string; t: number }
export type Log = { line: string; t: number }

export type StreamState = {
  status: Status | null
  blks: Blk[]
  logs: Log[]
  rates: [number, number][]
  summary: Summary | null
  bench: Bench[]
  benchMeta: BenchMeta | null
  connected: boolean
  lastEvent: number | null
}

const MAX_BLKS = 600
const MAX_RATES = 900

export function useFollowerStream(): StreamState {
  const [state, setState] = useState<StreamState>({ status: null, blks: [], logs: [], rates: [], summary: null, bench: [], benchMeta: null, connected: false, lastEvent: null })
  const pending = useRef<Partial<StreamState> & { newBlks: Blk[]; newLogs: Log[] }>({ newBlks: [], newLogs: [] })

  useEffect(() => {
    const es = new EventSource('events')
    const flush = () => {
      const p = pending.current
      if (!p.newBlks.length && !p.newLogs.length && p.status === undefined && p.summary === undefined && p.connected === undefined) return
      pending.current = { newBlks: [], newLogs: [] }
      setState((s) => {
        const next = { ...s, lastEvent: Date.now() / 1000 }
        if (p.status !== undefined && p.status) {
          next.status = p.status
          if (p.status.rate != null) next.rates = [...s.rates, [p.status.t, p.status.rate] as [number, number]].slice(-MAX_RATES)
        }
        if (p.summary !== undefined) next.summary = p.summary
        if (p.connected !== undefined) next.connected = p.connected
        if (p.newBlks.length) next.blks = [...s.blks, ...p.newBlks].slice(-MAX_BLKS)
        if (p.newLogs.length) next.logs = [...s.logs, ...p.newLogs].slice(-40)
        return next
      })
    }
    const timer = setInterval(flush, 250)
    es.addEventListener('open', () => { pending.current.connected = true })
    es.addEventListener('error', () => { pending.current.connected = false })
    es.addEventListener('init', (e) => {
      const d = JSON.parse((e as MessageEvent).data)
      pending.current = { newBlks: [], newLogs: [] }
      setState((s) => ({ ...s, connected: true, status: d.status ?? s.status, blks: d.blks, logs: d.logs, rates: d.rates, summary: d.summary, bench: d.bench ?? [], benchMeta: d.bench_meta ?? null, lastEvent: Date.now() / 1000 }))
    })
    es.addEventListener('bench', (e) => {
      const b = JSON.parse((e as MessageEvent).data)
      setState((s) => ({ ...s, bench: [...s.bench, b].slice(-240) }))
    })
    es.addEventListener('bench_reset', (e) => {
      const d = JSON.parse((e as MessageEvent).data)
      setState((s) => ({ ...s, bench: d.bench, benchMeta: d.meta }))
    })
    es.addEventListener('reset', () => setState((s) => ({ ...s, blks: [], logs: [], summary: null })))
    es.addEventListener('status', (e) => { pending.current.status = JSON.parse((e as MessageEvent).data) })
    es.addEventListener('summary', (e) => { pending.current.summary = JSON.parse((e as MessageEvent).data) })
    es.addEventListener('blk', (e) => { pending.current.newBlks.push(JSON.parse((e as MessageEvent).data)) })
    es.addEventListener('log', (e) => { pending.current.newLogs.push(JSON.parse((e as MessageEvent).data)) })
    return () => { clearInterval(timer); es.close() }
  }, [])

  return state
}
