import { Alert, Badge, Button, Grid, Popover, Progress, StatusIndicator, style, Surface, Table } from '@tempoxyz/ds'
import { InfoCircle } from '@tempoxyz/ds/icons'
import { useEffect, useState } from 'react'
import { LineChart } from './Chart'
import { CompareLines, StageBars, StageStack } from './Compare'
import { ago, duration, fixed, int, ms, usToMs } from './format'
import { useFollowerStream, type Blk } from './stream'

const MAINNET_BPS = 2

function Definition(props: { children: string; label: string }) {
  return (
    <Popover.Root>
      <Popover.Trigger aria-label={'About ' + props.label} openOnHover render={<Button shape="icon" size="small" variant="tertiary" />}>
        <InfoCircle />
      </Popover.Trigger>
      <Popover.Popup>
        <Popover.Title>{props.label}</Popover.Title>
        <Popover.Description>{props.children}</Popover.Description>
      </Popover.Popup>
    </Popover.Root>
  )
}

function Metric(props: { info: string; label: string; unit?: string | undefined; value: string; note?: string | undefined }) {
  return (
    <Surface size="medium">
      <dt {...styles.label()}>
        {props.label}
        <Definition label={props.label}>{props.info}</Definition>
      </dt>
      <dd {...styles.value()}>
        {props.value}
        {props.unit && props.value !== '–' && <span {...styles.unit()}> {props.unit}</span>}
      </dd>
      {props.note && <dd {...styles.note()}>{props.note}</dd>}
    </Surface>
  )
}

function useNow() {
  const [now, setNow] = useState(Date.now() / 1000)
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now() / 1000), 1000)
    return () => clearInterval(t)
  }, [])
  return now
}

const phaseLabel = { live: 'Live', 'catching up': 'Catching up', starting: 'Starting', down: 'Down' } as const
const phaseIntent = { live: 'positive', 'catching up': 'warning', starting: 'neutral', down: 'negative' } as const

function certStatus(b: Blk) {
  if (b.fin === 'ok') return { label: 'Verified', status: 'positive' as const }
  if (b.fin === 'bad') return { label: 'Failed', status: 'negative' as const }
  return { label: b.fin ?? 'Pending', status: 'warning' as const }
}

export function App() {
  const s = useFollowerStream()
  const now = useNow()
  const st = s.status
  const phase = st?.phase ?? 'starting'
  const behind = st?.tip != null && st.block != null ? Math.max(0, st.tip - st.block) : null
  const gain = st?.rate != null ? st.rate - MAINNET_BPS : null
  const eta = behind != null && behind > 5 && gain != null && gain > 0 ? behind / gain : null
  const commit = st?.run?.commit?.slice(0, 7) ?? ''
  const snapBlock = st?.snapshot?.block as number | undefined
  const live = phase === 'live'
  const fetch = st?.fetch
  const progress = fetch && st?.block != null && !live ? Math.max(0, Math.min(100, ((st.block - fetch[0]) / Math.max(1, (st.tip ?? fetch[1]) - fetch[0])) * 100)) : live ? 100 : null
  const recent = s.blks.slice(-12).reverse()
  const sum = s.summary
  const pod = s.benchMeta?.pod?.replace(/-0$/, '') ?? 'benchmark'

  return (
    <div {...styles.page()}>
      <header {...styles.run()}>
        <div {...styles.header()}>
          <Badge size="small">Mainnet</Badge>
          <h1 {...styles.title()}>tempolang follower</h1>
          <p {...styles.meta()}>
            dev-georgios ·{' '}
            {commit && (
              <a href={'https://github.com/tempoxyz/tempolang/commit/' + st?.run?.commit} {...styles.commit()}>
                {commit}
              </a>
            )}{' '}
            · snapshot block {int(snapBlock)} from snapshots.tempo.xyz · blocks from rpc.tempo.xyz
          </p>
        </div>
        <div {...styles.statusCol()}>
          <StatusIndicator intent={phaseIntent[phase]} role="status">
            {phaseLabel[phase]}
          </StatusIndicator>
          <span {...styles.meta()}>Updated {ago(s.lastEvent, now)}</span>
        </div>
      </header>

      {!s.connected && s.lastEvent != null && (
        <Alert intent="negative">
          <Alert.Icon />
          <Alert.Content>The stream from dev-georgios dropped. It reconnects on its own; check that tmux session tl-dash is running.</Alert.Content>
        </Alert>
      )}

      <Surface size="medium">
        <div {...styles.label()}>
          Behind mainnet tip
          <Definition label="Behind mainnet tip">Blocks between the newest mainnet block on rpc.tempo.xyz and the last block the follower imported.</Definition>
        </div>
        <p {...styles.hero()}>
          {int(behind)} <span {...styles.unit()}>blocks</span>
        </p>
        {progress != null && (
          <Progress.Root intent={live ? 'positive' : 'neutral'} value={progress}>
            <Progress.Label>{live ? 'Following finalized blocks' : 'Catching up from the snapshot'}</Progress.Label>
            <Progress.Value />
            <Progress.Track>
              <Progress.Indicator />
            </Progress.Track>
          </Progress.Root>
        )}
        <p {...styles.caption()}>
          {live
            ? 'Live since block ' + int(st?.live_from) + '. Each block is imported as soon as its finalization certificate arrives.'
            : eta != null
              ? 'Gaining ' + fixed(gain, 1) + ' blocks/s on a chain that adds about ' + MAINNET_BPS + ' per second. At the tip in about ' + duration(eta) + ' (est.).'
              : 'Waiting for the speed to settle.'}
        </p>
      </Surface>

      <dl {...styles.tiles()}>
        <Metric info="Last block the follower imported, or fed to it during catch-up." label="Follower block" value={int(st?.block)} />
        <Metric info="Newest block on rpc.tempo.xyz, polled every second." label="Mainnet tip" value={int(st?.tip)} />
        <Metric info="Blocks per second the follower advanced over the last 60 seconds. Mainnet adds about 2." label="Speed" unit="blocks/s" value={fixed(st?.rate, 1)} />
        <Metric
          info="Blocks whose finalization certificate (both BLS12-381 threshold signatures from the validator set) verified, out of the last 600 blocks followed live."
          label="Certificates verified"
          note={st && st.window ? (st.fin_bad ? st.fin_bad + ' failed' : 'none failed') : 'Starts once live'}
          value={st && st.window ? int(st.fin_ok) + ' / ' + int(st.window) : '–'}
        />
        <Metric info="Blocks whose computed state root matched the header, out of the last 600 blocks followed live." label="State roots matched" value={st && st.window ? int(st.state_ok) + ' / ' + int(st.window) : '–'} />
        <Metric info="Median time from a block's timestamp to the follower finishing its import, over the last 600 live blocks." label="Lag p50" note={st?.lag.p95 != null ? 'p95 ' + ms(st.lag.p95) + ' · max ' + ms(st.lag.max) : undefined} value={ms(st?.lag.p50)} />
        <Metric info="Median import time per block, including certificate verification, over the last 600 live blocks." label="Import p50" note={st?.us.p95 != null ? 'p95 ' + usToMs(st.us.p95) : undefined} value={usToMs(st?.us.p50)} />
        <Metric info="One-minute load average on dev-georgios. Other jobs share this machine." label="Host load" value={fixed(st?.load, 0)} />
      </dl>

      <Surface render={<section aria-labelledby="vs-title" />} size="medium">
        <Surface.Header>
          <Surface.Title id="vs-title">tempolang vs fastest internal node</Surface.Title>
        </Surface.Header>
        <StageBars bench={s.bench} blks={s.blks} pod={pod} />
      </Surface>

      <Surface render={<section aria-labelledby="cmp-title" />} size="medium">
        <Surface.Header>
          <Surface.Title id="cmp-title">Time per block, by block number</Surface.Title>
        </Surface.Header>
        <CompareLines bench={s.bench} blks={s.blks} pod={pod} />
      </Surface>

      <Surface render={<section aria-labelledby="stack-title" />} size="medium">
        <Surface.Header>
          <Surface.Title id="stack-title">Where tempolang's time goes, per block</Surface.Title>
        </Surface.Header>
        <StageStack blks={s.blks} />
      </Surface>

      <Grid fit="large" gap="16">
        <Surface render={<section aria-labelledby="speed-title" />} size="medium">
          <Surface.Header>
            <Surface.Title id="speed-title">Speed</Surface.Title>
          </Surface.Header>
          <LineChart empty="Collecting samples" format={(v) => fixed(v, 0)} label="Blocks per second over time" points={s.rates.map(([t, r]) => [t, r])} />
          <p {...styles.caption()}>Blocks per second, 60-second window, last 15 minutes</p>
        </Surface>
        <Surface render={<section aria-labelledby="lag-title" />} size="medium">
          <Surface.Header>
            <Surface.Title id="lag-title">Lag behind block time</Surface.Title>
          </Surface.Header>
          <LineChart empty="Appears once the follower is live" format={(v) => ms(v)} label="Lag per block" points={s.blks.map((b) => [b.n, b.lag])} />
          <p {...styles.caption()}>Milliseconds from block timestamp to import, last 300 blocks</p>
        </Surface>
        <Surface render={<section aria-labelledby="import-title" />} size="medium">
          <Surface.Header>
            <Surface.Title id="import-title">Import time</Surface.Title>
          </Surface.Header>
          <LineChart empty="Appears once the follower is live" format={(v) => usToMs(v)} label="Import time per block" points={s.blks.map((b) => [b.n, b.us])} />
          <p {...styles.caption()}>Milliseconds per block including certificate checks, last 300 blocks</p>
        </Surface>
      </Grid>

      <Surface render={<section aria-labelledby="blocks-title" />} size="medium">
        <Surface.Header>
          <Surface.Title id="blocks-title">Latest blocks</Surface.Title>
        </Surface.Header>
        {recent.length ? (
          <div {...styles.scroll()}>
            <Table.Root size="small">
              <Table.Caption>The 12 newest blocks the follower imported</Table.Caption>
              <Table.Head>
                <Table.Row>
                  <Table.HeaderCell>Block</Table.HeaderCell>
                  <Table.HeaderCell>Txs</Table.HeaderCell>
                  <Table.HeaderCell>Import</Table.HeaderCell>
                  <Table.HeaderCell>Lag</Table.HeaderCell>
                  <Table.HeaderCell>Certificate</Table.HeaderCell>
                  <Table.HeaderCell>State</Table.HeaderCell>
                </Table.Row>
              </Table.Head>
              <Table.Body>
                {recent.map((b) => {
                  const c = certStatus(b)
                  return (
                    <Table.Row key={b.n + b.hash}>
                      <Table.Cell numeric>{int(b.n)}</Table.Cell>
                      <Table.Cell numeric>{int(b.txs)}</Table.Cell>
                      <Table.Cell numeric>{usToMs(b.us)}</Table.Cell>
                      <Table.Cell numeric>{ms(b.lag)}</Table.Cell>
                      <Table.Cell status={c.status}>{c.label}</Table.Cell>
                      <Table.Cell status={b.bad.length ? 'negative' : b.state === 'ok' ? 'positive' : 'warning'}>{b.bad.length ? 'Bad: ' + b.bad.join(', ') : b.state === 'ok' ? 'Matched' : b.state ?? '–'}</Table.Cell>
                    </Table.Row>
                  )
                })}
              </Table.Body>
            </Table.Root>
          </div>
        ) : (
          <p {...styles.caption()}>The follower prints one line per block once it reaches the tip. During catch-up it reports a summary every 100,000 blocks.</p>
        )}
      </Surface>

      {sum && (
        <Surface render={<section aria-labelledby="summary-title" />} size="medium">
          <Surface.Header>
            <Surface.Title id="summary-title">Latest summary</Surface.Title>
          </Surface.Header>
          <Table.Root size="small">
            <Table.Caption>Counts over the follower's run, as of {ago(sum.t, now)}</Table.Caption>
            <Table.Body>
              {(
                [
                  ['Blocks', int(Number(sum.blocks))],
                  ['All checks ok', int(Number(sum.all_ok))],
                  ['Blocks per second', fixed(Number(sum.blocks_per_s_x100) / 100, 1)],
                  ['Throughput', fixed(Number(sum.mgas_per_s_x100) / 100, 1) + ' Mgas/s'],
                  ['Import average', usToMs(Number(sum.import_us_avg))],
                  ['Lag average', ms(Number(sum.lag_ms_avg))],
                  ['Certificates ok / bad / n/a', [sum.fin_ok, sum.fin_bad, sum.fin_na].map((v) => int(Number(v ?? 0))).join(' / ')],
                ] as const
              ).map(([k, v]) => (
                <Table.Row key={k}>
                  <Table.Cell>{k}</Table.Cell>
                  <Table.Cell numeric>{v.includes('NaN') ? '–' : v}</Table.Cell>
                </Table.Row>
              ))}
            </Table.Body>
          </Table.Root>
        </Surface>
      )}

      <Surface render={<section aria-labelledby="log-title" />} size="medium">
        <Surface.Header>
          <Surface.Title id="log-title">Follower log</Surface.Title>
        </Surface.Header>
        <pre {...styles.log()}>{s.logs.map((l) => l.line).join('\n') || 'No log lines yet'}</pre>
      </Surface>
    </div>
  )
}

namespace styles {
  export const page = style({
    backgroundColor: 'background.primary',
    boxSizing: 'border-box',
    color: 'content.primary',
    display: 'flex',
    flexDirection: 'column',
    marginInline: 'auto',
    maxWidth: '80rem !custom',
    minHeight: '100vh !custom',
    padding: '16',
    rowGap: '16',
    '@media 640': { padding: '32' },
  })
  export const run = style({ alignItems: 'flex-end', display: 'flex', flexWrap: 'wrap', gap: '16', justifyContent: 'space-between' })
  export const header = style({ alignItems: 'flex-start', display: 'flex', flexDirection: 'column', rowGap: '8' })
  export const statusCol = style({ alignItems: 'flex-end', display: 'flex', flexDirection: 'column', rowGap: '4' })
  export const title = style({ margin: '0', typography: 'heading.h3' })
  export const meta = style({ color: 'content.secondary', margin: '0', typography: 'body.b3' })
  export const commit = style({ color: 'content.primary', typography: 'mono.m1' })
  export const label = style({ alignItems: 'center', color: 'content.secondary', columnGap: '4', display: 'flex', typography: 'body.b3' })
  export const hero = style({ alignItems: 'baseline', columnGap: '8', display: 'flex', fontVariantNumeric: 'tabular-nums !custom', margin: '0', marginBlock: '8', typography: 'value.v3' })
  export const unit = style({ color: 'content.secondary', typography: 'body.b2' })
  export const caption = style({ color: 'content.secondary', margin: '0', marginBlockStart: '12', typography: 'body.b3' })
  export const tiles = style({
    display: 'grid',
    gap: '12',
    gridTemplateColumns: 'repeat(2, minmax(0, 1fr)) !custom',
    margin: '0',
    '@media 768': { gridTemplateColumns: 'repeat(4, minmax(0, 1fr)) !custom' },
  })
  export const value = style({ fontVariantNumeric: 'tabular-nums !custom', margin: '0', marginBlockStart: '4', typography: 'body.b1Strong' })
  export const note = style({ color: 'content.secondary', margin: '0', marginBlockStart: '4', typography: 'body.b3' })
  export const scroll = style({ overflowX: 'auto' })
  export const log = style({ margin: '0', maxHeight: '20rem !custom', overflow: 'auto', typography: 'mono.m1', whiteSpace: 'pre-wrap', wordBreak: 'break-all' })
}
