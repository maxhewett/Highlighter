import { useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { Crop, Download, Film, ListVideo, LoaderCircle, Play, RotateCcw, Scissors, Settings2, SkipForward, Trash2 } from 'lucide-react';
import { bytes, calibrationURL, cueNames, duration, featuredReels, gameMode, gameModeEvidence, jobPreviewURL, mediaURL, recordingTitle, reelPosterURL, reelURL, request, thumbURL } from './api';
import type { ArenyzeSettings, FinalsRoster, HighlightCounts, HighlightRemovalAction, HUDCue, Job, RankedPlayerLookup, RankedPlayerSnapshot, Recording, ReelEndReason, ReelReport, ScanRange } from './api';
import { HighlightBadges, StreakBadges } from './HighlightBadges';
import { DeathReview, MatchReviewPanel } from './MatchReview';
import { PlaybackEventIcon, VideoPlayer } from './VideoPlayer';
import { PlaybackDetails, PlaybackFile, PlaybackPanel } from './PlaybackDetails';
import { playbackTimeline } from './playback-events';
import { ReelProcessing, processingTitle } from './ReelProcessing';
import { DiscordReelButton } from './Publishing';
import { hudHandle, lookupChoices, PlayerLookupField } from './PlayerLookupField';
import './highlights.css';

type WorkspaceProps = {
  recordings: Recording[];
  jobs: Job[];
  canManage: boolean;
  recordingID: string | null;
  onSelect: (id: string) => void;
  refresh: () => Promise<void>;
};

export function Highlights({ recordings, jobs, canManage, recordingID, onSelect, refresh }: WorkspaceProps) {
  const [roster, setRoster] = useState<FinalsRoster>();
  const [rosterError, setRosterError] = useState('');
  useEffect(() => {
    if (!canManage) return;
    const abort = new AbortController();
    request<FinalsRoster>('settings/finals-roster', 'GET', undefined, abort.signal).then(setRoster)
      .catch(reason => { if (!abort.signal.aborted) setRosterError(String(reason)); });
    return () => abort.abort();
  }, [canManage]);
  const eligible = recordings.filter(item => item.state === 'ready' && item.game === 'the-finals');
  const reels = jobs.filter(job => job.type === 'highlightReel' && !job.reelRemovedAt);
  const withReels = featuredReels(reels);
  const current = eligible.find(item => item.id === recordingID)
    ?? eligible.find(item => withReels.has(item.id)) ?? eligible.find(item => !item.highlightProcessingSkipped) ?? eligible[0];
  if (!current) {
    return <div className="empty"><Scissors size={32}/><h3>No recordings to analyze yet</h3>
      <p>Add a THE FINALS recording to a watched folder.</p></div>;
  }
  return <div className="highlights-workspace">
    {eligible.length > 1 && <label className="reel-source-picker">Recording
      <select value={current.id} onChange={event => onSelect(event.target.value)}>
        {eligible.map(item => <option key={item.id} value={item.id}>{withReels.get(item.id)?.reelTitle ?? recordingTitle(item)}</option>)}
      </select>
    </label>}
    <aside className="reel-library" aria-label="Recordings">
      {eligible.map(item => {
        const job = reels.find(candidate => candidate.recordingID === item.id);
        const reel = withReels.get(item.id);
        const cover = (job && jobPreviewURL(job)) ?? (reel?.reelPosterTime !== undefined ? reelPosterURL(reel.id) : undefined);
        const original = item.thumbnail ? thumbURL(item.id) : undefined;
        return <button key={item.id} type="button" className="reel-recording"
          aria-pressed={item.id === current.id} onClick={() => onSelect(item.id)}>
          {cover || original ? <img src={cover ?? original} alt=""
            onError={event => { if (original && event.currentTarget.getAttribute('src') !== original) event.currentTarget.src = original; }}/> : <Film size={26}/>}
          <span><strong>{reel?.reelTitle ?? recordingTitle(item)}</strong>
            {item.highlightProcessingSkipped ? <small>Processing skipped</small>
              : (!reel || job?.state !== 'completed') && <small>{job ? jobState(job) : 'Ready to analyze'}</small>}
            <HighlightBadges counts={reel?.highlightCounts}/>
          </span>
        </button>;
      })}
    </aside>
    <ReelWorkspace key={current.id} recording={current}
      jobs={reels.filter(job => job.recordingID === current.id)} featuredID={withReels.get(current.id)?.id}
      savedPlayers={canManage ? roster?.lookupIDs ?? [] : []} rosterError={rosterError} refresh={refresh}/>
  </div>;
}

function jobState(job: Job) {
  if (job.state === 'running') return processingTitle(job);
  if (job.state === 'completed') {
    if (job.reelOutcome === 'exported') return 'MP4 ready';
    if (job.reelOutcome === 'noEligibleCues') return 'No reel generated';
    return 'Analysis complete';
  }
  if (job.state === 'failed') return 'Job failed';
  if (job.state === 'cancelled') return 'Cancelled';
  return 'Queued';
}

function ReelWorkspace({ recording, jobs, featuredID, savedPlayers, rosterError, refresh }: {
  recording: Recording; jobs: Job[]; featuredID?: string; savedPlayers: string[]; rosterError: string; refresh: () => Promise<void>;
}) {
  const active = jobs.find(job => job.state === 'queued' || job.state === 'running');
  const completed = jobs.filter(job => job.state === 'completed');
  const [historyID, setHistoryID] = useState('');
  const selectedID = completed.find(job => job.id === historyID)?.id ?? featuredID ?? completed[0]?.id;
  const [report, setReport] = useState<ReelReport | null>(null);
  const [reportError, setReportError] = useState('');
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [scope, setScope] = useState<'entire' | 'range'>('entire');
  const [start, setStart] = useState('0');
  const [end, setEnd] = useState(String(Math.floor((recording.metadata?.duration ?? 0) * 1000) / 1000));
  const [rescan, setRescan] = useState(false);
  const [builderOpen, setBuilderOpen] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState<ReelReport>();
  const [deleteError, setDeleteError] = useState('');
  const skipped = recording.highlightProcessingSkipped === true;
  const latest = jobs[0];

  useEffect(() => {
    if (!selectedID) return;
    const abort = new AbortController();
    setReportError('');
    request<ReelReport>(`reels/${selectedID}`, 'GET', undefined, abort.signal)
      .then(setReport)
      .catch(reason => { if (!abort.signal.aborted) setReportError(String(reason)); });
    return () => abort.abort();
  }, [selectedID]);

  async function run(path: string, body?: {range?: ScanRange; analysisSourceID?: string; rescan?: boolean}, selectResult = false) {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      const result = await request<Job>(path, 'POST', body);
      if (selectResult) setHistoryID(result.id);
      if (selectResult && result.state === 'completed' && result.reelOutcome === 'noEligibleCues') {
        setNotice('No play matched your current settings in this saved scan. Earlier versions are still available.');
      }
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  async function remove(result: ReelReport, after: HighlightRemovalAction) {
    setBusy(true);
    setError('');
    setNotice('');
    setDeleteError('');
    try {
      await request<void>(`reels/${result.jobID}?after=${after}`, 'DELETE');
      setHistoryID('');
      setRescan(false);
      await refresh();
      setDeleteTarget(undefined);
      setNotice(after === 'reprocess' ? 'Deleted. Reprocessing queued with your current settings.'
        : after === 'skip' ? 'Deleted. Processing is skipped for this recording.' : 'Deleted from Highlights.');
    } catch (reason) {
      setDeleteError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  async function setSkipped(value: boolean) {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      await request<Recording>(`recordings/${recording.id}/highlight-processing`, 'PUT', {skipped: value});
      await refresh();
      setNotice(value ? 'Highlight processing skipped.' : 'Highlight processing resumed. You can build a reel from this recording.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  const visibleReport = report?.jobID === selectedID ? report : null;
  const playerHints = Array.from(new Set(visibleReport?.cues.flatMap(cue =>
    cue.perspective === 'firstPerson' && cue.player ? [cue.player] : []) ?? [])).slice(0, 6);
  const rankedHints = Array.from(new Set(visibleReport?.cues.flatMap(cue =>
    cue.player && cue.perspective !== 'unknown' ? [cue.player] : []) ?? [])).slice(0, 24);
  const buildForm = <form className="reel-form" onSubmit={event => {
      event.preventDefault();
      const range = scope === 'range' ? {start: Number(start), end: Number(end)} : undefined;
      if (range && (start === '' || end === '' || range.end <= range.start)) {
        setError('Choose an end time after the start time.');
        return;
      }
      const selectedScope = completed.find(job => job.id === visibleReport?.jobID)?.scanRange;
      const sameScope = range?.start === selectedScope?.start && range?.end === selectedScope?.end;
      const source = !rescan && sameScope ? visibleReport?.jobID : undefined;
      void run(`recordings/${recording.id}/reels`, source ? {analysisSourceID: source} : {range, rescan}, true);
    }}>
      <label>Analyze
        <select value={scope} onChange={event => setScope(event.target.value === 'range' ? 'range' : 'entire')}>
          <option value="entire">Entire recording</option>
          <option value="range">Time range</option>
        </select>
      </label>
      {scope === 'range' && <>
        <label>Start (seconds)<input type="number" min={0} step="0.001" required value={start} onChange={event => setStart(event.target.value)}/></label>
        <label>End (seconds)<input type="number" min={0.001} max={recording.metadata?.duration} step="0.001" required value={end} onChange={event => setEnd(event.target.value)}/></label>
      </>}
      <label className="daily-check"><input type="checkbox" checked={rescan}
        onChange={event => setRescan(event.target.checked)}/> Scan the source video again</label>
      <button type="submit" className="primary-button" disabled={busy}>{visibleReport ? <RotateCcw size={15}/> : <Scissors size={15}/>}
        {visibleReport ? 'Build new version' : 'Build highlight reel'}</button>
    </form>;
  const tools = <>
    {completed.length > 1 && <label className="reel-run-picker daily-history">Saved highlight versions
      <select value={selectedID ?? ''} onChange={event => {
        setHistoryID(event.target.value);
        const range = completed.find(job => job.id === event.target.value)?.scanRange;
        setScope(range ? 'range' : 'entire');
        if (range) { setStart(String(range.start)); setEnd(String(range.end)); }
      }}>
        {completed.map((job, index) => <option key={job.id} value={job.id}>
          {index === 0 ? 'Latest · ' : ''}{jobState(job)} · {job.scanRange
            ? `${duration(job.scanRange.start)}–${duration(job.scanRange.end)}` : 'Entire recording'} · {new Date(job.createdAt).toLocaleString()}
        </option>)}
      </select>
    </label>}
    {!active && !skipped && <details className="reel-tools" open={builderOpen || !visibleReport?.artifact}
      onToggle={event => setBuilderOpen(event.currentTarget.open)}>
      <summary>{visibleReport ? 'Build another version' : 'Build highlights'}</summary>
      <div className="reel-tools-body">
        <p className="reel-hint">{recordingTitle(recording)}
          {gameMode(recording) && <span title={gameModeEvidence(recording)}> · {gameMode(recording)}</span>}</p>
        <p className="reel-hint">Rebuild with your current <a href="#settings?section=highlights">highlight settings</a>. A saved scan is reused when available.</p>
        {buildForm}
        <button type="button" className="text-button" disabled={busy}
          onClick={() => void setSkipped(true)}><SkipForward size={15}/> Skip processing for this recording</button>
      </div>
    </details>}
    {rosterError && <p role="alert">Saved players could not load. {rosterError}</p>}
    <MatchReviewPanel recording={recording} playerHints={playerHints} savedPlayers={savedPlayers}/>
    <RankedOverlays recording={recording} hudNames={rankedHints} savedPlayers={savedPlayers} refresh={refresh}/>
  </>;
  return <section className="reel-workspace" aria-label={`Highlights for ${recordingTitle(recording)}`}>
    {reportError && <div className="error" role="alert">{reportError}</div>}
    {skipped && <div className="reel-skip-status">
      <div><strong><SkipForward size={16}/> Processing skipped</strong><a href="#settings?section=highlights&focus=skipped">Manage skipped recordings</a></div>
      <button type="button" className="secondary-button" disabled={busy} onClick={() => void setSkipped(false)}>Resume processing</button>
    </div>}
    {active && <div className="reel-progress">
      <div className="reel-progress-title"><LoaderCircle size={17} className={active.state === 'running' ? 'spin' : ''}/>
        <strong>{jobState(active)}</strong>
        <button className="secondary-button" disabled={busy} onClick={() => void run(`jobs/${active.id}/cancel`)}>Cancel</button>
      </div>
      {active.state === 'running' && <ReelProcessing job={active} showPreview showTitle={false}/>}
    </div>}
    {error && <div className="error" role="alert">{error}</div>}
    {notice && <p className="reel-hint" role="status">{notice}</p>}
    {!skipped && (latest?.state === 'failed' || latest?.state === 'cancelled') && <div className="reel-failure">
      <p>{latest.error ?? jobState(latest)}</p>
      <button type="button" className="secondary-button" disabled={busy} onClick={() => void run(`jobs/${latest.id}/retry`)}>{latest.renderReady ? 'Retry save' : 'Retry'}</button>
    </div>}
    {visibleReport ? <ReelResult key={visibleReport.jobID} recording={recording} report={visibleReport}
      counts={completed.find(job => job.id === visibleReport.jobID)?.highlightCounts} busy={busy} tools={tools}
      onDelete={() => { setDeleteError(''); setDeleteTarget(visibleReport); }}/>
      : <>
        {selectedID && !reportError ? <p className="reel-hint" role="status">Opening reel…</p>
          : <div className="reel-heading"><div><h2>{recordingTitle(recording)}</h2>
            <p>{recording.metadata ? `${duration(recording.metadata.duration)} · ${recording.metadata.height}p original` : 'Original recording'}</p>
          </div></div>}
        <PlaybackDetails><HighlightTools>{tools}</HighlightTools></PlaybackDetails>
      </>}
    {deleteTarget && <DeleteHighlightDialog report={deleteTarget} busy={busy} error={deleteError}
      processing={active?.state} skipped={skipped} close={() => setDeleteTarget(undefined)}
      confirm={after => void remove(deleteTarget, after)}/>}
  </section>;
}

function HighlightTools({children}: {children: ReactNode}) {
  return <PlaybackPanel title="Manage highlight" icon={<Settings2 size={16}/>}>
    <div className="playback-panel-body playback-support">{children}</div>
  </PlaybackPanel>;
}

function DeleteHighlightDialog({report, busy, error, processing, skipped, close, confirm}: {
  report: ReelReport; busy: boolean; error: string; processing?: Job['state']; skipped: boolean;
  close: () => void; confirm: (action: HighlightRemovalAction) => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const element = dialog.current;
    if (element && !element.open) element.showModal();
  }, []);
  return <dialog ref={dialog} className="delete-highlight-dialog" aria-labelledby="delete-highlight-title"
    onCancel={event => { event.preventDefault(); if (!busy) close(); }}>
    <h2 id="delete-highlight-title">{report.artifact ? 'Delete this highlight?' : 'Delete this result?'}</h2>
    <p>Removes this version from Highlighter. The original recording and any exported MP4 stay on disk.</p>
    <div className="delete-highlight-choices">
      <button className="secondary-button" type="button" disabled={busy || Boolean(processing)}
        onClick={() => confirm('reprocess')}><RotateCcw size={17}/><span><strong>Delete and reprocess</strong>
          <small>{skipped ? 'Resume processing and rebuild this version.' : 'Rebuild this version with your current highlight settings.'}</small></span></button>
      <button className="secondary-button" type="button" disabled={busy || processing === 'running'}
        onClick={() => confirm('skip')}><SkipForward size={17}/><span><strong>Delete and skip</strong>
          <small>{processing === 'queued' ? 'Cancel the queued build and skip future processing.' : 'Skip future highlight processing for this recording.'}</small></span></button>
    </div>
    {processing === 'running' && <p>Finish or cancel the running build to reprocess or skip.</p>}
    {error && <p className="media-error" role="alert">{error}</p>}
    <div className="delete-highlight-footer">
      <button className="secondary-button" type="button" autoFocus disabled={busy} onClick={close}>Cancel</button>
      <button className="primary-button" type="button" disabled={busy} onClick={() => confirm('delete')}>
        <Trash2 size={16}/> {report.artifact ? 'Delete highlight' : 'Delete result'}
      </button>
    </div>
  </dialog>;
}

function RankedOverlays({ recording, hudNames, savedPlayers, refresh }: {
  recording: Recording; hudNames: string[]; savedPlayers: string[]; refresh: () => Promise<void>;
}) {
  const [hudName, setHUDName] = useState('');
  const [player, setPlayer] = useState<string>();
  const [score, setScore] = useState('');
  const [league, setLeague] = useState('');
  const [feedback, setFeedback] = useState('');
  const [saving, setSaving] = useState(false);
  const [lookingUp, setLookingUp] = useState(false);
  const [lookupAvailable, setLookupAvailable] = useState(false);
  const [manual, setManual] = useState(false);
  const [profile, setProfile] = useState<RankedPlayerLookup>();
  useEffect(() => {
    const abort = new AbortController();
    void Promise.allSettled(['settings/finals-id', 'settings/arenyze'].map(route =>
      request<ArenyzeSettings>(route, 'GET', undefined, abort.signal))).then(results => {
      if (!abort.signal.aborted) setLookupAvailable(results.some(result => result.status === 'fulfilled' && result.value.lookupAvailable));
    });
    return () => abort.abort();
  }, []);
  const snapshots = recording.rankedPlayers ?? [];
  const choices = lookupChoices([...savedPlayers, ...snapshots.map(item => item.embarkID)], [recording.player], hudNames);
  const embarkID = player ?? choices.preferred;
  const path = `recordings/${recording.id}/ranked-players`;

  async function save(snapshot: RankedPlayerSnapshot | string) {
    setSaving(true);
    setFeedback('');
    try {
      if (typeof snapshot === 'string') {
        await request<Recording>(`${path}?name=${encodeURIComponent(snapshot)}`, 'DELETE');
      } else {
        await request<Recording>(path, 'PUT', snapshot);
      }
      await refresh();
      setFeedback('Saved to the recording.');
      return true;
    } catch (error) {
      setFeedback(String(error));
      return false;
    } finally {
      setSaving(false);
    }
  }

  async function lookUpRank() {
    setLookingUp(true);
    setFeedback('');
    try {
      const profile = await request<RankedPlayerLookup>(path + '/lookup', 'POST', {embarkID});
      setProfile(profile);
      setManual(false);
      setHUDName(hudNames.find(name => name.toLowerCase() === hudHandle(profile.embarkID).toLowerCase()) ?? hudHandle(profile.embarkID));
      setScore(profile.score === undefined ? '' : String(profile.score));
      setLeague(profile.league ?? '');
      setFeedback(profile.score === undefined ? 'No current ranked score was available for this player.' :
        'Confirm the HUD name before saving.');
    } catch (error) {
      setFeedback(String(error));
    } finally {
      setLookingUp(false);
    }
  }

  return <details className="match-review ranked-overlays">
    <summary>Ranked players{snapshots.length ? ` · ${snapshots.length} saved` : ''}</summary>
    {snapshots.length > 0 && <ul>{snapshots.map(item => <li key={item.hudName}>
      <div><strong>{item.hudName} · {item.score.toLocaleString('en-NZ')} RS</strong>
        <small>{[item.embarkID, item.league].filter(Boolean).join(' · ')}
          {item.source === 'finalsID' && <> · <a href="https://finals.id/" target="_blank" rel="noreferrer">finals.id</a></>}</small></div>
      <button type="button" className="secondary-button" disabled={saving}
        onClick={() => void save(item.hudName)}>Remove</button>
    </li>)}</ul>}
    {lookupAvailable && <form className="reel-form" onSubmit={event => { event.preventDefault(); void lookUpRank(); }}>
      <PlayerLookupField ids={choices.ids} value={embarkID} onChange={value => {
        setPlayer(value); setProfile(undefined); setScore(''); setLeague(''); setFeedback('');
      }} disabled={saving || lookingUp}/>
      <button type="submit" className="secondary-button" disabled={saving || lookingUp || !embarkID.trim()}>
        {lookingUp ? 'Looking up…' : 'Look up rank'}
      </button>
    </form>}
    <datalist id="ranked-hud-players">{hudNames.map(name => <option key={name} value={name}/>)}</datalist>
    {(profile?.score !== undefined || manual) && <form className="reel-form" onSubmit={event => {
      event.preventDefault();
      const data = new FormData(event.currentTarget);
      const id = manual ? String(data.get('ranked-embark-id') ?? '') : profile?.embarkID ?? embarkID;
      void save({hudName, embarkID: id, score: Number(score), league: league || undefined, source: manual ? undefined : profile?.source})
        .then(saved => {
          if (saved) { setHUDName(''); setScore(''); setLeague(''); setProfile(undefined); setManual(false); }
        });
    }}>
      <label>HUD name<input required list="ranked-hud-players" value={hudName} maxLength={80} onChange={e => setHUDName(e.target.value)}/></label>
      {manual ? <>
        <label>Embark ID<input name="ranked-embark-id" required defaultValue={embarkID} placeholder="Name#1234" maxLength={80}/></label>
        <label>Ranked score<input required type="number" min={0} max={999999999} step={1} value={score}
          onChange={e => setScore(e.target.value)}/></label>
        <label>League<input value={league} maxLength={48} onChange={e => setLeague(e.target.value)}/></label>
      </> : <span>{Number(score).toLocaleString('en-NZ')} RS{league && ` · ${league}`}
        {profile?.source === 'finalsID' && <> · <a href="https://finals.id/" target="_blank" rel="noreferrer">finals.id</a></>}</span>}
      <button type="submit" className="secondary-button" disabled={saving || lookingUp}>Save rank</button>
    </form>}
    <button type="button" className="text-button" onClick={() => setManual(value => !value)}>
      {manual ? 'Close manual entry' : 'Enter rank manually'}
    </button>
    {!lookupAvailable && <p><a href="#settings?section=integrations">Set up ranked lookup in Settings</a></p>}
    {feedback && <p role="status">{feedback}</p>}
  </details>;
}

function ReelResult({ recording, report, counts, busy, tools, onDelete }: {
  recording: Recording; report: ReelReport; counts?: HighlightCounts; busy: boolean; tools: ReactNode; onDelete: () => void;
}) {
  const [source, setSource] = useState(!report.artifact);
  const player = useRef<HTMLVideoElement>(null);
  const playerSlot = useRef<HTMLDivElement>(null);
  const seek = useRef<{second: number; original: boolean} | null>(null);
  const included = new Set(report.cues.filter(cue =>
    report.segments.some(segment => cue.firstSeen >= segment.start && cue.firstSeen < segment.end && segment.cues.includes(cue.id)))
    .map(cue => cue.id));
  const artifact = report.artifact;
  const cuesByID = new Map(report.cues.map(cue => [cue.id, cue]));
  const {starts: playStarts, markers: editMarkers} = playbackTimeline(report.segments.map(segment => ({
    ...segment,
    activity: segment.activity ?? segment.cues.flatMap(id => {
      const cue = cuesByID.get(id);
      return cue ? [{time: cue.firstSeen, kind: cue.kind}] : [];
    }),
  })));
  const sourceMarkers = report.cues.filter(cue => cue.kind === 'death' ? cue.samples >= 2 : cue.kind !== 'revivePrompt' &&
    ((cue.cashGain !== undefined && cue.ocrConfidence >= 0.8) || (cue.samples >= 2 &&
      (cue.perspective === 'spectator' ? Boolean(cue.player) : !cue.deathOverlay))))
    .map(cue => ({id: cue.id, kind: cue.kind, time: cue.firstSeen}));

  function jumpTo(second: number, original: boolean) {
    const video = player.current;
    if (source === original && video && video.readyState >= 1) {
      video.currentTime = second;
      seek.current = null;
    } else {
      seek.current = {second, original};
      setSource(original);
    }
    playerSlot.current?.scrollIntoView({
      block: 'nearest', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth',
    });
  }

  const seekOriginal = (second: number) => jumpTo(second, true);

  return <div className="reel-result">
    <div className="reel-result-title">
      <div><h2>{artifact ? report.identity?.headline ?? 'Highlight reel' : 'No reel generated'}</h2>
        {artifact && report.identity && <p>{report.identity.mode} · {report.identity.date}</p>}
        <p>{artifact ? `${duration(artifact.duration)} · ${artifact.height}p · ${bytes(artifact.fileSize)}`
          : <>No play met the selection rules. The scan was saved. You can adjust the rules in <a href="#settings?section=highlights">Settings</a>.</>}</p>
        <HighlightBadges counts={counts}/>
      </div>
    </div>
    {artifact && <div className="reel-actions">
      <div className="reel-mode" role="group" aria-label="Playback source">
        <button className="secondary-button" type="button" aria-pressed={!source} onClick={() => { seek.current = null; setSource(false); }}>Highlight reel</button>
        <button className="secondary-button" type="button" aria-pressed={source} onClick={() => { seek.current = null; setSource(true); }}>Original</button>
      </div>
      <div className="reel-downloads">
        <DiscordReelButton reelID={report.jobID}/>
        <a className="primary-button" href={reelURL(report.jobID, true)} aria-label="Download MP4"><Download size={16}/> Download</a>
      </div>
    </div>}
    {(source || artifact) && <div ref={playerSlot} className="reel-player-slot"><VideoPlayer key={source ? 'source' : 'reel'} videoRef={player}
      label={source ? 'Original recording' : 'Highlight reel'} playStarts={source ? undefined : playStarts}
      markers={source ? sourceMarkers : editMarkers}
      src={source ? mediaURL(recording.id) : reelURL(report.jobID)}
      poster={source ? recording.thumbnail ? thumbURL(recording.id) : undefined :
        report.posterTime !== undefined ? reelPosterURL(report.jobID) : undefined}
      onLoadedMetadata={event => {
        if (seek.current?.original === source) {
          event.currentTarget.currentTime = seek.current.second;
          seek.current = null;
        }
      }}/></div>}
    <PlaybackDetails sidebar={<>
      <HighlightTools>{tools}
        <button className="text-button reel-delete-button" type="button" disabled={busy} onClick={onDelete}>
          <Trash2 size={15}/> {artifact ? 'Delete highlight' : 'Delete result'}
        </button>
      </HighlightTools>
      {artifact?.savedPath && <PlaybackFile path={artifact.savedPath}/>}
    </>}>
      <PlayList report={report} seekOriginal={seekOriginal} playStarts={playStarts} seekReel={second => jumpTo(second, false)}/>
      <PlaybackPanel title="Analysis">
      <div className="playback-panel-body playback-support">
      <DeathReview report={report} seekOriginal={seekOriginal}/>
      <details className="reel-evidence">
      <summary>Detected HUD events <span className="playback-panel-count">· {report.cues.length}</span></summary>
      <p>Analyzed {duration(report.range.start)}–{duration(report.range.end)} in {report.scanSeconds.toFixed(1)} s with detector v{report.detectorVersion}.
        The detector uses repeated readings for player tags and team cash changes.</p>
      {report.cues.length > 0 && <ul>{report.cues.map(cue => <li key={cue.id}>
        <button type="button" className="secondary-button" onClick={() => seekOriginal(cue.firstSeen)}
          aria-label={`Jump to ${cueNames[cue.kind]} at ${duration(cue.firstSeen)}`}><Play size={13}/>{duration(cue.firstSeen)}</button>
        <div><strong>{cueNames[cue.kind]}</strong>
          {cue.player && <small>{cue.perspective === 'spectator' ? 'Spectating ' : ''}{cue.player}</small>}
          {cue.cashGain && <small>Team score +${cue.cashGain.toLocaleString('en-US')}</small>}
          <small>{cue.evidence}</small></div>
        <span className="reel-cue-status">{included.has(cue.id) ? 'In reel'
          : cue.kind === 'revivePrompt' ? 'Interaction prompt'
            : cue.perspective === 'spectator' ? 'Spectator HUD'
            : cue.deathOverlay ? 'Death card visible' : cue.samples < 2 ? 'Single reading' : 'Outside reel'}</span>
        <a className="icon-button" href={calibrationURL(recording.id, cue.firstSeen)}
          aria-label={`Inspect ${cueNames[cue.kind]} in calibration`} title="Inspect frame in calibration"><Crop size={16}/></a>
      </li>)}</ul>}
      </details>
      </div>
      </PlaybackPanel>
    </PlaybackDetails>
  </div>;
}


const endLabels: Record<ReelEndReason, string> = {
  activityGap: 'Gap in HUD activity', deathCard: 'Death card', perspectiveChange: 'View change',
  editorLimit: 'Play length limit', scanEnd: 'End of scan', quietAudio: 'Audio lull',
};

function PlayList({report, seekOriginal, playStarts, seekReel}: {
  report: ReelReport; seekOriginal: (second: number) => void; playStarts: number[]; seekReel: (second: number) => void;
}) {
  if (!report.segments.length) return null;
  const cues = new Map(report.cues.map(cue => [cue.id, cue]));
  return <PlaybackPanel title="Plays in this highlight" icon={<ListVideo size={17}/>}
    aside={<span className="playback-panel-count">{report.segments.length} {report.segments.length === 1 ? 'play' : 'plays'}</span>}>
    <ol className="playback-chapters">{report.segments.map((segment, index) => {
      const counts = new Map<HUDCue['kind'], number>();
      const stats = segment.caption?.play;
      for (const id of segment.cues) {
        const cue = cues.get(id);
        if (cue && cue.firstSeen >= segment.start && cue.firstSeen < segment.end) {
          counts.set(cue.kind, (counts.get(cue.kind) ?? 0) + 1);
        }
      }
      const time = duration(report.artifact ? playStarts[index] : segment.start);
      return <li key={segment.start}>
        <button type="button" className="secondary-button playback-chapter-time"
          onClick={() => report.artifact ? seekReel(playStarts[index]) : seekOriginal(segment.start)}
          aria-label={`Jump to play ${index + 1} at ${time}`}><Play size={13}/>{time}</button>
        <div className="playback-chapter-heading"><strong title={segment.endReason ? endLabels[segment.endReason] : undefined}>
          {segment.caption?.story?.title ?? `Play ${index + 1}`}</strong>
          <div className="playback-chapter-events">
            {Array.from(counts, ([kind, count]) => <span key={kind} title={`${count} × ${cueNames[kind]}`}
              role="img" aria-label={`${count} × ${cueNames[kind]}`}><PlaybackEventIcon kind={kind} size={14}/>{count}</span>)}
          {segment.streak && <StreakBadges streak={segment.streak}/>}
          </div>
          {segment.caption?.player && (segment.caption.perspective === 'spectator' || !segment.caption.story) &&
            <small>{segment.caption.perspective === 'spectator' ? 'Spectating ' : ''}{segment.caption.player}</small>}
          {segment.caption?.cashoutSequence && <small>Steal attempt {duration(segment.caption.cashoutSequence.contest.start)}–{duration(segment.caption.cashoutSequence.contest.end)} in source</small>}
          {segment.caption?.cashoutSequence?.teamStealCall !== undefined && <small>Earlier team steal announced at {duration(segment.caption.cashoutSequence.teamStealCall)}</small>}
          {stats?.teamCashGain !== undefined && <small>Team gained +${stats.teamCashGain.toLocaleString('en-NZ')}</small>}
          {stats?.roundSecondsRemaining !== undefined && <small>Round clock {duration(stats.roundSecondsRemaining)}</small>}
        </div>
        {report.artifact && <button type="button" className="text-button playback-chapter-link" onClick={() => seekOriginal(segment.start)}
          aria-label={`Jump to play ${index + 1} in original at ${duration(segment.start)}`}>Original</button>}
      </li>;
    })}</ol>
  </PlaybackPanel>;
}
