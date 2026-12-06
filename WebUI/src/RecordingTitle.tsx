import { useState } from 'react';
import type { FormEvent } from 'react';
import { Pencil } from 'lucide-react';
import { customRecordingTitle, recordingTitle, request } from './api';
import type { Recording } from './api';

export function RecordingTitle({ recording, onSaved }: {recording: Recording; onSaved: (recording: Recording) => void}) {
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const title = String(new FormData(event.currentTarget).get('title') ?? '');
    setBusy(true);
    setError('');
    try {
      const updated = await request<Recording>(`recordings/${recording.id}/title`, 'PUT', {title});
      onSaved(updated);
      setEditing(false);
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason));
    } finally { setBusy(false); }
  }

  if (!editing) return <button type="button" className="secondary-button" onClick={() => setEditing(true)}>
    <Pencil size={14}/> Rename in library
  </button>;
  return <form className="recording-title-form" onSubmit={save}>
    <label>Library name <input name="title" defaultValue={customRecordingTitle(recording)} placeholder={recordingTitle(recording)} required maxLength={120} autoFocus/></label>
    <button type="submit" className="primary-button" disabled={busy}>Save name</button>
    <button type="button" className="secondary-button" disabled={busy} onClick={() => { setEditing(false); setError(''); }}>Cancel</button>
    {error && <span className="media-error" role="alert">{error}</span>}
  </form>;
}
