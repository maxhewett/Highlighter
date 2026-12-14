import { useEffect, useState } from 'react';
import { ArrowUpRight, CalendarClock, Check, Link2, RotateCcw, Send, UsersRound } from 'lucide-react';
import { bytes, montageURL, reelURL, request } from './api';
import { CopyLogs } from './Diagnostics';
import type { DiscordDelivery, DiscordSchedule, DiscordSessionWindow, DiscordStatus, DiscordWebhookConnection } from './api';
import './publishing.css';

const stateLabels: Record<DiscordDelivery['state'], string> = {
  queued: 'Queued', sending: 'Sending', posted: 'Posted', failed: 'Failed', uncertain: 'Check Discord',
};
const defaultZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const timeZones = [...new Set([defaultZone, 'UTC', ...(Intl.supportedValuesOf?.('timeZone') ?? [])])];

function profileLabel(url: string) {
  const part = url.split('/').at(-1) || url;
  try { return decodeURIComponent(part); } catch { return part; }
}

function formatTime(value: string, timeZone: string) {
  return new Intl.DateTimeFormat(undefined, {
    weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZone,
  }).format(new Date(value));
}

function formatSession(session: DiscordSessionWindow, timeZone: string) {
  const formatter = new Intl.DateTimeFormat(undefined, {
    month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZone,
  });
  const start = new Date(session.start);
  const end = new Date(session.end);
  return formatter.formatRange?.(start, end) ?? `${formatter.format(start)} – ${formatter.format(end)}`;
}

function deliveryLabel(delivery: DiscordDelivery, status: DiscordStatus) {
  if (status.preparingDelivery === delivery.id) return 'Preparing attachment';
  if (delivery.state !== 'queued') return stateLabels[delivery.state];
  if (delivery.retryAfter) return 'Retry scheduled';
  if (delivery.fallbackLimitMB) return 'Smaller upload queued';
  if (delivery.scheduled && !status.schedule.enabled && !delivery.requestedManually) return 'Paused';
  const build = status.builds?.find(item => item.reelID === delivery.reelID);
  if (build?.state === 'running') return `Building · ${Math.round(build.progress * 100)}%`;
  if (build?.state === 'queued') return 'Build queued';
  return 'Upload queued';
}

export function Publishing({removedReels}: {removedReels: Set<string>}) {
  const [status, setStatus] = useState<DiscordStatus | null>(null);
  const [schedule, setSchedule] = useState<DiscordSchedule | null>(null);
  const [webhook, setWebhook] = useState('');
  const [working, setWorking] = useState(false);
  const [error, setError] = useState('');
  const [refreshError, setRefreshError] = useState('');
  const [notice, setNotice] = useState('');
  const [connection, setConnection] = useState<DiscordWebhookConnection | null>(null);

  useEffect(() => {
    const abort = new AbortController();
    async function refresh() {
      try {
        const update = await request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal);
        if (abort.signal.aborted) return;
        setRefreshError('');
        setStatus(update);
        setSchedule(draft => draft ?? update.schedule);
      } catch (reason) {
        if (!abort.signal.aborted) setRefreshError(String(reason));
      }
    }
    void refresh();
    const poll = window.setInterval(() => void refresh(), 4000);
    return () => { abort.abort(); window.clearInterval(poll); };
  }, []);

  function edit<K extends keyof DiscordSchedule>(field: K, value: DiscordSchedule[K]) {
    setSchedule(draft => draft && { ...draft, [field]: value });
    setNotice('');
  }

  async function save(clearWebhook = false) {
    if (!schedule || !status) return;
    setWorking(true);
    setNotice('');
    setError('');
    setConnection(null);
    try {
      const update = await request<DiscordStatus>('publishing/discord/settings', 'POST', {
        schedule: clearWebhook ? status.schedule : schedule,
        keepRoster: true,
        ...(clearWebhook ? {clearWebhook: true} : webhook.trim() ? {webhook: webhook.trim()} : {}),
      });
      setStatus(update);
      setSchedule(update.schedule);
      setWebhook('');
      setNotice(clearWebhook ? 'Discord webhook removed.' : 'Publishing settings saved.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setWorking(false);
    }
  }

  async function checkWebhook() {
    setWorking(true);
    setError('');
    setConnection(null);
    try {
      setConnection(await request<DiscordWebhookConnection>('publishing/discord/check', 'POST', {webhook: webhook.trim() || undefined}));
    } catch (reason) {
      setError(String(reason));
    } finally {
      setWorking(false);
    }
  }

  async function retry(delivery: DiscordDelivery) {
    setWorking(true);
    setError('');
    setNotice('');
    try {
      const queued = await request<DiscordDelivery>(`publishing/discord/deliveries/${encodeURIComponent(delivery.id)}/retry`, 'POST');
      setStatus(current => current && { ...current, deliveries: current.deliveries.map(item => item.id === queued.id ? queued : item) });
      setNotice('Retry queued.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setWorking(false);
    }
  }

  async function runLatest() {
    setWorking(true);
    setError('');
    setNotice('');
    try {
      const delivery = await request<DiscordDelivery>('publishing/discord/run', 'POST');
      setStatus(current => current && {...current, deliveries: [delivery, ...current.deliveries.filter(item => item.id !== delivery.id)]});
      setNotice(delivery.state === 'queued' ? 'Session queued. Follow the build in Delivery history.' :
        'This session already has a delivery. See Delivery history.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setWorking(false);
    }
  }

  const configured = status?.configured === true;
  const latestSession = status?.latestSession;
  const latestDelivery = status?.deliveries.find(item => item.scheduled && item.day === latestSession?.day);
  const latestBuild = status?.builds?.find(item => item.reelID === latestDelivery?.reelID);
  const latestNeedsBuild = latestBuild?.state === 'failed' || latestBuild?.state === 'cancelled';
  const canRun = !latestDelivery || (
    latestDelivery.state === 'queued' && status?.schedule.enabled === false && latestDelivery.requestedManually !== true
  );
  if (status?.managedByParent) return <section className="publishing-card">
    <h2>Publishing on the parent</h2>
    <p>This child shares finished highlights with its parent for combined Discord reels.</p>
    <a className="secondary-button" href="#settings?section=instances">Manage instance</a>
  </section>;
  return <div className="publishing">
    <div className="publishing-banner">
      <div><h2>Daily reels on Discord</h2><p>Build and post a reel from each recording session.</p></div>
      <div className="publishing-summary">
        <CalendarClock size={19} aria-hidden="true"/>
        <div><span>{configured && status?.nextPost ? 'Next scheduled post' : 'Discord destination'}</span>
          <strong>{configured && status?.nextPost ? formatTime(status.nextPost, status.schedule.timeZone) :
            !status ? 'Checking…' : configured ? 'Automatic posting paused' : 'Connect a channel'}</strong></div>
      </div>
    </div>
    {(error || refreshError) && <div className="error" role="alert">{error || refreshError}</div>}
    {status && <section className="publishing-card publishing-automation" aria-labelledby="automatic-reels">
      <div className="publishing-session">
        <div>
          <h3 id="automatic-reels">Latest session</h3>
          <p>{latestSession ? formatSession(latestSession, status.schedule.timeZone) : 'No completed session'}</p>
        </div>
        <div className="publishing-actions">
          {latestDelivery && <span className={`publish-state ${latestDelivery.state}`}>
            {deliveryLabel(latestDelivery, status)}
          </span>}
          {latestDelivery?.state === 'failed' && configured
            ? <button className="primary-button" type="button" disabled={working} onClick={() => void retry(latestDelivery)}>
                <RotateCcw size={15}/> {latestNeedsBuild ? 'Retry build' : 'Retry upload'}
              </button>
            : configured && latestSession && canRun && <button className="secondary-button" type="button" disabled={working}
                onClick={() => void runLatest()}><Send size={15}/> Build and post latest session</button>}
          {latestDelivery?.messageURL && <a className="secondary-button" href={latestDelivery.messageURL} target="_blank" rel="noreferrer">
            Open in Discord <ArrowUpRight size={14}/></a>}
        </div>
      </div>
      {latestDelivery?.detail && <p className="publishing-session-detail" role="status">{latestDelivery.detail}</p>}
      {latestDelivery?.detail && ['failed', 'uncertain'].includes(latestDelivery.state) &&
        <CopyLogs area="publishing" reference={latestDelivery.id} message={latestDelivery.detail}/>}
      {status.waiting && <p className="publishing-help" role="status">{status.waiting}</p>}
      {status.problem && <p className="error" role="alert">Scheduler · {status.problem}</p>}
      {status.problem && <CopyLogs area="publishing" message={status.problem}/>}
      {status.waiting && <a href="#activity?view=logs">View logs</a>}
    </section>}
    {notice && <p className="publishing-notice" role="status"><Check size={15}/>{notice}</p>}
    {!schedule ? <p role="status">Loading publishing settings…</p> : <form className="publishing-form" onSubmit={event => { event.preventDefault(); void save(); }}>
      <section className="publishing-card" aria-labelledby="discord-destination">
        <h3 id="discord-destination"><Link2 size={18}/> Webhook</h3>
        <label>Discord channel webhook
          <input type="password" autoComplete="off" spellCheck={false} value={webhook} onChange={event => {
            setWebhook(event.target.value);
            setConnection(null);
          }}
            placeholder={configured ? 'Saved · paste to replace' : 'Paste the webhook URL from Discord'}/>
        </label>
        <p className="publishing-help">Create an incoming webhook in your Discord channel’s Integrations settings.</p>
        <label>Discord upload limit
          <input type="number" min={5} max={1000} step={1} required value={schedule.uploadLimitMB ?? 20}
            onChange={event => edit('uploadLimitMB', Number(event.target.value))}/>
        </label>
        <p className="publishing-help">Enter a limit in MB. Highlighter uses the original when it fits and tries a smaller copy if the webhook rejects the size.</p>
        {status?.effectiveUploadLimitMB && <p className="publishing-help">This webhook last accepted a retry at {status.effectiveUploadLimitMB} MB. Change the saved limit to try a different maximum.</p>}
        <button className="secondary-button" type="button" disabled={working || (!configured && !webhook.trim())}
          onClick={() => void checkWebhook()}><Link2 size={15}/> Check webhook</button>
        {connection && <p className="publishing-help connection-result" role="status">Verified{connection.name ? ` · ${connection.name}` : ''}
          {connection.channelURL && <> · <a href={connection.channelURL} target="_blank" rel="noreferrer">Open channel</a></>}</p>}
      </section>
      <section className="publishing-card publishing-schedule" aria-labelledby="discord-schedule">
        <h3 id="discord-schedule"><CalendarClock size={18}/> Schedule</h3>
        <label className="publish-check">
          <input type="checkbox" checked={schedule.enabled} onChange={event => edit('enabled', event.target.checked)}/>
          Automatically build and post
        </label>
        <div className="publishing-fields">
          <label>Send at<input type="time" value={schedule.time} required onChange={event => edit('time', event.target.value)}/></label>
          <label>Time zone<input list="publish-time-zones" value={schedule.timeZone} required onChange={event => edit('timeZone', event.target.value)}/></label>
          <datalist id="publish-time-zones">{timeZones.map(zone => <option key={zone} value={zone}/>)}</datalist>
          <label>Session date<select value={schedule.dateBasis} onChange={event => edit('dateBasis', event.target.value as DiscordSchedule['dateBasis'])}>
            <option value="recorded">Recorded on</option><option value="imported">Imported on</option>
          </select></label>
          <label>Reel length<select value={schedule.maxSeconds} onChange={event => edit('maxSeconds', Number(event.target.value))}>
            <option value={30}>30 seconds</option><option value={45}>45 seconds</option><option value={60}>1 minute</option>
            <option value={90}>90 seconds</option><option value={150}>2 minutes 30 seconds</option>
          </select></label>
        </div>
        <label className="publish-check"><input type="checkbox" checked={schedule.sessionStart !== undefined}
          onChange={event => {
            const enabled = event.target.checked;
            setSchedule(current => current && {...current, sessionStart: enabled ? '21:00' : undefined,
              sessionEnd: enabled ? '02:00' : undefined});
            setNotice('');
          }}/> Use a session window</label>
        {schedule.sessionStart !== undefined && <div className="publishing-fields">
          <label>Session start<input type="time" required value={schedule.sessionStart}
            onChange={event => edit('sessionStart', event.target.value)}/></label>
          <label>Session end<input type="time" required value={schedule.sessionEnd ?? ''}
            onChange={event => edit('sessionEnd', event.target.value)}/></label>
          <p className="publishing-help">Times use the schedule’s time zone. An end time earlier than the start falls on the posting day.</p>
        </div>}
        {status?.nextSession && <p className="publishing-help">Next session · {formatSession(status.nextSession, status.schedule.timeZone)}</p>}
        <p className="publishing-help">Keep Highlighter running at the scheduled time. It can catch up later the same day.</p>
      </section>
      <section className="publishing-card" aria-labelledby="publish-roster">
        <h3 id="publish-roster"><UsersRound size={18}/> Players and club</h3>
        {status && status.schedule.players.length > 0 && <ul className="publishing-roster">{status.schedule.players.map((player, index) => <li key={index}>
          {player.startsWith('https://finals.id/') ? <a href={player} target="_blank" rel="noreferrer">{profileLabel(player)}</a> : <span>{player}</span>}
        </li>)}</ul>}
        {Boolean(status?.schedule.players.length) && <label className="publish-check">
          <input type="checkbox" checked={schedule.savedPlayersOnly !== false} onChange={event => edit('savedPlayersOnly', event.target.checked)}/>
          Only include saved players
        </label>}
        <p className="publishing-help">The player filter uses HUD tags detected in the recordings. Turn it off to include clips without matching tags.</p>
        <div className="publishing-links">
          <a href="#settings?section=integrations">Manage saved players</a>
          {status?.schedule.clubURL && <a href={status.schedule.clubURL} target="_blank" rel="noreferrer">Open linked club <ArrowUpRight size={14}/></a>}
        </div>
      </section>
      <div className="publishing-actions">
        <button className="primary-button" disabled={working} type="submit"><Check size={16}/> Save publishing settings</button>
        {configured && <button className="secondary-button" type="button" disabled={working} onClick={() => void save(true)}>Remove webhook</button>}
      </div>
    </form>}
    <section className="publishing-card publishing-history" aria-labelledby="discord-history">
      <h3 id="discord-history"><Link2 size={18}/> Delivery history</h3>
      {status?.deliveries.length ? <ul>{status.deliveries.map(delivery => {
        const build = status.builds?.find(item => item.reelID === delivery.reelID);
        return <li key={delivery.id} data-state={delivery.state}>
        <div className="publishing-delivery-info">
          <div className="publishing-delivery-heading">
            <strong>{delivery.title ?? `Daily highlights · ${delivery.day}`}</strong>
            <span className={`publish-state ${delivery.state}`}>{deliveryLabel(delivery, status)}</span>
          </div>
          <small>{formatTime(delivery.createdAt, status.schedule.timeZone)} · {delivery.scheduled && !delivery.requestedManually ? 'Automatic' : 'Manual'}
            {delivery.attachmentBytes !== undefined &&
              ` · ${bytes(delivery.attachmentBytes)} ${delivery.attachmentCompressed ? 'Discord copy' : 'original MP4'}`}</small>
          {delivery.detail && <p className="publishing-delivery-detail">{delivery.detail}</p>}
          {delivery.detail && ['failed', 'uncertain'].includes(delivery.state) &&
            <CopyLogs area="publishing" reference={delivery.id} message={delivery.detail}/>}
        </div>
        <div className="publishing-delivery-actions">
        {delivery.kind === 'daily' && (build?.state === 'completed' || delivery.state === 'posted') &&
          <a href={`#daily-reels?reel=${delivery.reelID}`}>View reel</a>}
        {(delivery.state === 'posted' || build?.state === 'completed') && !removedReels.has(delivery.reelID) &&
          <a href={delivery.kind === 'individual' ? reelURL(delivery.reelID, true) : montageURL(delivery.reelID, true)}>Download reel</a>}
        {delivery.messageURL && <a href={delivery.messageURL} target="_blank" rel="noreferrer">Open in Discord <ArrowUpRight size={13}/></a>}
        {delivery.state === 'failed' && configured && <button className="secondary-button" disabled={working} type="button" onClick={() => void retry(delivery)}>
          <RotateCcw size={14}/>
          {build?.state === 'failed' || build?.state === 'cancelled' ? 'Retry build' : 'Retry upload'}
        </button>}
        </div>
      </li>; })}</ul> : <p className="publishing-help">Reels appear here once Highlighter queues a session build or a Discord upload.</p>}
    </section>
  </div>;
}

export function DiscordReelButton({reelID}: {reelID: string}) {
  const [status, setStatus] = useState<DiscordStatus>();
  const [posting, setPosting] = useState(false);
  const [delivery, setDelivery] = useState<DiscordDelivery>();
  const [loadError, setLoadError] = useState('');
  const [error, setError] = useState('');
  const pending = delivery?.state === 'queued' || delivery?.state === 'sending';

  useEffect(() => {
    const abort = new AbortController();
    async function refresh() {
      try {
        const update = await request<DiscordStatus>(`publishing/discord?reelID=${encodeURIComponent(reelID)}`, 'GET', undefined, abort.signal);
        if (abort.signal.aborted) return;
        setStatus(update);
        setLoadError('');
        setDelivery(update.deliveries.find(item => item.reelID === reelID));
      } catch (reason) {
        if (!abort.signal.aborted) setLoadError(String(reason));
      }
    }
    void refresh();
    const poll = pending ? window.setInterval(() => void refresh(), 2500) : undefined;
    return () => { abort.abort(); window.clearInterval(poll); };
  }, [pending, reelID]);

  async function queue() {
    setPosting(true);
    setError('');
    try {
      const path = delivery?.state === 'failed' ? `deliveries/${encodeURIComponent(delivery.id)}/retry` : `reels/${reelID}`;
      setDelivery(await request<DiscordDelivery>(`publishing/discord/${path}`, 'POST'));
    } catch (reason) {
      setError(String(reason));
    } finally {
      setPosting(false);
    }
  }

  if (loadError) return <span className="daily-publish-feedback" role="status">Discord unavailable · {loadError}</span>;
  if (!status) return <small className="daily-publish-feedback" role="status">Checking Discord status…</small>;
  if (status.managedByParent && !delivery?.messageURL) return null;
  if (!status.configured) return <a className="secondary-button" href="#publishing"><Send size={15}/> Set up Discord</a>;
  if (delivery?.messageURL) return <a className="secondary-button" href={delivery.messageURL} target="_blank" rel="noreferrer">
    Open in Discord <ArrowUpRight size={15}/>
  </a>;
  if (delivery?.state === 'uncertain' || delivery?.state === 'posted') {
    return <div className="reel-discord-action">
      <a className="secondary-button" href="#publishing">Discord · {stateLabels[delivery.state]}</a>
      {delivery.detail && <small role="status">{delivery.detail}</small>}
      {delivery.detail && <CopyLogs area="publishing" reference={delivery.id} message={delivery.detail}/>}
    </div>;
  }
  return <div className="reel-discord-action">
    <button type="button" className="secondary-button" disabled={posting || pending} onClick={() => void queue()}>
      <Send size={15}/> {delivery?.state === 'sending' ? 'Uploading to Discord…'
        : status.preparingDelivery === delivery?.id && pending ? 'Preparing attachment…'
        : pending ? 'Queued for Discord' : posting ? 'Queuing…' : delivery?.state === 'failed' ? 'Retry Discord upload' : 'Post to Discord'}
    </button>
    {(delivery?.detail || error) && <small className="daily-publish-feedback" role={delivery?.state === 'failed' || error ? 'alert' : 'status'}>
      {error || delivery?.detail}
    </small>}
    {delivery?.state === 'failed' && <CopyLogs area="publishing" reference={delivery.id} message={delivery.detail}/>}
  </div>;
}
