import { useEffect, useState } from 'react';
import { request } from './api';
import type { ArenyzeSettings } from './api';

const route = 'settings/arenyze';

export function FinalsIntegrationSettings({canManage}: {canManage: boolean}) {
  const [settings, setSettings] = useState<ArenyzeSettings>();
  const [key, setKey] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  useEffect(() => {
    const abort = new AbortController();
    request<ArenyzeSettings>(route, 'GET', undefined, abort.signal).then(setSettings).catch(reason => {
      if (!abort.signal.aborted) setError(String(reason));
    });
    return () => abort.abort();
  }, []);

  async function save(remove: boolean) {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      const next = await request<ArenyzeSettings>(route, remove ? 'DELETE' : 'PUT', remove ? undefined : {apiKey: key.trim()});
      setSettings(next);
      setKey('');
      setNotice(remove ? 'Saved key removed.' : 'API key saved. Open Match stats or Ranked player overlays to try a lookup.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  return <section className="settings-panel finals-integrations">
    <h2>THE FINALS integrations</h2>
    <h3>finals.id</h3>
    <p>Use public profile links in your watch roster, or copy match stats and ranked scores into Highlights. Automatic finals.id sync is unavailable. Their API access page requires Steam sign-in.</p>
    <div className="settings-actions">
      <a className="secondary-button" href="https://finals.id/player" target="_blank" rel="noreferrer">Find players</a>
      <a className="secondary-button" href="https://finals.id/account/api" target="_blank" rel="noreferrer">finals.id API access</a>
      {canManage && <a href="#publishing">Manage watch roster</a>}
    </div>
    <h3>Arenyze lookup</h3>
    <p>Look up recent matches and current ranked scores by full Embark ID. Confirm the match or player before saving to a recording.</p>
    {settings && <p>{settings.keySource === 'settings' ? 'API key saved' :
      settings.keySource === 'environment' ? 'API key supplied by the server environment' : 'API key needed'}</p>}
    {!canManage ? <p>Use the WebUI on the server Mac or sign in over HTTPS to set up and run lookups.</p> :
      settings?.canSaveKey ? <form className="clip-destination-form" onSubmit={event => { event.preventDefault(); void save(false); }}>
        <label>Arenyze API key<input type="password" autoComplete="off" maxLength={512}
          value={key} required onChange={event => setKey(event.target.value)}/></label>
        <div className="settings-actions">
          <button className="primary-button" type="submit" disabled={busy || !key.trim()}>Save API key</button>
          {settings.keySource === 'settings' && <button className="secondary-button" type="button" disabled={busy}
            onClick={() => void save(true)}>Remove saved key</button>}
          <a href="https://docs.arenyze.com/authentication" target="_blank" rel="noreferrer">Get an Arenyze key</a>
        </div>
      </form> : settings && <p>Set an API key via the server environment, or choose private app storage to save it here.</p>}
    {error && <p className="media-error" role="alert">{error}</p>}
    {notice && <p role="status">{notice}</p>}
  </section>;
}
