import { useCallback, useEffect, useRef, useState } from 'react';
import { Film, RotateCcw, X } from 'lucide-react';
import { duration, request } from './api';
import type { ChildRecordingPage, InstanceChild, RecordingRecheckResult, SharedRecording, SharedRecordingDetail } from './api';
import { CopyLogs, DiagnosticList } from './Diagnostics';
import { PeerJobStatus } from './Troubleshooting';
import { VideoPlayer } from './VideoPlayer';

const childPath = (id: string) => `instances/${encodeURIComponent(id)}`;

export function useConnectedLibrary(enabled: boolean) {
  const [peers, setPeers] = useState<ChildRecordingPage[]>([]);
  const [problem, setProblem] = useState('');

  const refresh = useCallback(async (signal?: AbortSignal, preserveOlder = false) => {
    try {
      const updated = await request<ChildRecordingPage[]>('instances/recordings', 'GET', undefined, signal);
      if (signal?.aborted) return;
      setPeers(previous => updated.map(peer => {
        const before = previous.find(entry => entry.child.id === peer.child.id)?.page;
        if (!preserveOlder || !before || before.recordings.length <= 60 || !peer.page) return peer;
        const ids = new Set(peer.page.recordings.map(recording => recording.id));
        return {...peer, page: {recordings: [...peer.page.recordings, ...before.recordings.filter(recording => !ids.has(recording.id))],
          next: before.next}};
      }));
      setProblem('');
    } catch (error) {
      if (!signal?.aborted) setProblem(String(error));
    }
  }, []);

  useEffect(() => {
    if (!enabled) return;
    const abort = new AbortController();
    void refresh(abort.signal);
    return () => abort.abort();
  }, [enabled, refresh]);

  const checking = enabled && peers.some(peer => peer.page?.recordings.slice(0, 60).some(
    recording => recording.highlightState === 'queued' || recording.highlightState === 'running'));
  useEffect(() => {
    if (!checking) return;
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    async function poll() {
      if (!document.hidden) await refresh(abort.signal, true);
      if (!abort.signal.aborted) timer = setTimeout(() => void poll(), 10_000);
    }
    timer = setTimeout(() => void poll(), 10_000);
    return () => { abort.abort(); clearTimeout(timer); };
  }, [checking, refresh]);

  async function older(peer: ChildRecordingPage) {
    if (!peer.page?.next) return;
    try {
      const next = await request<ChildRecordingPage>(childPath(peer.child.id) + '/recordings?before=' + peer.page.next);
      setPeers(current => current.map(item => {
        if (item.child.id !== peer.child.id || item.page?.next !== peer.page?.next) return item;
        const earlier = item.page?.recordings ?? [];
        const seen = new Set(earlier.map(recording => recording.id));
        const additional = (next.page?.recordings ?? []).filter(recording => !seen.has(recording.id));
        return {...next, page: {recordings: [...earlier, ...additional], next: next.page?.next}};
      }));
      setProblem('');
    } catch (error) {
      setProblem(String(error));
    }
  }

  function queued(childID: string, recordingID: string) {
    setPeers(current => current.map(peer => {
      if (peer.child.id !== childID || !peer.page) return peer;
      return {...peer, page: {...peer.page, recordings: peer.page.recordings.map(recording =>
        recording.id === recordingID ? {...recording, highlightState: 'queued'} : recording)}};
    }));
  }

  const updateRecording = useCallback((childID: string, recording: SharedRecording) => {
    setPeers(current => current.map(peer => {
      if (peer.child.id !== childID || !peer.page) return peer;
      return {...peer, page: {...peer.page, recordings: peer.page.recordings.map(row => row.id === recording.id ? recording : row)}};
    }));
  }, []);

  return {peers: enabled ? peers : [], problem: enabled ? problem : '', refresh, older, queued, updateRecording};
}

function recheckSummary(result: RecordingRecheckResult) {
  const counts = [
    result.queued ? `${result.queued} queued` : '',
    result.alreadyQueued ? `${result.alreadyQueued} already in progress` : '',
    result.skipped ? `${result.skipped} skipped` : '',
    result.unavailable ? `${result.unavailable} unavailable` : '',
  ].filter(Boolean);
  return counts.join(' · ') || 'No recordings on that date.';
}

function yesterday() {
  const date = new Date();
  date.setDate(date.getDate() - 1);
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
}

export function LibraryActions({peers, refresh, refreshLocal, includeChildren}: {
  peers: ChildRecordingPage[]; refresh: () => Promise<void>; refreshLocal: () => Promise<void>; includeChildren: boolean;
}) {
  const [day, setDay] = useState(yesterday);
  const [source, setSource] = useState('local');
  const [busy, setBusy] = useState(false);
  const [results, setResults] = useState<{id: string; name: string; message: string; error?: boolean}[]>([]);
  const targets = [{id: 'local', name: 'This Mac'}, ...peers.map(peer => peer.child)];
  const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;

  async function run(action: 'recheck' | 'scan') {
    setBusy(true);
    setResults([]);
    const selected = targets.filter(target => source === 'all' || target.id === source);
    const outcomes = await Promise.all(selected.map(async target => {
      const prefix = target.id === 'local' ? '' : childPath(target.id) + '/';
      try {
        if (action === 'scan') {
          await request(prefix + 'scan', 'POST');
          return {...target, message: 'Folder scan requested.'};
        }
        const result = await request<RecordingRecheckResult>(prefix + (target.id === 'local' ? 'library/' : '') + 'recheck-day',
          'POST', {day, timeZone});
        return {...target, message: recheckSummary(result)};
      } catch (reason) {
        return {...target, message: String(reason), error: true};
      }
    }));
    setResults(outcomes);
    await Promise.allSettled([refreshLocal(), ...(includeChildren ? [refresh()] : [])]);
    setBusy(false);
  }

  return <details className="library-source-actions">
    <summary className="secondary-button"><RotateCcw size={15}/> Scan and recheck</summary>
    <form className="clip-destination-form" onSubmit={event => {event.preventDefault(); void run('recheck');}}>
      <label>Source<select value={source} disabled={busy} onChange={event => setSource(event.target.value)}>
        {targets.length > 1 && <option value="all">All Macs</option>}
        {targets.map(target => <option key={target.id} value={target.id}>{target.name}</option>)}
      </select></label>
      <label>Recording date<input type="date" required value={day} disabled={busy} onChange={event => setDay(event.target.value)}/></label>
      <div className="settings-actions">
        <button className="primary-button" type="submit" disabled={busy || !day}>Recheck highlights</button>
        <button className="secondary-button" type="button" disabled={busy} onClick={() => void run('scan')}>Scan watch folders</button>
      </div>
    </form>
    {results.length > 0 && <ul aria-live="polite" className="library-action-results">{results.map(result =>
      <li key={result.id}><strong>{result.name}</strong><span>{result.message}</span>
        {result.error && <CopyLogs area={result.id === 'local' ? 'processing' : 'instances'}
          reference={result.id === 'local' ? undefined : result.id} message={result.message}/>}</li>)}</ul>}
  </details>;
}

export function ChildRecordingCard({child, recording, canManage, onQueued}: {
  child: InstanceChild; recording: SharedRecording; canManage: boolean; onQueued: () => void;
}) {
  const [requesting, setRequesting] = useState(false);
  const [feedback, setFeedback] = useState('');
  const [thumbnailUnavailable, setThumbnailUnavailable] = useState(false);
  const active = recording.highlightState === 'queued' || recording.highlightState === 'running';
  const highlight = active ? (recording.highlightState === 'running' ? 'Checking highlights' : 'Highlights queued')
    : recording.highlightOutcome === 'exported' ? 'Highlight ready' : recording.highlightOutcome === 'noEligibleCues' ? 'No highlights found'
    : recording.highlightState === 'failed' ? 'Highlight check failed' : '';

  async function recheck() {
    setRequesting(true);
    try {
      const result = await request<RecordingRecheckResult>(
        childPath(child.id) + `/recordings/${encodeURIComponent(recording.id)}/recheck`, 'POST');
      if (result.queued || result.alreadyQueued) { setFeedback(''); onQueued(); }
      else setFeedback(recheckSummary(result));
    } catch (reason) {
      setFeedback(String(reason));
    } finally {
      setRequesting(false);
    }
  }

  const link = '#library?' + new URLSearchParams({child: child.id, recording: recording.id});
  return <article className="media-card">
    <a className="recording-card-action" href={link} aria-label={`Open ${recording.title} from ${child.name}`}>
      <div className="thumbnail">
        {recording.thumbnail && !thumbnailUnavailable
          ? <img src={`/api/v1/${childPath(child.id)}/recordings/${encodeURIComponent(recording.id)}/thumbnail`}
            alt="" loading="lazy" onError={() => setThumbnailUnavailable(true)}/>
          : <div className="thumbnail-placeholder"><Film size={27}/></div>}
        <span className="library-child-label">{child.name}</span>
        <span className="duration">{recording.duration !== undefined ? duration(recording.duration) : recording.state}</span>
      </div>
      <div className="media-info">
        <strong className="media-title" title={recording.title}>{recording.title}</strong>
        <span className="media-meta">{highlight || new Date(recording.recordedAt).toLocaleDateString()}</span>
      </div>
    </a>
    {canManage && recording.canRecheck && <div className="library-child-actions">
      <button className="text-button" type="button" disabled={active || requesting} onClick={() => void recheck()}>
        <RotateCcw size={14}/> {active ? 'Recheck in progress' : 'Recheck highlights'}
      </button>
      {feedback && <small role="status">{feedback}</small>}
    </div>}
  </article>;
}

export function ChildRecordingViewer({child, id, initial, updateRecording, close, startAt}: {
  child: InstanceChild; id: string; initial?: SharedRecording; close: () => void; startAt?: number;
  updateRecording: (childID: string, recording: SharedRecording) => void;
}) {
  const path = `${childPath(child.id)}/recordings/${encodeURIComponent(id)}`;
  const dialog = useRef<HTMLDialogElement>(null);
  const [detail, setDetail] = useState<SharedRecordingDetail>();
  const [error, setError] = useState('');
  const [actionError, setActionError] = useState('');
  const [busy, setBusy] = useState(false);
  const [showLogs, setShowLogs] = useState(false);
  const [media, setMedia] = useState<'original' | 'highlight'>('original');
  const [generation, setGeneration] = useState(0);
  const state = detail?.job?.state;
  const active = state === 'running' || state === 'queued';

  useEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => element?.close();
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    async function poll() {
      try {
        const result = await request<SharedRecordingDetail>(path, 'GET', undefined, controller.signal);
        if (controller.signal.aborted) return;
        setDetail(result);
        setError('');
        updateRecording(child.id, result.recording);
        if (result.job?.state === 'queued' || result.job?.state === 'running') timer = setTimeout(() => void poll(), 4_000);
      } catch (reason) {
        if (!controller.signal.aborted) setError(String(reason));
      }
    }
    void poll();
    return () => { controller.abort(); clearTimeout(timer); };
  }, [path, child.id, updateRecording, generation]);

  async function act(action: 'cancel' | 'retry' | 'recheck') {
    const job = detail?.job;
    if (action !== 'recheck' && !job) return;
    setBusy(true); setActionError('');
    try {
      if (action === 'recheck') {
        const result = await request<RecordingRecheckResult>(path + '/recheck', 'POST');
        if (!result.queued && !result.alreadyQueued) setActionError(recheckSummary(result));
      } else {
        await request(path + `/jobs/${encodeURIComponent(job!.id)}/${action}`, 'POST');
      }
    } catch (reason) {
      setActionError(String(reason));
    } finally {
      setGeneration(value => value + 1);
      setBusy(false);
    }
  }

  const recording = detail?.recording ?? initial;
  const showHighlight = media === 'highlight' && detail?.highlightID;
  const source = showHighlight ? `/api/v1/${path}/highlights/${detail?.highlightID}` : `/api/v1/${path}/video`;
  const job = detail?.job;
  return <dialog ref={dialog} className="viewer peer-recording-viewer" aria-labelledby="peer-recording-title"
    onCancel={event => {
      event.preventDefault();
      if (!event.currentTarget.querySelector("[data-expanded='true']")) close();
    }}>
    <header>
      <div><h2 id="peer-recording-title">{recording?.title ?? 'Recording'}</h2><small>{child.name}</small></div>
      <button className="icon-button" type="button" autoFocus onClick={close} aria-label="Close recording"><X size={20}/></button>
    </header>
    {detail && (recording?.state === 'ready' || showHighlight) && <>
      {detail.highlightID && <div className="settings-actions peer-player-options">
        <button className="secondary-button" type="button" aria-pressed={media === 'original'} onClick={() => setMedia('original')}>Original recording</button>
        <button className="secondary-button" type="button" aria-pressed={media === 'highlight'} onClick={() => setMedia('highlight')}>Highlight</button>
      </div>}
      <VideoPlayer key={source} src={source} label={showHighlight ? 'Child highlight' : 'Child recording'}
        onLoadedMetadata={event => {
          if (!showHighlight && startAt !== undefined && Number.isFinite(startAt) && startAt >= 0 && startAt < event.currentTarget.duration)
            event.currentTarget.currentTime = startAt;
        }}
        poster={recording?.thumbnail ? `/api/v1/${path}/thumbnail` : undefined}/>
    </>}
    <section className="peer-recording-health" aria-label="Recording processing">
      {error ? <p className="media-error" role="alert">{error}</p>
        : !detail ? <p role="status">Reading recording status…</p>
        : job ? <PeerJobStatus job={job}/> : <p>Ready for a highlight check.</p>}
      <div className="settings-actions">
        <button type="button" className="text-button" onClick={() => setGeneration(value => value + 1)}>Refresh status</button>
        {detail && active && <button type="button" className="secondary-button" disabled={busy} onClick={() => void act('cancel')}>Cancel job</button>}
        {detail && (state === 'failed' || state === 'cancelled') &&
          <button type="button" className="secondary-button" disabled={busy} onClick={() => void act('retry')}>Retry job</button>}
        {detail && recording?.canRecheck && !active &&
          <button type="button" className="secondary-button" disabled={busy} onClick={() => void act('recheck')}>Recheck highlights</button>}
        {detail && <button type="button" className="text-button" aria-expanded={showLogs} onClick={() => setShowLogs(value => !value)}>
          {showLogs ? 'Hide job logs' : 'Show job logs'}</button>}
        {detail && (detail.logs.length > 0 || job?.error) && <CopyLogs entries={detail.logs} reference={job?.id} message={job?.error}/>}
      </div>
      {showLogs && detail && <DiagnosticList entries={detail.logs}/>}
      {actionError && <p role="alert" className="media-error">{actionError}</p>}
    </section>
  </dialog>;
}
