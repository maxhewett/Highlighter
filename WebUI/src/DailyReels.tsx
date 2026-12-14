import { useEffect, useRef, useState } from 'react';
import { ArrowLeft, Download, Film, Plus } from 'lucide-react';
import { ReelProcessing } from './ReelProcessing';
import { VideoPlayer } from './VideoPlayer';
import { PlaybackDetails } from './PlaybackDetails';
import { playbackTimeline, playbackTitle } from './playback-events';
import { DiscordReelButton } from './Publishing';
import { CopyLogs } from './Diagnostics';
import { bytes, duration, featuredReels, montageURL, recordingTitle, request } from './api';
import type { DailyMontageRequest, DiscordStatus, Job, MontageReport, Recording } from './api';
import './daily-reels.css';

const localTimeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const transitionNames: Record<DailyMontageRequest['transition'], string> = {
  stinger: 'Branded stinger', crossfade: 'Crossfade', slide: 'Slide', cut: 'Hard cut',
};
const stateNames: Record<Job['state'], string> = {
  queued: 'Queued', running: 'Building', completed: 'Ready', failed: 'Failed', cancelled: 'Cancelled',
};
const lengthOptions = [30, 45, 60, 90, 150];
const transitionOptions = [0.25, 0.5, 0.75, 1];
const reelsHome = '#daily-reels';
const newReel = '#daily-reels?view=new';
const reelLink = (id: string) => `${reelsHome}?reel=${encodeURIComponent(id)}`;

type ReelDraft = Omit<DailyMontageRequest, 'title' | 'players'> & {titles: boolean; title: string; players: string};
type ReelWindow = Pick<DailyMontageRequest, 'day' | 'throughDay' | 'fromTime' | 'throughTime'>;

function clockFor(timeZone: string) {
  return new Intl.DateTimeFormat('en-CA', {
    calendar: 'gregory', numberingSystem: 'latn', timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  });
}

function localStamp(formatter: Intl.DateTimeFormat, value: Date) {
  const parts = Object.fromEntries(formatter.formatToParts(value).map(({type, value}) => [type, value]));
  return {day: `${parts.year}-${parts.month}-${parts.day}`, time: `${parts.hour}:${parts.minute}`};
}

function sessionLabel(source: ReelWindow) {
  if (source.fromTime && source.throughTime) {
    return `${source.day} ${source.fromTime} – ${source.throughDay || source.day} ${source.throughTime}`;
  }
  return source.throughDay && source.throughDay !== source.day ? `${source.day} – ${source.throughDay}` : source.day;
}

function defaultTitle(source: ReelWindow) {
  return `${source.throughDay ? 'Highlights' : 'Daily Highlights'} · ${sessionLabel(source)}`;
}

function reelTitle(job: Job) {
  return job.montageRequest?.title || (job.montageRequest ? defaultTitle(job.montageRequest) : 'Highlight reel');
}

function startingDraft(recordings: Recording[], saved?: DailyMontageRequest): ReelDraft {
  if (saved) return {...saved, transitionSeconds: saved.transitionSeconds || 0.75, titles: Boolean(saved.title),
    title: saved.title ?? '', players: saved.players?.join(', ') ?? ''};
  const latest = recordings.map(item => item.recordedAt).sort().at(-1);
  return {day: localStamp(clockFor(localTimeZone), latest ? new Date(latest) : new Date()).day,
    dateBasis: 'recorded', timeZone: localTimeZone, transition: 'stinger', transitionSeconds: 0.75,
    maxSeconds: 90, titles: true, title: '', cueOverlays: true, players: ''};
}

export function DailyReels({recordings, jobs, linkedReelID, creating, canManage, refresh, includeChildSources, sourceDate}: {
  recordings: Recording[]; jobs: Job[]; linkedReelID?: string; creating: boolean; canManage: boolean;
  refresh: () => Promise<void>; includeChildSources: boolean; sourceDate?: string;
}) {
  const [draft, setDraft] = useState<ReelDraft>();
  const [submitted, setSubmitted] = useState<Job>();
  const [report, setReport] = useState<MontageReport>();
  const [reportError, setReportError] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const byRecording = featuredReels(jobs);
  const available = recordings.filter(item => item.state === 'ready' && byRecording.has(item.id));
  const savedReels = jobs.filter(job => job.type === 'dailyMontage');
  const history = submitted && !savedReels.some(item => item.id === submitted.id) ? [submitted, ...savedReels] : savedReels;
  const selected = linkedReelID ? history.find(item => item.id === linkedReelID) : history[0];
  const savedSettings = selected?.montageRequest;
  const canEdit = location.protocol !== 'https:' || canManage;
  const showBuilder = creating && canEdit;
  const reportID = !showBuilder && selected?.state === 'completed' ? selected.id : undefined;
  const visibleReport = report?.jobID === reportID ? report : undefined;
  const initial = startingDraft(available);
  const linkedDate = sourceDate ? new Date(sourceDate) : undefined;
  const currentDraft = draft ?? (linkedDate && !isNaN(linkedDate.getTime())
    ? {...initial, day: localStamp(clockFor(initial.timeZone), linkedDate).day} : initial);

  useEffect(() => { window.scrollTo({top: 0, behavior: 'instant'}); }, [creating, linkedReelID]);

  useEffect(() => {
    setReportError('');
    if (!reportID) return;
    const abort = new AbortController();
    request<MontageReport>(`montages/${reportID}`, 'GET', undefined, abort.signal)
      .then(result => { if (!abort.signal.aborted) setReport(result); })
      .catch(reason => { if (!abort.signal.aborted) setReportError(String(reason)); });
    return () => abort.abort();
  }, [reportID]);

  async function invoke(path: string) {
    setBusy(true);
    setError('');
    try {
      await request(path, 'POST');
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  async function build(payload: DailyMontageRequest) {
    setBusy(true);
    setError('');
    try {
      const job = await request<Job>('montages', 'POST', payload);
      setSubmitted(job);
      location.hash = reelLink(job.id);
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  function begin(saved?: DailyMontageRequest) {
    setDraft(startingDraft(available, saved));
    setError('');
    location.hash = selected ? newReel + '&reel=' + encodeURIComponent(selected.id) : newReel;
  }

  return <div className="reels-studio">
    <div className="reels-toolbar">
      {showBuilder ? <a className="secondary-button" href={selected ? reelLink(selected.id) : reelsHome}
        onClick={() => setError('')}><ArrowLeft size={16}/> Saved reels</a>
        : <h2>Saved reels <span>{history.length}</span></h2>}
      {!showBuilder && canEdit && <button className="primary-button" type="button" onClick={() => begin()}><Plus size={17}/> New reel</button>}
    </div>
    {error && <div><p className="error" role="alert">{error}</p>
      {canManage && <CopyLogs area={includeChildSources ? 'instances' : 'processing'} reference={showBuilder ? undefined : selected?.id}
        message={error}/>}
    </div>}
    {showBuilder ? <ReelBuilder draft={currentDraft} change={value => { setDraft(value); setError(''); }}
      recordings={recordings} available={available} busy={busy} build={build} includeChildSources={includeChildSources}/>
    : !history.length ? <section className="empty">
      <Film size={30}/><h2>No reels yet</h2>
      <p>{available.length || includeChildSources ? 'Choose a date range to build a reel from finished highlights.' : 'Build some individual highlights to use in your first reel.'}</p>
      {!available.length && !includeChildSources && <a className="secondary-button" href="#highlights">Go to Highlights</a>}
    </section> : <div className="reels-content">
      <label className="reels-mobile-history">Saved reel
        <select value={selected?.id ?? ''} onChange={event => { setError(''); location.hash = reelLink(event.target.value); }}>
          {!selected && <option value="" disabled>Select a reel</option>}
          {history.map(item => <option key={item.id} value={item.id}>{reelTitle(item)} · {stateNames[item.state]} · {new Date(item.createdAt).toLocaleString()}</option>)}
        </select>
      </label>
      <nav className="reels-history-list" aria-label="Saved reels">
        {history.map(item => <a key={item.id} href={reelLink(item.id)} onClick={() => setError('')}
          aria-current={selected?.id === item.id ? 'page' : undefined}>
          <strong>{reelTitle(item)}</strong>
          <div><span>{new Date(item.createdAt).toLocaleString(undefined, {month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit'})}</span>
            <span className={`reels-state ${item.state}`}>{stateNames[item.state]}</span></div>
        </a>)}
      </nav>
      {selected ? <section key={selected.id} className="reels-panel reels-preview" aria-label="Selected reel">
        <div className="reels-preview-heading">
          <div><h2>{reelTitle(selected)}</h2>
            {savedSettings && <p>{reelTitle(selected) !== defaultTitle(savedSettings) && `${sessionLabel(savedSettings)} · `}
              {savedSettings.dateBasis === 'recorded' ? 'Recorded dates' : 'Import dates'} · {savedSettings.timeZone}</p>}</div>
          <span className={`reels-state ${selected.state}`}>{stateNames[selected.state]}</span>
        </div>
        {reportError && <p className="error" role="alert">{reportError}</p>}
        <div className="reels-preview-actions">
          {canManage && visibleReport && <DiscordReelButton key={visibleReport.jobID} reelID={visibleReport.jobID}/>}
          {canEdit && !visibleReport && savedSettings && <button type="button" className="secondary-button"
            onClick={() => begin(savedSettings)}>Use these settings</button>}
          {canEdit && (selected.state === 'queued' || selected.state === 'running') &&
            <button className="secondary-button" type="button" disabled={busy}
              onClick={() => void invoke(`jobs/${selected.id}/cancel`)}>Cancel build</button>}
          {canEdit && (selected.state === 'failed' || selected.state === 'cancelled') &&
            <button className="primary-button" type="button" disabled={busy}
              onClick={() => void invoke(`jobs/${selected.id}/retry`)}>{selected.renderReady ? 'Retry save' : 'Retry build'}</button>}
        </div>
        {visibleReport ? <ReelPlayback report={visibleReport} canManage={canManage}
          reuse={canEdit && savedSettings ? () => begin(savedSettings) : undefined}/>
          : selected.state === 'completed' && !reportError ? <p role="status">Opening reel…</p>
          : selected.state === 'running' ? <ReelProcessing job={selected}/>
          : selected.state === 'queued' ? <p role="status">Waiting for the media worker.</p>
          : selected.error && <div>
            <p className="media-error" role="alert">{selected.error}</p>
            {canManage && <CopyLogs area="processing" reference={selected.id} message={selected.error}/>}
          </div>}
      </section> : <section className="empty"><h2>Reel unavailable</h2><p>Select a saved reel to continue.</p></section>}
    </div>}
  </div>;
}

function ReelPlayback({report, canManage, reuse}: {report: MontageReport; canManage: boolean; reuse?: () => void}) {
  const video = useRef<HTMLVideoElement>(null);
  const pending = useRef<number | null>(null);
  const {request: options, clips} = report.plan;
  const withActivity = clips.map(clip => ({
    ...clip,
    contributor: clip.child ?? clip.childRecording,
    activity: clip.activity ?? (clip.caption ? [{time: clip.caption.timestamp, kind: clip.caption.kind}] : []),
  }));
  const edited = playbackTimeline(withActivity, options.title ? 1.25 : 0, options.transition === 'cut' ? 0 : options.transitionSeconds);
  const {artifact} = report;
  const sources = new Map(withActivity.map(clip => [(clip.contributor?.instanceID ?? 'local') + '/' + clip.recordingID, clip]));
  const finalsCredit = options.cueOverlays !== false && clips.some(({caption}) =>
    caption?.rankedPlayer?.source === 'finalsID' || caption?.matchRank || caption?.rankedElimination);

  function jump(second: number) {
    if (video.current && video.current.readyState >= 1) video.current.currentTime = second;
    else pending.current = second;
    video.current?.scrollIntoView({block: 'nearest'});
  }

  return <div className="reels-playback">
    {Boolean(report.plan.childSummaries?.length) && <ul className="reels-child-summary" aria-label="Child highlights">
      {report.plan.childSummaries?.map(child => {
        const included = withActivity.filter(clip => clip.contributor?.instanceID === child.instanceID);
        const angles = included.filter(clip => clip.alternateAngle).length;
        const plays = included.filter(clip => !clip.alternateAngle && !clip.cameraCut).length;
        const basis = options.dateBasis === 'recorded' ? 'recording' : 'import';
        const outcome = included.length ? [
          plays ? plays + (plays === 1 ? ' play' : ' plays') : '',
          angles ? angles + (angles === 1 ? ' alternate angle' : ' alternate angles') : '',
        ].filter(Boolean).join(' · ')
          : child.availableHighlights === 0 ? 'No finished highlights in the selected ' + basis + ' dates'
          : child.eligiblePlays === 0 ? 'No available plays matched the reel settings'
          : 'No eligible plays selected within the reel length';
        return <li key={child.instanceID}><strong>{child.name}</strong><span>{outcome}</span></li>;
      })}
    </ul>}
    <VideoPlayer label="Highlight reel video" src={montageURL(report.jobID)} videoRef={video}
      markers={edited.markers} playStarts={edited.starts} onLoadedMetadata={event => {
        if (pending.current === null) return;
        event.currentTarget.currentTime = pending.current;
        pending.current = null;
      }}/>
    <PlaybackDetails chapters={withActivity.map((clip, index) => ({
      id: index, time: duration(edited.starts[index]), jump: () => jump(edited.starts[index]),
      title: clip.cameraCut ? 'Switch to ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : clip.alternateAngle ? 'Alternate angle · ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : (clip.contributor ? (clip.playerCard?.name ?? clip.contributor.name) + ' · ' : '') +
          playbackTitle(index, clip.caption, clip.streak, clip.activity[0]?.kind),
    }))} actions={<a href={montageURL(report.jobID, true)} aria-label="Download MP4"><Download size={15}/> Download</a>}
    details={<>
      <dl className="playback-facts">
        <div><dt>Export</dt><dd>{artifact.height}p · {bytes(artifact.fileSize)}</dd></div>
        {canManage && artifact.savedPath && <div><dt>Saved file</dt><dd><code>{artifact.savedPath}</code></dd></div>}
      </dl>
      {finalsCredit && <p>Rank data from <a href="https://finals.id/" target="_blank" rel="noreferrer">Finals.ID</a>.</p>}
      {sources.size > 0 && <div className="playback-sources">
        <strong>{sources.size === 1 ? 'Source recording' : 'Source recordings'}</strong>
        <ul>{Array.from(sources, ([key, clip]) => <li key={key}>{clip.contributor
          ? clip.contributor.name + ' · ' + clip.recordingTitle
          : <a href={'#highlights?recording=' + encodeURIComponent(clip.recordingID)}>{clip.recordingTitle}</a>}</li>)}</ul>
      </div>}
      {reuse && <div className="playback-detail-actions">
        <button type="button" className="secondary-button" onClick={reuse}>Use these settings</button>
      </div>}
    </>}/>
  </div>;
}

function ReelBuilder({draft, change, recordings, available, busy, build, includeChildSources}: {
  draft: ReelDraft; change: (draft: ReelDraft) => void; recordings: Recording[];
  available: Recording[]; busy: boolean; build: (payload: DailyMontageRequest) => Promise<void>;
  includeChildSources: boolean;
}) {
  const [savedPlayers, setSavedPlayers] = useState<string[]>([]);
  useEffect(() => {
    const abort = new AbortController();
    request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal)
      .then(status => { if (!abort.signal.aborted) setSavedPlayers(status.schedule.players); })
      .catch(() => {});
    return () => abort.abort();
  }, []);

  const formatter = clockFor(draft.timeZone);
  const usesHours = draft.fromTime !== undefined;
  const dayOf = (recording: Recording) => localStamp(formatter,
    new Date(draft.dateBasis === 'recorded' ? recording.recordedAt : recording.importedAt));
  const endDay = draft.throughDay || draft.day;
  const startTime = draft.fromTime ?? '';
  const endTime = draft.throughTime ?? '';
  const rangeValid = Boolean(draft.day) && endDay >= draft.day &&
    (!usesHours || (Boolean(startTime && endTime) && (endDay > draft.day || endTime > startTime)));
  function inRange(recording: Recording) {
    if (!rangeValid) return false;
    const {day, time} = dayOf(recording);
    if (day < draft.day || day > endDay) return false;
    if (!usesHours) return true;
    return (day !== draft.day || time >= startTime) && (day !== endDay || time < endTime);
  }
  const included = available.filter(inRange);
  const total = recordings.filter(item => item.game === 'the-finals' && inRange(item)).length;
  const useChildren = includeChildSources && draft.includeChildren !== false;
  const canBuild = rangeValid && (included.length > 0 || useChildren);
  const usefulDays = [...new Set(available.map(item => dayOf(item).day))].sort().reverse().slice(0, 4);
  const scope = {...draft, throughDay: endDay === draft.day ? undefined : endDay};
  const fallbackTitle = defaultTitle(scope);

  function update(changes: Partial<ReelDraft>) { change({...draft, ...changes}); }

  function submit() {
    if (!canBuild) return;
    const {title, titles, players, ...settings} = scope;
    const roster = players.split(',').map(player => player.trim()).filter(Boolean);
    void build({...settings, title: titles ? title.trim() || fallbackTitle : undefined, players: roster.length ? roster : undefined});
  }

  return <form className="reels-builder" onSubmit={event => { event.preventDefault(); submit(); }}>
    <section className="reels-panel reels-source-form" aria-labelledby="reels-edit-sources">
      <h2 id="reels-edit-sources">Choose recordings</h2>
      <div className="reels-fields">
        <label>Start date<input type="date" required value={draft.day} onInput={event => {
          const day = event.currentTarget.value;
          update({day, throughDay: draft.throughDay && draft.throughDay >= day ? draft.throughDay : undefined});
        }}/></label>
        <label>End date <small>Optional for one day</small><input type="date" min={draft.day} value={draft.throughDay ?? ''}
          onInput={event => update({throughDay: event.currentTarget.value || undefined})}/></label>
        <label>Use date<select value={draft.dateBasis} onChange={event => {
          const dateBasis = event.target.value === 'imported' ? 'imported' : 'recorded';
          const dates = available.map(item => dateBasis === 'imported' ? item.importedAt : item.recordedAt).sort();
          const day = dates.length ? localStamp(formatter, new Date(dates[dates.length - 1])).day : draft.day;
          update({dateBasis, day, throughDay: undefined});
        }}><option value="recorded">Recorded</option><option value="imported">Imported</option></select></label>
      </div>
      {usefulDays.length > 0 && <div className="reels-quick-dates" aria-label="Recent dates with highlights">
        {usefulDays.map(day => <button className="secondary-button" type="button" key={day}
          aria-pressed={day === draft.day && day === endDay && !usesHours}
          onClick={() => update({day, throughDay: undefined, fromTime: undefined, throughTime: undefined})}>{day}</button>)}
      </div>}
      <label className="reels-check"><input type="checkbox" checked={usesHours}
        onChange={event => update(event.target.checked ? {fromTime: '09:00', throughTime: '23:00'}
          : {fromTime: undefined, throughTime: undefined})}/> Limit to session hours</label>
      {usesHours && <div className="reels-fields">
        <label>Start time<input type="time" required value={startTime} onInput={event => update({fromTime: event.currentTarget.value})}/></label>
        <label>End time<input type="time" required value={endTime} onInput={event => update({throughTime: event.currentTarget.value})}/></label>
      </div>}
      <p className="reels-help">{usesHours ? 'For an overnight session, set the end date to the following day. ' : ''}Dates use {draft.timeZone}.</p>
      {includeChildSources && <label className="reels-check"><input type="checkbox" checked={useChildren}
        onChange={event => update({includeChildren: event.target.checked ? undefined : false})}/> Include child instances</label>}
      {rangeValid && included.length > 0 && <details className="reels-source-summary">
        <summary>{included.length} {included.length === 1 ? 'recording has' : 'recordings have'} highlights</summary>
        <ul>{included.map(item => <li key={item.id}>{recordingTitle(item)}</li>)}</ul>
      </details>}
    </section>

    <section className="reels-panel reels-edit-form" aria-labelledby="reels-edit-style">
      <h2 id="reels-edit-style">Edit options</h2>
      <div className="reels-fields">
        <label>Maximum length<select value={draft.maxSeconds} onChange={event => update({maxSeconds: Number(event.target.value)})}>
          {[...new Set([...lengthOptions, draft.maxSeconds])].sort((a, b) => a - b)
            .map(value => <option key={value} value={value}>{duration(value)}</option>)}</select></label>
        <label>Transition<select value={draft.transition} onChange={event => update({transition: event.target.value as DailyMontageRequest['transition']})}>
          {Object.entries(transitionNames).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></label>
      </div>
      <details className="reels-more-options">
        <summary>Titles, event counters and players</summary>
        <label className="reels-check"><input type="checkbox" checked={draft.titles}
          onChange={event => update({titles: event.target.checked})}/> Opening and closing cards</label>
        {draft.titles && <label>Opening title<input maxLength={72} value={draft.title} placeholder={fallbackTitle}
          onChange={event => update({title: event.target.value})}/></label>}
        <label className="reels-check"><input type="checkbox" checked={draft.cueOverlays !== false}
          onChange={event => update({cueOverlays: event.target.checked})}/> Animated event counters</label>
        {draft.transition !== 'cut' && <label>Transition length
          <select value={draft.transitionSeconds} onChange={event => update({transitionSeconds: Number(event.target.value)})}>
            {[...new Set([...transitionOptions, draft.transitionSeconds])].sort((a, b) => a - b)
              .map(value => <option key={value} value={value}>{value} {value === 1 ? 'second' : 'seconds'}</option>)}
          </select></label>}
        <label>Filter by player<input value={draft.players} placeholder="Separate handles with commas"
          onChange={event => update({players: event.target.value})}/></label>
        {savedPlayers.length > 0 && <button type="button" className="text-button"
          onClick={() => update({players: savedPlayers.join(', ')})}>Use saved players</button>}
      </details>
    </section>

    <div className="reels-build-footer">
      <div role="status">{!rangeValid ? 'Choose a valid date range and session time.'
        : included.length > 0 ? `${included.length} of ${total} recordings have highlights`
        : useChildren ? 'Child highlights are checked when you build.' : 'No recordings with highlights in this range.'}
        {rangeValid && included.length === 0 && !useChildren && <a href="#highlights" className="text-button">Go to Highlights</a>}</div>
      <button type="submit" className="primary-button" disabled={busy || !canBuild}>
        <Film size={16}/> {busy ? 'Queuing…' : 'Build reel'}
      </button>
    </div>
  </form>;
}
