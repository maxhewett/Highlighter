import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { ChevronLeft, ChevronRight, X } from 'lucide-react';
import { ReelPlayback, reelTitle, sessionLabel } from './DailyReels';
import { ReelResult } from './Highlights';
import { ReelProcessing } from './ReelProcessing';
import { CopyLogs } from './Diagnostics';
import { recordingTitle, request } from './api';
import type { Job, Library, MontageReport, ReelReport } from './api';
import './reel-window.css';

type Props = {
  id: string;
  library: Library;
  canEdit: boolean;
  canManage: boolean;
  autoPlay: boolean;
  close: () => void;
  change: (id: string) => void;
  refresh: () => Promise<void>;
};

export function ReelWindow({id, library, canEdit, canManage, autoPlay, close, change, refresh}: Props) {
  const dialog = useRef<HTMLDialogElement>(null);
  const job = library.jobs.find(item => item.id === id && !item.reelRemovedAt &&
    (item.type === 'dailyMontage' || (item.type === 'highlightReel' && item.reelOutcome === 'exported')));
  const recording = library.recordings.find(item => item.id === job?.recordingID);
  const montage = job?.type === 'dailyMontage';
  const title = job && montage ? reelTitle(job) : job?.reelTitle?.split(' · ')[0] ??
    (recording ? recordingTitle(recording) : 'Reel');
  const list = library.jobs.filter(item => item.type === job?.type && !item.reelRemovedAt &&
    item.state === 'completed' && (montage || item.reelOutcome === 'exported'));
  const index = list.findIndex(item => item.id === id);
  useLayoutEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => element?.close();
  }, []);
  useLayoutEffect(() => { dialog.current?.scrollTo(0, 0); }, [id]);

  return <dialog className="viewer reel-window" ref={dialog} aria-labelledby="reel-window-title"
    onCancel={event => {
      event.preventDefault();
      if (!event.currentTarget.querySelector('[data-expanded="true"]')) close();
    }}
    onClick={event => {
      if (event.currentTarget !== event.target) return;
      const rect = event.currentTarget.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close();
    }}>
    <header className="reel-window-header">
      <div>
        <h2 id="reel-window-title" aria-live="polite">{title}</h2>
        {job?.montageRequest && <small>{sessionLabel(job.montageRequest)}</small>}
      </div>
      {index >= 0 && list.length > 1 && <div className="reel-window-step">
        <button className="icon-button" aria-label="Previous reel" disabled={index === 0}
          onClick={() => change(list[index - 1].id)}><ChevronLeft size={19}/></button>
        <button className="icon-button" aria-label="Next reel" disabled={index === list.length - 1}
          onClick={() => change(list[index + 1].id)}><ChevronRight size={19}/></button>
      </div>}
      <button className="icon-button" aria-label="Close reel" autoFocus onClick={close}><X size={21}/></button>
    </header>
    <div className="reel-window-content">
      {job ? <ReelContent key={id} job={job} library={library} change={change} refresh={refresh}
        canManage={canManage} canEdit={canEdit} autoPlay={autoPlay}/> : <p role="status">Reel unavailable</p>}
    </div>
  </dialog>;
}

function ReelContent({job, library, canEdit, canManage, autoPlay, change, refresh}: Omit<Props, 'close' | 'id'> & {job: Job}) {
  const [report, setReport] = useState<MontageReport | ReelReport>();
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [retry, setRetry] = useState(0);
  const montage = job.type === 'dailyMontage';
  const recording = library.recordings.find(item => item.id === job.recordingID);
  const voiceCheck = library.jobs.find(item => item.recordingID === job.recordingID && item.type === 'voiceScan' && item.state === 'completed');
  useEffect(() => {
    if (job.state !== 'completed') return;
    const control = new AbortController();
    setError('');
    const path = (montage ? 'montages/' : 'reels/') + encodeURIComponent(job.id);
    request<MontageReport | ReelReport>(path, 'GET', undefined, control.signal)
      .then(setReport).catch(reason => { if (!control.signal.aborted) setError(String(reason)); });
    return () => control.abort();
  }, [job.id, job.state, montage, retry]);

  async function act(action: 'cancel' | 'retry' | 'rebuild') {
    setBusy(true);
    setError('');
    try {
      if (action === 'rebuild') {
        const copy = await request<Job>('montages/' + encodeURIComponent(job.id) + '/rebuild', 'POST');
        await refresh();
        change(copy.id);
        return;
      } else {
        await request('jobs/' + encodeURIComponent(job.id) + '/' + action, 'POST');
      }
      await refresh();
    } catch (reason) { setError(String(reason)); }
    finally { setBusy(false); }
  }

  const active = job.state === 'queued' || job.state === 'running';
  return <>
    {error && <div className="error" role="alert">{error}
      {canManage && <CopyLogs area="processing" reference={job.id} message={error}/>}
      {!report && job.state === 'completed' && <button onClick={() => setRetry(n => n + 1)}>Retry</button>}
    </div>}
    {job.state === 'completed' && !error && !report && <p role="status">Opening reel…</p>}
    {report && 'plan' in report && <ReelPlayback report={report} canManage={canManage} busy={busy} autoPlay={autoPlay}
      rebuild={canEdit && job.montageRequest && (canManage || !report.plan.clips.some(clip => clip.comments?.some(comment => !comment.automatic)))
        ? () => void act('rebuild') : undefined}
      onCommentCopy={copy => { void refresh().then(() => change(copy.id)); }}/>}
    {report && 'segments' in report && recording && <ReelResult recording={recording} report={report}
      canManage={canManage} voiceCheck={voiceCheck?.id ?? ''} inDialog autoPlay={autoPlay}
      tools={<a className="text-button" href={'#highlights?recording=' + encodeURIComponent(recording.id)}>Manage highlight</a>}/>}
    {job.state === 'running' && <ReelProcessing job={job} showPreview/>}
    {job.state === 'queued' && <p role="status">Waiting for the media worker.</p>}
    {job.state === 'cancelled' && <p>Build cancelled</p>}
    {job.error && <div className="media-error" role="alert">{job.error}
      {canManage && <CopyLogs area="processing" reference={job.id} message={job.error}/>}</div>}
    {canEdit && job.state !== 'completed' && <button className="secondary-button" disabled={busy}
      onClick={() => void act(active ? 'cancel' : 'retry')}>
      {active ? 'Cancel build' : job.renderReady ? 'Retry save' : 'Retry build'}
    </button>}
  </>;
}
