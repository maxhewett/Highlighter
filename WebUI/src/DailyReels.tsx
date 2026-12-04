import { ReelProcessing } from './ReelProcessing';
import { useEffect, useState } from 'react';
import { VideoPlayer } from './VideoPlayer';
import { Download, Film, LoaderCircle, Send } from 'lucide-react';
import { bytes, cueNames, duration, montageURL, request } from './api';
import type { DailyMontageRequest, DiscordDelivery, DiscordStatus, Job, MontageReport, Recording } from './api';
import './highlights.css';

const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const dateFormatter = new Intl.DateTimeFormat('en-CA', {
  calendar: 'gregory', numberingSystem: 'latn', timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
});
const transitionNames: Record<DailyMontageRequest['transition'], string> = {
  stinger: 'Branded stinger', crossfade: 'Crossfade', slide: 'Slide', cut: 'Hard cut',
};
function dayKey(date: Date) {
  const parts = dateFormatter.formatToParts(date);
  return ['year', 'month', 'day'].map(type => parts.find(part => part.type === type)?.value).join('-');
}

export function DailyReels({ recordings, jobs, refresh }: {
  recordings: Recording[];
  jobs: Job[];
  refresh: () => Promise<void>;
}) {
  const [dateBasisOverride, setDateBasis] = useState<DailyMontageRequest['dateBasis']>();
  const dailyHistory = jobs.filter(job => job.type === 'dailyMontage' && job.state === 'completed' &&
    job.montageRequest?.timeZone === timeZone);
  const dateBasis = dateBasisOverride ?? dailyHistory[0]?.montageRequest?.dateBasis ?? 'recorded';
  const recentDay = dailyHistory.find(job => job.montageRequest?.dateBasis === dateBasis)?.montageRequest?.day;
  const [chosenDay, setChosenDay] = useState('');
  const [transition, setTransition] = useState<DailyMontageRequest['transition']>('stinger');
  const [transitionSeconds, setTransitionSeconds] = useState(0.75);
  const [maxSeconds, setMaxSeconds] = useState(90);
  const [titles, setTitles] = useState(true);
  const [title, setTitle] = useState('');
  const [cueOverlays, setCueOverlays] = useState(true);
  const [players, setPlayers] = useState('');
  const [discord, setDiscord] = useState<DiscordStatus | null>(null);
  const savedPlayers = discord?.schedule.players ?? [];
  const [postStatus, setPostStatus] = useState<{reelID: string; message: string} | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const byRecording = new Map<string, Job>();
  for (const job of jobs) {
    if (job.type !== 'highlightReel' || job.state !== 'completed' || job.reelOutcome !== 'exported' || !job.recordingID) continue;
    const previous = byRecording.get(job.recordingID);
    if (!previous || (previous.scanRange && !job.scanRange)) byRecording.set(job.recordingID, job);
  }
  const dayFor = (item: Recording) => dayKey(new Date(dateBasis === 'recorded' ? item.recordedAt : item.importedAt));
  const available = recordings.filter(item => item.state === 'ready' && byRecording.get(item.id)?.reelOutcome === 'exported');
  const availableDays = [...new Set(available.map(dayFor))].sort().reverse();
  const day = chosenDay || recentDay || availableDays[0] || dayKey(new Date());
  const total = recordings.filter(item => dayFor(item) === day).length;
  const eligible = available.filter(item => dayFor(item) === day).length;
  const matching = jobs.filter(job => job.type === 'dailyMontage' && job.montageRequest?.day === day
    && job.montageRequest?.dateBasis === dateBasis && job.montageRequest?.timeZone === timeZone);
  const active = matching.find(job => job.state === 'queued' || job.state === 'running');
  const latest = matching[0];
  const completed = matching.filter(job => job.state === 'completed');
  const [historyID, setHistoryID] = useState('');
  const selectedID = completed.find(job => job.id === historyID)?.id ?? completed[0]?.id;
  const [report, setReport] = useState<MontageReport | null>(null);
  const [reportError, setReportError] = useState('');
  const visibleReport = report?.jobID === selectedID ? report : null;
  const defaultTitle = `Daily Highlights · ${day}`;

  useEffect(() => {
    setReportError('');
    if (!selectedID) return;
    const abort = new AbortController();
    request<MontageReport>(`montages/${selectedID}`, 'GET', undefined, abort.signal)
      .then(setReport)
      .catch(reason => { if (!abort.signal.aborted) setReportError(String(reason)); });
    return () => abort.abort();
  }, [selectedID]);

  useEffect(() => {
    const abort = new AbortController();
    request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal)
      .then(setDiscord).catch(() => {});
    return () => abort.abort();
  }, []);

  async function invoke(path: string, payload?: DailyMontageRequest) {
    setError('');
    setBusy(true);
    try {
      await request(path, 'POST', payload);
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  async function post(reelID: string) {
    setBusy(true);
    try {
      const item = await request<DiscordDelivery>(`publishing/discord/reels/${reelID}`, 'POST');
      const message = item.state === 'posted' ? 'Already posted to Discord.' :
        item.state === 'failed' || item.state === 'uncertain' ? 'Check this delivery in Publishing.' :
        'Discord post queued. Follow its delivery in Publishing.';
      setPostStatus({reelID, message});
    } catch (reason) {
      setPostStatus({reelID, message: String(reason)});
    } finally {
      setBusy(false);
    }
  }

  return <div className="daily-reels">
    <div className="daily-date-controls">
      <label>Date
        <input type="date" value={day} onChange={event => { setChosenDay(event.target.value); setHistoryID(''); setError(''); }}/>
      </label>
      <label>Date basis
        <select value={dateBasis} onChange={event => {
          setDateBasis(event.target.value === 'imported' ? 'imported' : 'recorded');
          setChosenDay('');
          setHistoryID('');
          setError('');
        }}>
          <option value="recorded">Recorded on</option><option value="imported">Imported on</option>
        </select>
      </label>
    </div>
    {(selectedID || reportError) && <section className="reel-workspace" aria-label="Daily reel preview">
      <div className="reel-result-title">
        <div><h2>{visibleReport?.plan.request.title || 'Daily reel'}</h2>
          {visibleReport && <p>{duration(visibleReport.artifact.duration)} · {visibleReport.artifact.height}p · {bytes(visibleReport.artifact.fileSize)} · {visibleReport.plan.clips.length} clips</p>}
          {visibleReport?.artifact.savedPath && <details className="clip-saved-path"><summary>Saved file</summary><code>{visibleReport.artifact.savedPath}</code></details>}</div>
        {visibleReport && <div className="daily-result-actions">
          <a className="primary-button" href={montageURL(visibleReport.jobID, true)}><Download size={16}/> Download MP4</a>
          {discord?.configured && <button className="secondary-button" type="button" disabled={busy}
            onClick={() => void post(visibleReport.jobID)}><Send size={15}/> Post to Discord</button>}
          {discord && !discord.configured && <a className="secondary-button" href="#publishing"><Send size={15}/> Set up Discord</a>}
        </div>}
      </div>
      {postStatus && postStatus.reelID === selectedID && <span className="daily-publish-feedback" role="status">{postStatus.message}</span>}
      {completed.length > 1 && <label className="reel-run-picker daily-history">Reel version
        <select value={historyID} onChange={event => setHistoryID(event.target.value)}>
          <option value="">Latest</option>
          {completed.map(job => <option key={job.id} value={job.id}>{new Date(job.createdAt).toLocaleString()} · {job.montageRequest && transitionNames[job.montageRequest.transition]}
            {job.montageRequest?.players?.length ? ` · ${job.montageRequest.players.join(', ')}` : ''}</option>)}
        </select>
      </label>}
      {reportError && <div className="error" role="alert">{reportError}</div>}
      {visibleReport ? <>
        <VideoPlayer key={visibleReport.jobID} label="Daily reel video" src={montageURL(visibleReport.jobID)}/>
        <details className="reel-evidence"><summary>Source clips</summary>
          <ul>{visibleReport.plan.clips.map((clip, index) => <li key={index}>
            <div><strong>{clip.recordingTitle}</strong><small>{duration(clip.start)}–{duration(clip.end)} in original</small></div>
            {clip.caption && <span className="reel-cue-status">{cueNames[clip.caption.kind]}
              {clip.caption.player && ` · ${clip.caption.perspective === 'spectator' ? 'Spectating ' : ''}${clip.caption.player}`}
            </span>}
          </li>)}</ul>
        </details>
      </> : !reportError && <p role="status">Opening daily reel…</p>}
    </section>}
    <details className="reel-workspace daily-builder" open={!selectedID || Boolean(active)}>
      <summary>Build a daily reel</summary>
      <form className="daily-form" onSubmit={event => {
        event.preventDefault();
        setHistoryID('');
        const roster = players.split(',').map(player => player.trim()).filter(Boolean);
        void invoke('montages', {day, timeZone, dateBasis, transition,
          transitionSeconds, maxSeconds, cueOverlays, ...(roster.length ? {players: roster} : {}),
          ...(titles ? {title: title.trim() || defaultTitle} : {})});
      }}>
        <div className="daily-fields">
          <label>Length budget
            <select value={maxSeconds} onChange={event => setMaxSeconds(Number(event.target.value))}>
              <option value={45}>45 seconds</option><option value={90}>90 seconds</option><option value={150}>2 minutes 30 seconds</option>
            </select>
          </label>
          <label>Transition
            <select value={transition} onChange={event => setTransition(event.target.value as DailyMontageRequest['transition'])}>
              {Object.entries(transitionNames).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          {transition !== 'cut' && <label>Transition length
            <select value={transitionSeconds} onChange={event => setTransitionSeconds(Number(event.target.value))}>
              <option value={0.25}>0.25 seconds</option><option value={0.5}>0.50 seconds</option><option value={0.75}>0.75 seconds</option>
              <option value={1}>1 second</option>
            </select>
          </label>}
        </div>
        <details className="daily-options"><summary>Editing options</summary>
        <div className="daily-title">
          <label className="daily-check"><input type="checkbox" checked={titles} onChange={event => setTitles(event.target.checked)}/> Animated opener</label>
          {titles && <label>Opening title<input maxLength={72} value={title} placeholder={defaultTitle} onChange={event => setTitle(event.target.value)}/></label>}
          <label className="daily-check"><input type="checkbox" checked={cueOverlays} onChange={event => setCueOverlays(event.target.checked)}/> Event and player overlays</label>
          <label>Filter by player
            <input value={players} onChange={event => setPlayers(event.target.value)}
              placeholder="Optional · separate handles with commas"/>
          </label>
          {savedPlayers.length > 0 && <button className="text-button" type="button"
            onClick={() => setPlayers(savedPlayers.join(', '))}>Use publishing roster</button>}
        </div>
        </details>
        <div className="daily-submit">
          <span>{eligible ? `${eligible} of ${total} recordings ready` : 'No exportable highlights on this date'}</span>
          {active ? <button type="button" className="secondary-button" disabled={busy}
            onClick={() => void invoke(`jobs/${active.id}/cancel`)}>Cancel build</button>
            : <button className="primary-button" type="submit" disabled={busy || eligible === 0}><Film size={16}/> Build daily reel</button>}
        </div>
        {active?.state === 'running' && <ReelProcessing job={active}/>}
        {active && <p className="daily-status" role="status">
          <LoaderCircle size={16} className={active.state === 'running' ? 'spin' : ''}/>
          {active.state === 'queued' ? 'Daily reel queued' : 'Building daily reel'}
        </p>}
      </form>
      {error && <div className="error" role="alert">{error}</div>}
      {(latest?.state === 'failed' || latest?.state === 'cancelled') && <div className="reel-failure">
        <p>{latest.error || 'Daily reel cancelled.'}</p>
        <button className="secondary-button" disabled={busy || Boolean(active)} onClick={() => void invoke(`jobs/${latest.id}/retry`)}>{latest.renderReady ? 'Retry save' : 'Retry'}</button>
      </div>}
    </details>
  </div>;
}
