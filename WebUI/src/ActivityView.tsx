import { Activity, Check, Clock3, LoaderCircle } from 'lucide-react';
import { ReelProcessing } from './ReelProcessing';
import { CopyLogs } from './Diagnostics';
import { recordingTitle, request } from './api';
import type { Job, Recording } from './api';
import { useState } from 'react';

export function unresolvedFailures(jobs: Job[]) {
  const latestForSource = new Set<string>();
  return jobs.filter(job => {
    const key = `${job.type}/${job.recordingID ?? job.montageRequest?.day ?? job.id}`;
    if (latestForSource.has(key)) return false;
    latestForSource.add(key);
    return job.state === 'failed';
  });
}

export function ActivityView({jobs, recordings, refresh, canManage}: {
  jobs: Job[]; recordings: Recording[]; refresh: () => Promise<void>; canManage: boolean;
}) {
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const queue = jobs.filter(job => job.state === 'queued' || job.state === 'running');
  const history = jobs.filter(job => !queue.includes(job));
  const failed = unresolvedFailures(jobs);

  async function change(job: Job, action: 'retry' | 'cancel') {
    setError('');
    setBusy(job.id);
    try {
      await request(`jobs/${job.id}/${action}`, 'POST');
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy('');
    }
  }

  const rows = (items: Job[]) => <ul className="job-list">{items.map(job => {
    const recording = recordings.find(item => item.id === job.recordingID);
    const title = job.reelTitle ?? (job.type === 'dailyMontage'
      ? job.montageRequest?.title || `Daily reel · ${job.montageRequest?.day ?? ''}`
      : job.type === 'coachingExternal' ? 'Codex review' : recording ? recordingTitle(recording) : 'Recording');
    const operation = job.type === 'mediaImport' ? 'Import' : job.type === 'dailyMontage' ? 'Daily reel' : job.type === 'coachingReview' ? 'Coaching review' : job.type === 'coachingExternal' ? 'Codex coaching' : job.type === 'coachingVideo' ? 'Narrated coaching video' : job.type === 'voiceScan' ? 'Voice check' :
      job.analysisSourceID ? 'Re-edit' : 'Highlight reel';
    const active = job.state === 'queued' || job.state === 'running';
    const Icon = job.state === 'running' ? LoaderCircle : job.state === 'completed' ? Check : Clock3;
    return <li className="job-row" key={job.id}>
      <span className={`job-icon ${job.state}`}><Icon size={18} className={job.state === 'running' ? 'spin' : undefined}/></span>
      <div className="job-info"><strong>{title}</strong>
        <small>{operation} · {new Date(job.createdAt).toLocaleString()}</small>
        {job.error && <p className="media-error">{job.error}</p>}
        {job.error && canManage && <CopyLogs area="processing" reference={job.id} message={job.error}/>}
        {job.state === 'running' && <ReelProcessing job={job} showPreview/>}
      </div>
      <span className={`state ${job.state}`}>{job.state}</span>
      {!active && job.type === 'highlightReel' && recording?.highlightProcessingSkipped &&
        (job.state === 'failed' || job.state === 'cancelled') ?
        <a className="text-button" href="#settings?section=highlights">Processing skipped</a>
      : (active || (job.type !== 'coachingExternal' && (job.state === 'failed' || job.state === 'cancelled'))) &&
        <button className="secondary-button" disabled={busy !== ''} onClick={() => void change(job, active ? 'cancel' : 'retry')}>
          {active ? 'Cancel' : job.renderReady ? 'Retry save' : 'Retry'}
        </button>}
    </li>;
  })}</ul>;

  return <div className="activity-panel">
    {error && <div className="error" role="alert">{error}</div>}
    {queue.length ? rows(queue) : <div className="activity-idle"><Activity size={18}/> No jobs running</div>}
    {failed.length > 0 && <section className="activity-failures"><h2>Needs attention</h2>{rows(failed)}</section>}
    {history.length > 0 && <details className="activity-history"><summary>Job history <span>{history.length}</span></summary>
      {rows(history)}</details>}
  </div>;
}
