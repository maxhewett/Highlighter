import { useEffect, useState } from 'react';
import { request } from './api';
import type { ClipExportSettings } from './api';

export function ClipDestinationSettings() {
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
    <h2 id="clip-export-settings">Clip destination</h2>
    {error && <p className="media-error" role="alert">{error}</p>}
    {!draft && !error && <p role="status">Loading clip destination…</p>}
    {draft && <form className="clip-destination-form" onSubmit={event => { event.preventDefault(); void save(draft); }}>
      <label>Save new clips
        <select value={draft.destination} onChange={event => {
          setSaved(false);
          setDraft({...draft, destination: event.target.value as ClipExportSettings['destination']});
        }}>
          <option value="subfolder">In a Highlighter Clips subfolder</option>
          <option value="alongside">Beside the original recording</option>
          <option value="custom">In a custom folder</option>
        </select>
      </label>
      {draft.destination === 'custom' && <label>Folder path
        <input type="text" value={draft.customPath ?? ''} required placeholder="/Volumes/Gameplay/Exports" spellCheck={false}
          onChange={event => { setSaved(false); setDraft({...draft, customPath: event.target.value}); }}/>
      </label>}
      <p>Highlighter skips its own exported videos. Daily reels with sources in different folders use the app’s export folder unless a custom destination is set.</p>
      <div><button className="primary-button" type="submit" disabled={busy}>Save destination</button>
        {saved && <span role="status"> Saved for future exports.</span>}
      </div>
    </form>}
  </section>;
}
