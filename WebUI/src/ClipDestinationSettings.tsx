import { useEffect, useState } from 'react';
import { request } from './api';
import type { ClipExportSettings } from './api';

export function ClipDestinationSettings({ canManage }: {canManage: boolean}) {
  const [draft, setDraft] = useState<ClipExportSettings | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [saved, setSaved] = useState(false);

  useEffect(() => {
    const abort = new AbortController();
    request<ClipExportSettings>('settings/clip-exports', 'GET', undefined, abort.signal)
      .then(setDraft)
      .catch(reason => { if (!abort.signal.aborted) setError(String(reason)); });
    return () => abort.abort();
  }, []);

  async function save(settings: ClipExportSettings) {
    setBusy(true);
    setSaved(false);
    setError('');
    try {
      setDraft(await request<ClipExportSettings>('settings/clip-exports', 'PUT', settings));
      setSaved(true);
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  return <section className="settings-panel" aria-labelledby="clip-export-settings">
    <h2 id="clip-export-settings">Clip exports</h2>
    {error && <p className="media-error" role="alert">{error}</p>}
    {!draft && !error && <p role="status">Loading export settings…</p>}
    {draft && <form className="clip-destination-form" onSubmit={event => { event.preventDefault(); void save(draft); }}>
      <label>Save new clips
        <select value={draft.destination} onChange={event => {
          setSaved(false);
          setDraft({...draft, destination: event.target.value as ClipExportSettings['destination']});
        }}>
          <option value="subfolder">In a Highlighter Clips subfolder</option>
          <option value="alongside">Beside the original recording</option>
          <option value="custom" disabled={!canManage}>In a custom folder</option>
        </select>
      </label>
      {canManage && draft.destination === 'custom' && <label>Folder path
        <input type="text" value={draft.customPath ?? ''} required placeholder="/Volumes/Gameplay/Exports" spellCheck={false}
          onChange={event => { setSaved(false); setDraft({...draft, customPath: event.target.value}); }}/>
      </label>}
      {!canManage && <p>Use a full-access Highlighter address to set a custom folder.</p>}
      <p>Highlighter skips its own exported videos. Daily reels with sources in different folders use the app’s export folder unless a custom destination is set.</p>
      <label>Individual highlight layout
        <select value={draft.presentation ?? 'framed'} onChange={event => {
          setSaved(false);
          setDraft({...draft, presentation: event.target.value as ClipExportSettings['presentation']});
        }}>
          <option value="framed">Framed gameplay with player and match details</option>
          <option value="fullFrame">Full-screen gameplay</option>
        </select>
      </label>
      <label>Frame style
        <select value={draft.frameStyle ?? 'replayDesk'} onChange={event => {
          setSaved(false);
          setDraft({...draft, frameStyle: event.target.value as ClipExportSettings['frameStyle']});
        }}>
          <option value="replayDesk">Replay Desk · event timeline</option>
          <option value="sideline">Sideline · player rail</option>
          <option value="scorebar">Scorebar · broadcast strip</option>
          <option value="contactSheet">Contact Sheet · light editorial frame</option>
        </select>
      </label>
      <p>Applies to framed individual highlights and new or rebuilt reels, including scheduled reels.</p>
      <div><button className="primary-button" type="submit" disabled={busy || (!canManage && draft.destination === 'custom')}>Save export settings</button>
        {saved && <span role="status"> Saved for future exports.</span>}
      </div>
    </form>}
  </section>;
}
