import { useEffect, useState } from 'react';
import { Download, RotateCcw } from 'lucide-react';
import { duration, request } from './api';
import type { InstanceTroubleshooting, TroubleshootingJob, TroubleshootingReport } from './api';
import { CopyLogs, DiagnosticList } from './Diagnostics';

const labels = {
  scanning: 'Analyzing HUD', recovering: 'Recovering damaged video', planning: 'Planning cuts',
  rendering: 'Rendering MP4', saving: 'Saving MP4',
};

export function PeerJobStatus({job}: {job: TroubleshootingJob}) {
  const active = job.state === 'running';
  const phase = job.phase ? labels[job.phase] : job.type === 'mediaImport' ? 'Importing recording' : 'Preparing highlights';
  const percent = Math.floor((job.phaseFraction ?? job.progress) * 100);
  return <div className="peer-job-status">
    <strong>{active ? `${phase} · ${percent}%` : job.state === 'queued' ? 'Waiting in queue' :
      job.state === 'failed' ? 'Failed' : job.state === 'completed' ? 'Completed' : 'Cancelled'}</strong>
    {active && <progress max={100} value={percent} aria-label={phase}/>}
    <small>{job.progressUpdatedAt && active ? `Last progress ${new Date(job.progressUpdatedAt).toLocaleTimeString()}`
      : `Queued ${new Date(job.createdAt).toLocaleString()}`}
      {job.frameTime !== undefined && active && ` · source at ${duration(job.frameTime)}`}</small>
    {job.error && <p className="media-error">{job.error}</p>}
  </div>;
}

function InstanceReport({name, report, childID}: {name: string; report: InstanceTroubleshooting; childID?: string}) {
  const [showLogs, setShowLogs] = useState(false);
  return <section className="settings-panel instance-report">
    <h2>{name}</h2>
    <p>{`Highlighter ${report.version} · ${report.workerJobID ? 'Worker active' : 'Worker idle'} · ${report.queuedJobs} queued`}</p>
    {report.recentJobs.length > 0 && <ul className="instance-report-jobs">{report.recentJobs.map(job => <li key={job.id}>
      <PeerJobStatus job={job}/>
      {childID && job.recordingID && <a className="text-button"
        href={`#library?${new URLSearchParams({child: childID, recording: job.recordingID})}`}>Open recording</a>}
    </li>)}</ul>}
    {report.folders.length > 0 && <ul className="instance-report-jobs" aria-label="Watched folders">
      {report.folders.map((folder, index) => <li key={folder.id}>
        <strong>Watch folder {index + 1}</strong>
        <span>{folder.state}{folder.issueCount > 0 && ` · ${folder.issueCount} issues`}
          {folder.waitingForStability > 0 && ` · ${folder.waitingForStability} waiting for files to settle`}</span>
        {folder.lastScanAt && <time dateTime={folder.lastScanAt}>{new Date(folder.lastScanAt).toLocaleString()}</time>}
      </li>)}
    </ul>}
    <div className="settings-actions">
      <button className="text-button" type="button" aria-expanded={showLogs} onClick={() => setShowLogs(value => !value)}>
        {showLogs ? 'Hide recent logs' : 'Show recent logs'}</button>
      {report.logs.length > 0 && <CopyLogs entries={report.logs}/>}
    </div>
    {showLogs && <DiagnosticList entries={report.logs}/>}
  </section>;
}

export function TroubleshootingPanel() {
  const [report, setReport] = useState<TroubleshootingReport>();
  const [error, setError] = useState('');
  const [generation, refresh] = useState(0);
  const [busy, setBusy] = useState(true);
  useEffect(() => {
    const controller = new AbortController();
    setBusy(true); setError('');
    request<TroubleshootingReport>('troubleshooting', 'GET', undefined, controller.signal).then(setReport)
      .catch(reason => { if (!controller.signal.aborted) setError(String(reason)); })
      .finally(() => { if (!controller.signal.aborted) setBusy(false); });
    return () => controller.abort();
  }, [generation]);

  function download() {
    if (!report) return;
    const blob = new Blob([JSON.stringify(report, null, 2)], {type: 'application/json'});
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = 'highlighter-troubleshooting.json';
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1_000);
  }

  return <>
    <div className="settings-actions">
      <button className="secondary-button" type="button" disabled={busy} onClick={() => refresh(old => old + 1)}>
        <RotateCcw size={15}/> {busy ? 'Checking instances…' : 'Refresh report'}</button>
      <button className="secondary-button" type="button" disabled={!report} onClick={download}>
        <Download size={15}/> Download support report</button>
    </div>
    {error && <p role="alert" className="media-error">{error}</p>}
    {report && <div className="instance-reports">
      <InstanceReport name="This Mac" report={report.local}/>
      {report.children.map(child => child.status
        ? <InstanceReport key={child.id} childID={child.id} name={child.name} report={child.status}/>
        : <section key={child.id} className="settings-panel"><h2>{child.name}</h2><p>{child.detail}</p></section>)}
    </div>}
  </>;
}
