import { useEffect, useRef, useState } from 'react';
import { ArrowLeft, CalendarClock, CalendarDays, ChevronRight, Download, Film, Play, Plus, RotateCcw, Settings2 } from 'lucide-react';
import { ReelProcessing } from './ReelProcessing';
import { VideoPlayer } from './VideoPlayer';
import { PlaybackDetails } from './PlaybackDetails';
import { playbackTimeline, playbackTitle } from './playback-events';
import { DiscordReelButton } from './Publishing';
import { CopyLogs } from './Diagnostics';
import { bytes, duration, featuredReels, montageURL, recordingTitle, request } from './api';
import type { DailyMontageRequest, DiscordSchedule, DiscordStatus, Job, MontageReport, Recording, ReelCadence } from './api';
import './daily-reels.css';

const localTimeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const stateNames: Record<Job['state'], string> = {
  queued: 'Queued', running: 'Building', completed: 'Ready', failed: 'Failed', cancelled: 'Cancelled',
};
const reelsHome = '#daily-reels';
const newReel = '#daily-reels?view=new';
const reelLink = (id: string) => `${reelsHome}?reel=${encodeURIComponent(id)}`;

type ReelPeriod = 'session' | 'week' | 'month' | 'season' | 'custom';
type ReelDraft = Omit<DailyMontageRequest, 'title' | 'players'> & {title: string; players: string; period: ReelPeriod};
type ReelWindow = Pick<DailyMontageRequest, 'day' | 'throughDay' | 'fromTime' | 'throughTime'>;
const cadenceFor: Partial<Record<ReelPeriod, ReelCadence>> = {session: 'daily', week: 'weekly', month: 'monthly', season: 'rankedSeason'};
const periodTabs = [['session', 'Session'], ['week', 'Weekly'], ['month', 'Monthly'], ['season', 'Ranked season'], ['custom', 'Custom']] as const;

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

function dateValue(day: string) {
  return new Date(day + 'T00:00:00Z');
}

function shiftDay(day: string, amount: number) {
  const date = dateValue(day);
  date.setUTCDate(date.getUTCDate() + amount);
  return date.toISOString().slice(0, 10);
}

function weekOf(day: string) {
  const monday = shiftDay(day, -((dateValue(day).getUTCDay() + 6) % 7));
  return {day: monday, throughDay: shiftDay(monday, 6)};
}

function monthOf(day: string) {
  const start = day.slice(0, 7) + '-01';
  const next = dateValue(start);
  next.setUTCMonth(next.getUTCMonth() + 1);
  return {day: start, throughDay: shiftDay(next.toISOString().slice(0, 10), -1)};
}

function isWeek(source: ReelWindow) {
  return Boolean(source.day && !source.fromTime && !source.throughTime && source.throughDay &&
    dateValue(source.day).getUTCDay() === 1 && source.throughDay === shiftDay(source.day, 6));
}

const sessionDate = new Intl.DateTimeFormat(undefined, {day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC'});

function sessionLabel(source: ReelWindow) {
  if (!source.day) return 'Choose dates';
  const start = dateValue(source.day);
  const end = dateValue(source.throughDay || source.day);
  if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) || end < start) return 'Choose dates';
  if (source.fromTime && source.throughTime) {
    return source.day === source.throughDay || !source.throughDay
      ? `${sessionDate.format(start)} · ${source.fromTime}–${source.throughTime}`
      : `${sessionDate.format(start)} ${source.fromTime} – ${sessionDate.format(end)} ${source.throughTime}`;
  }
  return sessionDate.formatRange(start, end);
}

function reelKind(source: ReelWindow & {cadence?: ReelCadence}) {
  if (source.cadence === 'rankedSeason') return 'Ranked Season Highlights';
  if (source.cadence === 'monthly') return 'Monthly Highlights';
  return isWeek(source) ? 'Weekly Highlights' : source.throughDay && source.throughDay !== source.day ? 'Highlights' : 'Daily Highlights';
}

function defaultTitle(source: ReelWindow & {cadence?: ReelCadence}) {
  return `${reelKind(source)} · ${sessionLabel(source)}`;
}

function reelTitle(job: Job) {
  const settings = job.montageRequest;
  if (!settings) return 'Highlight reel';
  const rawDates = settings.fromTime && settings.throughTime
    ? `${settings.day} ${settings.fromTime} – ${settings.throughDay ?? settings.day} ${settings.throughTime}`
    : settings.throughDay ? `${settings.day} – ${settings.throughDay}` : settings.day;
  const kind = reelKind(settings);
  const autoTitles = [defaultTitle(settings), `${kind} · ${rawDates}`, `Daily Highlights · ${rawDates}`, `Highlights · ${rawDates}`];
  return !settings.title || autoTitles.includes(settings.title) ? kind : settings.title;
}

function startingDraft(recordings: Recording[]): ReelDraft {
  const latest = recordings.map(item => item.recordedAt).sort().at(-1);
  return {day: localStamp(clockFor(localTimeZone), latest ? new Date(latest) : new Date()).day,
    dateBasis: 'recorded', timeZone: localTimeZone, transition: 'stinger', transitionSeconds: 0.45, period: 'session',
    maxSeconds: 90, title: '', cueOverlays: true, players: ''};
}

function reelPoster(id: string) {
  return `/api/v1/montages/${encodeURIComponent(id)}/poster`;
}

function ReelCard({job, clearError}: {job: Job; clearError: () => void}) {
  const [missingCover, setMissingCover] = useState(false);
  return <a className="reel-card" href={reelLink(job.id)} onClick={clearError}>
    <div className="reel-card-cover">
      {job.state === 'completed' && !missingCover && <img src={reelPoster(job.id)} alt="" loading="lazy"
        onError={() => setMissingCover(true)}/>}
      <span className="reel-card-play">{job.state === 'completed' ? <Play size={18} fill="currentColor"/> : <Film size={18}/>}</span>
      {job.state !== 'completed' && <span className={`reels-state ${job.state}`}>{stateNames[job.state]}</span>}
    </div>
    <div className="reel-card-info">
      <div><strong>{reelTitle(job)}</strong><small>{job.montageRequest
        ? sessionLabel(job.montageRequest) : new Date(job.createdAt).toLocaleDateString()}</small></div>
      <ChevronRight size={17} aria-hidden="true"/>
    </div>
  </a>;
}

export function DailyReels({recordings, jobs, linkedReelID, creating, canManage, canEdit, refresh, includeChildSources, sourceDate}: {
  recordings: Recording[]; jobs: Job[]; linkedReelID?: string; creating: boolean; canManage: boolean; canEdit: boolean;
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
  const selected = linkedReelID ? history.find(item => item.id === linkedReelID) : undefined;
  const savedSettings = selected?.montageRequest;
  const showBuilder = creating && canEdit;
  const reportID = !showBuilder && selected?.state === 'completed' ? selected.id : undefined;
  const visibleReport = report?.jobID === reportID ? report : undefined;
  const initial = startingDraft(available);
  const linkedDate = sourceDate ? new Date(sourceDate) : undefined;
  const prefilled = sourceDate && /^\d{4}-\d{2}-\d{2}$/.test(sourceDate) && Number.isFinite(dateValue(sourceDate).getTime()) ? sourceDate
    : linkedDate && !isNaN(linkedDate.getTime()) ? localStamp(clockFor(initial.timeZone), linkedDate).day : undefined;
  const currentDraft = draft ?? (prefilled ? {...initial, day: prefilled} : initial);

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

  async function build(payload?: DailyMontageRequest, past?: string) {
    setBusy(true);
    setError('');
    try {
      const path = past ? `montages/${encodeURIComponent(past)}/rebuild` : 'montages';
      const job = await request<Job>(path, 'POST', payload);
      setSubmitted(job);
      location.hash = reelLink(job.id);
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  function begin() {
    setDraft(startingDraft(available));
    setError('');
    location.hash = newReel;
  }

  return <div className="reels-studio">
    <div className="reels-toolbar">
      {showBuilder || linkedReelID
        ? <a className="text-button reels-back" href={showBuilder && selected ? reelLink(selected.id) : reelsHome}
            onClick={() => { setError(''); setDraft(undefined); }}><ArrowLeft size={17}/>
            {showBuilder && selected ? 'Back to reel' : 'All reels'}</a>
        : <p>Saved highlights from your sessions and scheduled runs.</p>}
      {!showBuilder && canEdit && <div className="reels-preview-actions">
        {canManage && <a href="#publishing" className="secondary-button"><CalendarClock size={16}/> Schedule</a>}
        <button className="primary-button" type="button" onClick={() => begin()}><Plus size={17}/> New reel</button>
      </div>}
    </div>
    {error && <div><p className="error" role="alert">{error}</p>
      {canManage && <CopyLogs area={includeChildSources ? 'instances' : 'processing'} reference={showBuilder ? undefined : selected?.id}
        message={error}/>}
    </div>}
    {showBuilder ? <ReelBuilder draft={currentDraft} change={value => { setDraft(value); setError(''); }}
      recordings={recordings} available={available} busy={busy} build={build} includeChildSources={includeChildSources}/>
    : selected ? <section key={selected.id} className="reels-preview reels-arrive" aria-label="Selected reel">
      <div className="reels-preview-heading">
        <div><h2>{reelTitle(selected)}</h2>
          {savedSettings && <p>{sessionLabel(savedSettings)}{savedSettings.dateBasis === 'imported' && ' · Import dates'}</p>}</div>
        {selected.state !== 'completed' && <span className={`reels-state ${selected.state}`}>{stateNames[selected.state]}</span>}
      </div>
      {visibleReport ? <ReelPlayback report={visibleReport} canManage={canManage}
        rebuild={canEdit && savedSettings ? () => void build(undefined, selected.id) : undefined} busy={busy}/>
        : <div className="reels-panel">
          {reportError && <p className="error" role="alert">{reportError}</p>}
          {selected.state === 'completed' && !reportError && <p role="status">Opening reel…</p>}
          {selected.state === 'running' && <ReelProcessing job={selected}/>}
          {selected.state === 'queued' && <p role="status">Waiting for the media worker.</p>}
          {selected.error && <div><p className="media-error" role="alert">{selected.error}</p>
            {canManage && <CopyLogs area="processing" reference={selected.id} message={selected.error}/>}</div>}
          <div className="reels-preview-actions">

            {canEdit && (selected.state === 'queued' || selected.state === 'running') &&
              <button className="secondary-button" type="button" disabled={busy}
                onClick={() => void invoke(`jobs/${selected.id}/cancel`)}>Cancel build</button>}
            {canEdit && (selected.state === 'failed' || selected.state === 'cancelled') &&
              <button className="primary-button" type="button" disabled={busy}
                onClick={() => void invoke(`jobs/${selected.id}/retry`)}>{selected.renderReady ? 'Retry save' : 'Retry build'}</button>}
          </div>
        </div>}
    </section> : linkedReelID ? <section className="empty"><h2>Reel unavailable</h2></section>
      : history.length ? <div className="reels-gallery reels-arrive">
        {history.map(item => <ReelCard key={item.id} job={item} clearError={() => setError('')}/>)}
      </div> : <section className="empty">
        <Film size={30}/><h2>No reels yet</h2>
        <p>{available.length || includeChildSources ? 'Choose a date range to make your first reel.' : 'Build some individual highlights to use in your first reel.'}</p>
        {!available.length && !includeChildSources && <a className="secondary-button" href="#highlights">Go to Highlights</a>}
      </section>}
  </div>;
}

function ReelPlayback({report, canManage, rebuild, busy}: {report: MontageReport; canManage: boolean; rebuild?: () => void; busy: boolean}) {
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
    <VideoPlayer label="Highlight reel video" src={montageURL(report.jobID)} poster={reelPoster(report.jobID)} videoRef={video}
      markers={edited.markers} playStarts={edited.starts} onLoadedMetadata={event => {
        if (pending.current === null) return;
        event.currentTarget.currentTime = pending.current;
        pending.current = null;
      }}/>
    <div className="reels-watch-actions">
      {canManage && <DiscordReelButton key={report.jobID} reelID={report.jobID}/>}
      <a href={montageURL(report.jobID, true)} className="secondary-button"><Download size={15}/> Download MP4</a>
      {rebuild && <button type="button" className="secondary-button" onClick={rebuild} disabled={busy}
        title="Make a new copy with the current editor and saved analyses"><RotateCcw size={15}/> Rebuild reel</button>}
    </div>
    <PlaybackDetails chapters={withActivity.map((clip, index) => ({
      id: index, time: duration(edited.starts[index]), jump: () => jump(edited.starts[index]),
      title: clip.cameraCut ? 'Switch to ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : clip.alternateAngle ? 'Alternate angle · ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : (clip.contributor ? (clip.playerCard?.name ?? clip.contributor.name) + ' · ' : '') +
          playbackTitle(index, clip.caption, clip.streak, clip.activity[0]?.kind),
    }))} details={<>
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

    </>}/>
  </div>;
}

function ReelBuilder({draft, change, recordings, available, busy, build, includeChildSources}: {
  draft: ReelDraft; change: (draft: ReelDraft) => void; recordings: Recording[];
  available: Recording[]; busy: boolean; build: (payload: DailyMontageRequest) => Promise<void>;
  includeChildSources: boolean;
}) {
  const [schedule, setSchedule] = useState<DiscordSchedule>();
  useEffect(() => {
    const abort = new AbortController();
    request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal)
      .then(status => { if (!abort.signal.aborted) setSchedule(status.schedule); })
      .catch(() => {});
    return () => abort.abort();
  }, []);

  const seasonMode = draft.period === 'season';
  const season = schedule?.rankedSeason;
  const timeZone = seasonMode ? schedule?.timeZone ?? draft.timeZone : draft.timeZone;
  const formatter = clockFor(timeZone);
  const usesHours = !seasonMode && draft.fromTime !== undefined;
  const dayOf = (recording: Recording) => localStamp(formatter,
    new Date(seasonMode || draft.dateBasis === 'recorded' ? recording.recordedAt : recording.importedAt));
  const startDay = seasonMode ? season?.startDay ?? '' : draft.day;
  const endDay = seasonMode ? season?.endDay ?? '' : draft.throughDay || draft.day;
  const startTime = draft.fromTime ?? '';
  const endTime = draft.throughTime ?? '';
  const rangeValid = Boolean(startDay) && endDay >= startDay &&
    (!usesHours || (Boolean(startTime && endTime) && (endDay > startDay || endTime > startTime)));
  function inRange(recording: Recording) {
    if (!rangeValid) return false;
    const {day, time} = dayOf(recording);
    if (day < startDay || day > endDay) return false;
    if (!usesHours) return true;
    return (day !== startDay || time >= startTime) && (day !== endDay || time < endTime);
  }
  const included = available.filter(inRange);
  const total = recordings.filter(item => item.game === 'the-finals' && inRange(item)).length;
  const useChildren = includeChildSources && draft.includeChildren !== false;
  const canBuild = rangeValid && (included.length > 0 || useChildren);
  const usefulDays = [...new Set(available.map(item => dayOf(item).day))].sort().reverse().slice(0, 4);
  const scope = {...draft, day: startDay, throughDay: endDay === startDay ? undefined : endDay, timeZone,
    cadence: cadenceFor[draft.period]};
  const fallbackTitle = seasonMode && season ? `${season.name} · Ranked Highlights` : defaultTitle(scope);
  const today = localStamp(formatter, new Date()).day;

  function update(changes: Partial<ReelDraft>) { change({...draft, ...changes}); }

  function submit() {
    if (!canBuild) return;
    const {title, players, period, ...settings} = scope;
    if (period === 'week' && !settings.throughDay) return;
    const roster = players.split(',').map(player => player.trim()).filter(Boolean);
    void build({...settings, title: title.trim() || fallbackTitle, players: roster.length ? roster : undefined,
      dateBasis: seasonMode ? 'recorded' : settings.dateBasis,
      maxSeconds: period === 'week' ? 150 : period === 'month' || period === 'season' ? 180 : 90,
      transition: 'stinger', transitionSeconds: 0.45, cueOverlays: true});
  }

  function choosePeriod(period: ReelPeriod) {
    if (period === draft.period) return;
    const day = draft.day || today;
    if (period === 'week') {
      const previous = weekOf(shiftDay(weekOf(today).day, -7));
      update({...previous, period, fromTime: undefined, throughTime: undefined});
    } else if (period === 'month') {
      update({...monthOf(shiftDay(monthOf(today).day, -1)), period, fromTime: undefined, throughTime: undefined});
    } else {
      update({period, day: period === 'session' ? usefulDays[0] ?? today : day,
              throughDay: period === 'session' ? undefined : draft.throughDay,
              fromTime: undefined, throughTime: undefined});
    }
  }

  return <form className="reels-builder reels-arrive" onSubmit={event => { event.preventDefault(); submit(); }}>
    <section className="reels-panel reels-create">
      <h2>New reel</h2>
      <div className="reels-period" aria-label="Reel period">
        {periodTabs.map(([value, label]) =>
          <button key={value} type="button" aria-pressed={draft.period === value} onClick={() => choosePeriod(value)}>{label}</button>)}
      </div>
      <div className="reels-window" key={draft.period}>
        {draft.period === 'week' ? <>
          <div className="reels-fields">
            <label>Week of<input type="date" required value={draft.day} onChange={event => {
              const day = event.target.value;
              update(day ? weekOf(day) : {day: '', throughDay: undefined});
            }}/></label>
            <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
          </div>
          <div className="reels-quick-dates">
            <button type="button" className="secondary-button" onClick={() => update(weekOf(shiftDay(weekOf(today).day, -7)))}>Last week</button>
            <button type="button" className="secondary-button" onClick={() => update(weekOf(today))}>This week</button>
          </div>
        </> : draft.period === 'month' ? <div className="reels-fields">
          <label>Month of<input type="date" required value={draft.day} onChange={event => {
            const day = event.target.value;
            update(day ? monthOf(day) : {day: '', throughDay: undefined});
          }}/></label>
          <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
        </div> : seasonMode ? season ? <div>
          <strong>{season.name}</strong>
          <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
          <p className="reels-help">Uses plays linked to ranked matches.</p>
        </div> : <p className="reels-help">Set your season dates in <a href="#publishing">Publishing</a>.</p> : <>
          <div className="reels-fields">
            <label>{draft.period === 'session' ? 'Session date' : 'Start date'}
              <input type="date" required value={draft.day} onChange={event => {
                const day = event.target.value;
                update({day, throughDay: draft.throughDay && draft.throughDay >= day ? draft.throughDay : undefined});
              }}/></label>
            {draft.period === 'custom' && <label>End date<input type="date" min={draft.day}
              value={draft.throughDay ?? ''} onChange={event => update({throughDay: event.target.value || undefined})}/></label>}
          </div>
          {draft.period === 'session' && usefulDays.some(day => day !== draft.day || usesHours) && <div className="reels-quick-dates" aria-label="Recent recording dates">
            {usefulDays.map(day => <button className="secondary-button" type="button" key={day}
              aria-pressed={day === draft.day && !usesHours} onClick={() => update({day, fromTime: undefined, throughTime: undefined})}>
              {sessionDate.format(dateValue(day))}</button>)}
          </div>}
        </>}
      </div>
      {(!seasonMode || season) && <div className="reels-summary" role="status">
        {!rangeValid ? 'Choose valid dates and session times.'
          : total ? `${included.length} of ${total} recordings ready`
          : useChildren ? 'Connected Macs are checked when you build.' : 'No recordings in this range.'}
        {included.length > 0 && useChildren && <span> · Includes connected Macs</span>}
        {rangeValid && included.length === 0 && !useChildren && <a href="#highlights" className="text-button"> Go to Highlights</a>}
      </div>}
      {rangeValid && included.length > 0 && <details className="reels-source-summary">
        <summary>View recordings</summary>
        <ul>{included.map(item => <li key={item.id}>{recordingTitle(item)}</li>)}</ul>
      </details>}
    </section>

    <details className="reels-panel reels-more-options">
      <summary><Settings2 size={17}/> Footage options</summary>
      {!seasonMode && <div className="reels-fields">
        <label>Use date<select value={draft.dateBasis} onChange={event => {
          update({dateBasis: event.target.value === 'imported' ? 'imported' : 'recorded'});
        }}><option value="recorded">Recorded</option><option value="imported">Imported</option></select></label>
      </div>}
      {(draft.period === 'session' || draft.period === 'custom') && <label className="reels-check"><input type="checkbox" checked={usesHours}
        onChange={event => update(event.target.checked ? {fromTime: '09:00', throughTime: '23:00'}
          : {fromTime: undefined, throughTime: undefined})}/> Limit to session hours</label>}
      {usesHours && <div className="reels-fields">
        <label>Start time<input type="time" required value={startTime} onChange={event => update({fromTime: event.target.value})}/></label>
        <label>End time<input type="time" required value={endTime} onChange={event => update({throughTime: event.target.value})}/></label>
        <p className="reels-help">{draft.period === 'session' ? 'Choose Custom for an overnight session.' : 'For overnight, set the end date to the next day.'}</p>
      </div>}
      <label>Reel title<input maxLength={72} value={draft.title} placeholder={fallbackTitle}
        onChange={event => update({title: event.target.value})}/></label>
      {includeChildSources && <label className="reels-check"><input type="checkbox" checked={useChildren}
        onChange={event => update({includeChildren: event.target.checked ? undefined : false})}/> Include connected Macs</label>}
      <label>Filter by player<input value={draft.players} placeholder="Separate handles with commas"
        onChange={event => update({players: event.target.value})}/></label>
      {Boolean(schedule?.players.length) && <button type="button" className="text-button"
        onClick={() => update({players: schedule?.players.join(', ') ?? ''})}>Use saved players</button>}
      <p className="reels-help">Dates use {timeZone}.</p>
    </details>

    <div className="reels-build-footer">
      <span>Uses the standard Arena edit</span>
      <button type="submit" className="primary-button" disabled={busy || !canBuild}>
        <Film size={16}/> {busy ? 'Queuing…' : 'Build reel'}
      </button>
    </div>
  </form>;
}
