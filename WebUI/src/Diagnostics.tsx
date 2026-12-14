import { useEffect, useState } from 'react';
import { Clipboard, RotateCcw } from 'lucide-react';
import { request } from './api';
import type { DiagnosticArea, DiagnosticEntry } from './api';
import './diagnostics.css';

const areaNames: Record<DiagnosticArea, string> = {
  processing: 'Processing', folders: 'Watched folders', publishing: 'Discord', instances: 'Instances', server: 'Server',
};

function logPath(area?: DiagnosticArea, reference?: string) {
  const params = new URLSearchParams();
  if (area) params.set('area', area);
  if (reference) params.set('reference', reference);
  return 'logs?' + params.toString();
}

function format(entries: DiagnosticEntry[]) {
  return entries.slice().reverse().map(entry => [
    new Date(entry.time).toISOString(), entry.level.toUpperCase(), areaNames[entry.area],
    entry.reference ? '[' + entry.reference + ']' : '', entry.message,
  ].filter(Boolean).join(' ')).join('\n');
}

function redact(message: string) {
  return message.replace(/https?:\/\/[^\s/]+\/api(?:\/v\d+)?\/webhooks\/[^\s]+/gi, '[redacted]')
    .replace(/(?:\bBearer\s+|\bhl_peer_|\bftk_)[A-Za-z0-9._~+/=-]+/gi, '[redacted]')
    .replace(/https?:\/\/[^/\s]+:[^@\s]+@[^/\s]+/gi, '[redacted]');
}

export async function copyText(text: string) {
  if (navigator.clipboard && window.isSecureContext) {
    try { await navigator.clipboard.writeText(text); return true; }
    catch { /* The selection below also works on the private HTTP listener. */ }
  }
  const target = document.createElement('textarea');
  const previous = document.activeElement;
  target.value = text; target.readOnly = true; target.className = 'clipboard-buffer';
  document.body.append(target);
  target.select(); target.setSelectionRange(0, text.length);
  let copied = false;
  try { copied = document.execCommand('copy'); }
  finally {
    target.remove();
    if (previous instanceof HTMLElement) previous.focus({preventScroll: true});
  }
  return copied;
}

export function CopyLogs({area, reference, message, entries}: {
  area?: DiagnosticArea; reference?: string; message?: string; entries?: DiagnosticEntry[];
}) {
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState('');
  const [manual, setManual] = useState('');
  async function copy() {
    setBusy(true); setFeedback(''); setManual('');
    let rows = entries;
    if (!rows) {
      try { rows = await request<DiagnosticEntry[]>(logPath(area, reference)); }
      catch { rows = []; }
    }
    const text = rows.length ? format(rows) : message ? [
      'Highlighter', new Date().toISOString(), reference, redact(message),
    ].filter(Boolean).join(' · ') : '';
    try {
      if (!text) setFeedback('No logs available.');
      else if (await copyText(text)) setFeedback('Copied.');
      else setManual(text);
    } catch {
      setManual(text);
    } finally { setBusy(false); }
  }
  return <div className="copy-logs">
    <button type="button" className="text-button" disabled={busy} onClick={() => void copy()}>
      <Clipboard size={14}/> {entries ? 'Copy shown logs' : 'Copy relevant logs'}
    </button>
    {feedback && <small role="status">{feedback}</small>}
    {manual && <textarea aria-label="Log text to copy" readOnly rows={4} value={manual} onFocus={event => event.currentTarget.select()}/>}
  </div>;
}

export function DiagnosticsPanel() {
  const [area, setArea] = useState<DiagnosticArea>();
  const [entries, setEntries] = useState<DiagnosticEntry[]>();
  const [refresh, setRefresh] = useState(0);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    setEntries(undefined); setError('');
    request<DiagnosticEntry[]>(logPath(area), 'GET', undefined, controller.signal).then(rows => {
      if (!controller.signal.aborted) setEntries(rows);
    }).catch(reason => { if (!controller.signal.aborted) setError(String(reason)); });
    return () => controller.abort();
  }, [area, refresh]);

  return <section className="activity-history diagnostics-panel">
    <div className="settings-actions">
      <label className="diagnostics-filter">Show<select value={area ?? ''} onChange={event => setArea((event.target.value || undefined) as DiagnosticArea | undefined)}>
        <option value="">All areas</option>
        {Object.entries(areaNames).map(([id, label]) => <option value={id} key={id}>{label}</option>)}
      </select></label>
      <button type="button" className="secondary-button" onClick={() => setRefresh(value => value + 1)}><RotateCcw size={14}/> Refresh logs</button>
      {Boolean(entries?.length) && <CopyLogs entries={entries}/>}
    </div>
    {error ? <p className="media-error" role="alert">{error}</p> : !entries ? <p role="status">Loading logs…</p>
      : <DiagnosticList entries={entries}/>}
  </section>;
}

export function DiagnosticList({entries}: {entries: DiagnosticEntry[]}) {
  if (!entries.length) return <p role="status">No log entries in this view.</p>;
  return <ul className="diagnostics-list">{entries.map(entry => <li key={entry.id}>
    <div className="diagnostics-meta"><span className={'diagnostics-' + entry.level}>{entry.level}</span>
      <strong>{areaNames[entry.area]}</strong>
      <time dateTime={entry.time}>{new Date(entry.time).toLocaleString()}</time></div>
    <p>{entry.message}</p>
    {entry.reference && <small>{entry.reference}</small>}
  </li>)}</ul>;
}
