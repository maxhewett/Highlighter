import { useEffect, useState } from 'react';
import { ArrowUpRight, CalendarClock, Check, Link2, Send, UsersRound } from 'lucide-react';
import { bytes, montageURL, reelURL, request } from './api';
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
  return formatter.formatRange(new Date(session.start), new Date(session.end));
}

export function Publishing({removedReels}: {removedReels: Set<string>}) {
  const [status, setStatus] = useState<DiscordStatus | null>(null);
  const [schedule, setSchedule] = useState<DiscordSchedule | null>(null);
  const [webhook, setWebhook] = useState('');
  const [working, setWorking] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [connection, setConnection] = useState<DiscordWebhookConnection | null>(null);

  useEffect(() => {
    const abort = new AbortController();
    async function refresh() {
      try {
        const update = await request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal);
        setStatus(update);
        setSchedule(draft => draft ?? update.schedule);
      } catch (reason) {
        if (!abort.signal.aborted) setError(String(reason));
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
    try {
      const queued = await request<DiscordDelivery>(`publishing/discord/deliveries/${encodeURIComponent(delivery.id)}/retry`, 'POST');
      setStatus(current => current && { ...current, deliveries: current.deliveries.map(item => item.id === queued.id ? queued : item) });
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
      setStatus(await request<DiscordStatus>('publishing/discord'));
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
  const canRun = !latestDelivery || (
    latestDelivery.state === 'queued' && status?.schedule.enabled === false && latestDelivery.requestedManually !== true
  );
  return <div className="publishing">
    <div className="publishing-banner">
      <div><Send size={24}/><h2>Discord publishing</h2><p>Highlighter builds daily reels from analyzed recordings and posts them to your channel.</p></div>
      <div className="publishing-summary">
        <strong>{status?.nextPost ? 'Next scheduled run' : configured ? 'Webhook connected' : 'Connect a channel'}</strong>
        <span>{status?.nextPost ? `${formatTime(status.nextPost, status.schedule.timeZone)} · ${status.schedule.timeZone}` :
          configured ? 'Automatic posting is paused' : 'Automatic posting is off'}</span>
      </div>
    </div>
    {error && <div className="error" role="alert">{error}</div>}
    {status && <section className="publishing-card publishing-automation" aria-labelledby="automatic-reels">
      <h3 id="automatic-reels"><CalendarClock size={18}/> Automatic reels</h3>
      {status.nextSession && <p>Next scheduled session · {formatSession(status.nextSession, status.schedule.timeZone)}</p>}
      {latestSession && <p>Latest completed session · {formatSession(latestSession, status.schedule.timeZone)}</p>}
      {status.waiting && <p className="publishing-help" role="status">{status.waiting}</p>}
      <div className="publishing-actions">
        <button className="secondary-button" type="button" disabled={working || !configured || !latestSession || !canRun}
          onClick={() => void runLatest()}><Send size={15}/> Build and post latest session</button>
        <small>Uses the saved session settings and sends to the saved webhook.</small>
      </div>
      {notice && <p role="status">{notice}</p>}
    </section>}
    {!schedule ? <p role="status">Loading publishing settings…</p> : <form className="publishing-form" onSubmit={event => { event.preventDefault(); void save(); }}>
      <section className="publishing-card" aria-labelledby="discord-schedule">
        <h3 id="discord-schedule"><CalendarClock size={18}/> Destination and schedule</h3>
        <label>Discord channel webhook
          <input type="password" autoComplete="off" spellCheck={false} value={webhook} onChange={event => {
            setWebhook(event.target.value);
            setConnection(null);
          }}
            placeholder={configured ? 'Saved · paste to replace' : 'Paste the webhook URL from Discord'}/>
        </label>
        <p className="publishing-help">Create an incoming webhook in your Discord channel’s Integrations settings.</p>
        <label>Discord upload limit
          <select value={schedule.uploadLimitMB ?? 20} onChange={event => edit('uploadLimitMB', Number(event.target.value))}>
            <option value={10}>10 MB</option><option value={20}>20 MB (default)</option>
            <option value={50}>50 MB</option><option value={100}>100 MB</option>
          </select>
        </label>
        <p className="publishing-help">Use a higher limit if your channel supports it. Highlighter sends the original MP4 when it fits.</p>
        <button className="secondary-button" type="button" disabled={working || (!configured && !webhook.trim())}
          onClick={() => void checkWebhook()}><Link2 size={15}/> Check webhook</button>
        {connection && <p className="publishing-help connection-result" role="status">Verified{connection.name ? ` · ${connection.name}` : ''}
          {connection.channelURL && <> · <a href={connection.channelURL} target="_blank" rel="noreferrer">Open channel</a></>}</p>}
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
        <p className="publishing-help">Save to start with the next scheduled run. Keep Highlighter running so it can build and post. It can catch up later on the same posting day.</p>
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
          <a href="#settings">Manage saved players</a>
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
        const label = delivery.state === 'queued' && build?.state === 'running' ? `Building · ${Math.round(build.progress * 100)}%`
          : delivery.state === 'queued' && build?.state === 'queued' ? 'Build queued'
          : delivery.state === 'queued' && delivery.scheduled && !status.schedule.enabled && !delivery.requestedManually ? 'Paused'
          : delivery.state === 'queued' && build?.state === 'completed' ? 'Upload queued' : stateLabels[delivery.state];
        return <li key={delivery.id}>
        <div><strong>{delivery.title ?? `Daily highlights · ${delivery.day}`}</strong>
          <small>{delivery.detail ?? (delivery.scheduled && !delivery.requestedManually ? 'Automatic daily reel' : 'Requested from Highlighter')}</small>
          {delivery.state === 'posted' && delivery.attachmentBytes !== undefined &&
            <small>{delivery.attachmentCompressed ? 'Compressed Discord copy' : 'Original MP4'} · {bytes(delivery.attachmentBytes)}</small>}
        </div>
        <span className={`publish-state ${delivery.state}`}>{label}</span>
        {delivery.state === 'posted' && !removedReels.has(delivery.reelID) &&
          <a href={delivery.kind === 'individual' ? reelURL(delivery.reelID, true) : montageURL(delivery.reelID, true)}>Download reel</a>}
        {delivery.messageURL && <a href={delivery.messageURL} target="_blank" rel="noreferrer">Open in Discord <ArrowUpRight size={13}/></a>}
        {delivery.state === 'failed' && <button className="secondary-button" disabled={working} type="button" onClick={() => void retry(delivery)}>
          {build?.state === 'failed' || build?.state === 'cancelled' ? 'Retry build' : 'Retry upload'}
        </button>}
      </li>; })}</ul> : <p className="publishing-help">Reels appear here once Highlighter queues a session build or a Discord upload.</p>}
    </section>
  </div>;
}

export function DiscordReelButton({reelID}: {reelID: string}) {
  const [available, setAvailable] = useState(false);
  const [posting, setPosting] = useState(false);
  const [delivery, setDelivery] = useState<DiscordDelivery | undefined>();
  const [error, setError] = useState('');
  const pending = delivery?.state === 'queued' || delivery?.state === 'sending';

  useEffect(() => {
    const abort = new AbortController();
    async function refresh() {
      try {
        const status = await request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal);
        if (abort.signal.aborted) return;
        setAvailable(status.configured);
        const latest = status.deliveries.find(item => item.reelID === reelID);
        if (latest) setDelivery(latest);
      } catch {
        // The access-code-free phone UI has playback access. Publishing requires management access.
      }
    }
    void refresh();
    const poll = pending ? window.setInterval(() => void refresh(), 3500) : undefined;
    return () => { abort.abort(); window.clearInterval(poll); };
  }, [pending, reelID]);

  async function queue() {
    setPosting(true);
    setError('');
    try {
      setDelivery(await request<DiscordDelivery>(`publishing/discord/reels/${reelID}`, 'POST'));
    } catch (reason) {
      setError(String(reason));
    } finally {
      setPosting(false);
    }
  }

  if (!available) return null;
  if (delivery?.messageURL) return <a className="secondary-button" href={delivery.messageURL} target="_blank" rel="noreferrer">
    Open in Discord <ArrowUpRight size={15}/>
  </a>;
  if (delivery?.state === 'failed' || delivery?.state === 'uncertain' || delivery?.state === 'posted') {
    return <a className="secondary-button" href="#publishing">Discord delivery · {stateLabels[delivery.state]}</a>;
  }
  return <>
    <button type="button" className="secondary-button" disabled={posting || pending} onClick={() => void queue()}>
      <Send size={15}/> {pending ? 'Queued for Discord' : posting ? 'Queuing…' : 'Post to Discord'}
    </button>
    {error && <span className="media-error" role="alert">{error}</span>}
  </>;
}
