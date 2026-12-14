import { useCallback, useEffect, useState } from 'react';
import { ArrowUpRight, Film, RotateCcw } from 'lucide-react';
import { duration, request } from './api';
import type { ChildRecordingPage, InstanceChild, RecordingRecheckResult, SharedRecording } from './api';
import { CopyLogs } from './Diagnostics';

const childPath = (id: string) => `instances/${encodeURIComponent(id)}`;

export function useConnectedLibrary(enabled: boolean) {
  const [peers, setPeers] = useState<ChildRecordingPage[]>([]);
  const [problem, setProblem] = useState('');

  const refresh = useCallback(async (signal?: AbortSignal) => {
    try {
      const updated = await request<ChildRecordingPage[]>('instances/recordings', 'GET', undefined, signal);
      setPeers(updated);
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

  return {peers: enabled ? peers : [], problem: enabled ? problem : '', refresh, older, queued};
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

  const link = new URL('/#library?' + new URLSearchParams({recording: recording.id}), child.address);
  return <article className="media-card">
    <a className="recording-card-action" href={link.toString()} target="_blank" rel="noreferrer" aria-label={`Open ${recording.title} on ${child.name}`}>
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
        <span className="media-meta">{[highlight || new Date(recording.recordedAt).toLocaleDateString(), `Open on ${child.name}`].join(' · ')} <ArrowUpRight size={13}/></span>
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
