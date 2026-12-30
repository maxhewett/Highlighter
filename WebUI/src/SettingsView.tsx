import { useEffect, useRef, useState } from 'react';
import { TabPill } from './TabPill';
import { ArrowRight, AudioLines, FolderOpen, Network, Plug2, Scissors, SkipForward, Wifi } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { FolderProcessingSettings, NetworkAccessOptions, NetworkAccessStatus, Job, Recording } from './api';
import { ClipDestinationSettings } from './ClipDestinationSettings';
import { FinalsIntegrationSettings } from './FinalsIntegrationSettings';
import { HighlightSelectionSettings } from './HighlightSelectionSettings';
import { InstanceSettings } from './InstanceSettings';
import { VoiceSettings } from './VoiceSettings';
import './settings.css';

const categories = [
  {id: 'highlights', label: 'Highlights', icon: Scissors},
  {id: 'recordings', label: 'Recordings', icon: FolderOpen},
  {id: 'voices', label: 'Voices', icon: AudioLines},
  {id: 'integrations', label: 'Integrations', icon: Plug2},
  {id: 'instances', label: 'Instances', icon: Network},
  {id: 'network', label: 'Network', icon: Wifi},
] as const;

export function SettingsView({section, version, canManage, limited, recordings, jobs, libraryLoaded, libraryError, onRecordingUpdated, refresh}: {
  section: string | null; version?: string; canManage: boolean; limited: boolean; recordings: Recording[]; jobs: Job[];
  libraryLoaded: boolean; libraryError: string; onRecordingUpdated: (recording: Recording) => void; refresh: () => Promise<void>;
}) {
  const current = categories.find(category => category.id === section) ?? categories[0];
  const skipped = recordings.filter(recording => recording.highlightProcessingSkipped);
  return <div className="settings-workspace">
    <nav className="settings-navigation" aria-label="Settings categories">
      <TabPill active={current.id}/>
      {categories.map(({id, label, icon: Icon}) => <a key={id} href={`#settings?section=${id}`}
        aria-current={id === current.id ? 'page' : undefined}><Icon size={18} aria-hidden="true"/>{label}</a>)}
    </nav>
    <div className="settings-content">
      {limited && <p className="settings-access-note" role="status">This address has limited settings. Open a full-access address to manage watch paths, API keys, or Discord.</p>}
      <div className="settings-group" hidden={current.id !== 'highlights'}>
        <HighlightSelectionSettings/>
        <SkippedRecordings recordings={skipped} libraryLoaded={libraryLoaded} libraryError={libraryError}
          onResume={onRecordingUpdated} refresh={refresh}/>
      </div>
      <div className="settings-group" hidden={current.id !== 'recordings'}>
        <ProcessingSettings canManage={canManage}/>
        <ClipDestinationSettings canManage={canManage}/>
      </div>
      <div className="settings-group" hidden={current.id !== 'integrations'}>
        <FinalsIntegrationSettings canManage={canManage}/>
        <section className="settings-panel">
          <h2>Discord</h2>
          <p>Connect a webhook, schedule session reels, and review deliveries.</p>
          <a className="secondary-button" href="#publishing">Open Publishing <ArrowRight size={15}/></a>
        </section>
      </div>
      <div className="settings-group settings-network" hidden={current.id !== 'network'}>
        <NetworkSettings canManage={canManage}/>
      </div>
      {current.id === 'voices' && <div className="settings-group settings-voices">{canManage ?
        <VoiceSettings recordings={recordings} jobs={jobs} refresh={refresh}/> :
        <section className="settings-panel"><h2>Voices</h2><p>A full-access session can manage voices.</p></section>}</div>}
      {current.id === 'instances' && (canManage ? <InstanceSettings refresh={refresh}/> :
        <section className="settings-panel"><h2>Instances</h2><p>A full-access session can manage child connections.</p></section>)}
      {version && <footer className="settings-version">Highlighter v{version}</footer>}
    </div>
  </div>;
}

function SkippedRecordings({recordings, libraryLoaded, libraryError, onResume, refresh}: {
  recordings: Recording[]; libraryLoaded: boolean; libraryError: string;
  onResume: (recording: Recording) => void; refresh: () => Promise<void>;
}) {
  const [pending, setPending] = useState<string>();
  const [feedback, setFeedback] = useState<{error: boolean; text: string}>();
  const heading = useRef<HTMLHeadingElement>(null);
  async function resume(recording: Recording) {
    setPending(recording.id);
    setFeedback(undefined);
    try {
      const updated = await request<Recording>(`recordings/${recording.id}/highlight-processing`, 'PUT', {skipped: false});
      heading.current?.focus({preventScroll: true});
      onResume(updated);
      setFeedback({error: false, text: `Processing resumed for ${recordingTitle(recording)}.`});
    } catch (reason) {
      setFeedback({error: true, text: String(reason)});
    } finally {
      setPending(undefined);
    }
  }

  return <section className="settings-panel" aria-labelledby="skipped-recordings">
    <h2 id="skipped-recordings" ref={heading} tabIndex={-1}>Skipped recordings{recordings.length > 0 && ` · ${recordings.length}`}</h2>
    {recordings.length > 0 ? <>
      <p>Unskip a recording to build highlights from it again.</p>
      <ul className="skipped-recordings">{recordings.map(recording => <li key={recording.id}>
        <div>
          <a href={`#highlights?recording=${encodeURIComponent(recording.id)}`}>{recordingTitle(recording)}</a>
          <small>{new Date(recording.recordedAt).toLocaleDateString()}</small>
        </div>
        <button type="button" className="secondary-button" disabled={pending !== undefined}
          onClick={() => void resume(recording)}>{pending === recording.id ? 'Resuming…' : 'Unskip'}</button>
      </li>)}</ul>
    </> : libraryLoaded ? <div className="settings-empty"><SkipForward size={18}/> No skipped recordings.</div>
      : !libraryError && <p role="status">Loading recordings…</p>}
    {libraryError && <p className="settings-list-error" role="alert"><span>{libraryError}</span>
      <button type="button" className="secondary-button" onClick={() => void refresh()}>Retry</button></p>}
    {feedback && <p className={feedback.error ? 'media-error' : undefined}
      role={feedback.error ? 'alert' : 'status'}>{feedback.text}</p>}
  </section>;
}

function NetworkSettings({canManage}: {canManage: boolean}) {
  const [status, setStatus] = useState<NetworkAccessStatus>();
  const [draft, setDraft] = useState<NetworkAccessOptions>();
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [target, setTarget] = useState<NetworkAccessStatus>();
  useEffect(() => {
    const controller = new AbortController();
    async function refresh() {
      try {
        const update = await request<NetworkAccessStatus>('settings/network', 'GET', undefined, controller.signal);
        setStatus(update);
        setError('');
        setTarget(pending => pending && !update.applying && (update.problem || (
          update.settings.enabled === pending.settings.enabled &&
          update.settings.port === pending.settings.port &&
          update.settings.address === pending.settings.address &&
          update.settings.requireAuthentication === pending.settings.requireAuthentication &&
          update.settings.trustedAdministration === pending.settings.trustedAdministration
        )) ? undefined : pending);
      } catch (reason) {
        if (!controller.signal.aborted) setError(String(reason));
      }
    }
    void refresh();
    const poll = setInterval(() => void refresh(), 2500);
    return () => { controller.abort(); clearInterval(poll); };
  }, []);

  const options = draft ?? target?.settings ?? status?.settings;
  const urls = target?.urls ?? status?.urls ?? [];
  async function save() {
    if (!options) return;
    setSaving(true);
    setError('');
    try {
      const result = await request<NetworkAccessStatus>('settings/network', 'PUT', options);
      setTarget(result);
      setDraft(undefined);
    } catch (reason) {
      setError(String(reason));
    } finally {
      setSaving(false);
    }
  }

  return <section className="settings-panel">
    <h2>Network access</h2>
    {urls.length > 0 && <div className="network-links">
      {urls.map(url => <a className="secondary-button" key={url} href={url + '/#settings?section=network'}>{url}</a>)}
      <p>Use any address reachable from your device. Routed networks and private VPNs can use the same settings.</p>
    </div>}
    {!urls.length && status && !status.settings.enabled && <p>Network access is off.</p>}
    {(error || status?.problem) && <p className="error" role="alert">{status?.problem ?? error}</p>}
    {target && <p role="status">The network listener is switching. Open the updated address above if this page disconnects.
      {!target.settings.enabled && ' Network access will turn off.'}</p>}
    {status?.passkeyURL && <p>Open the hostname address above to use a passkey. Manage accounts and invitations from the Highlighter menu on the host Mac.</p>}
    {options && canManage && <form className="network-form" onSubmit={event => { event.preventDefault(); void save(); }}>
      <label className="daily-check"><input type="checkbox" checked={options.enabled}
        onChange={event => { setTarget(undefined); setDraft({...options, enabled: event.target.checked}); }}/> Enable network access</label>
      {options.enabled && <>
        <label>Access mode<select value={options.requireAuthentication ? 'https' : options.trustedAdministration === false ? 'playback' : 'trusted'}
          onChange={event => setDraft({...options, requireAuthentication: event.target.value === 'https',
            trustedAdministration: event.target.value !== 'playback',
            proxyHostname: event.target.value === 'https' ? undefined : options.proxyHostname,
            address: options.requireAuthentication ? undefined : options.address})}>
          <option value="trusted">Trusted network · full access</option>
          <option value="playback">Trusted network · limited settings</option>
          <option value="https" disabled={!status?.httpsAvailable}>HTTPS with sign-in</option>
        </select></label>
        <p>Choose how devices on your private network sign in. The optional HTTPS hostname below always requires sign-in.</p>
        <label>Mac's local IPv4 address<input placeholder={options.requireAuthentication ? 'IP address in the TLS certificate' : 'Automatic'}
          disabled={Boolean(options.proxyHostname)} value={options.address ?? ''}
          onChange={event => setDraft({...options, address: event.target.value || undefined})}/></label>
        <label>Network port<input type="number" min={1024} max={65535} required value={options.port || ''}
          onChange={event => setDraft({...options, port: Number(event.target.value)})}/></label>
        {!options.requireAuthentication && <label>HTTPS hostname <small>Optional · for Cloudflare Tunnel or a local reverse proxy</small>
          <input placeholder="highlighter.example.com" inputMode="url" autoCapitalize="none" spellCheck={false}
            value={options.proxyHostname ?? ''} onChange={event => setDraft({...options,
              proxyHostname: event.target.value || undefined, address: event.target.value ? undefined : options.address})}/>
          <small>Point your proxy to http://127.0.0.1:{options.port || 8798} on this Mac and keep the original hostname.</small>
        </label>}
      </>}
      <button className="primary-button" disabled={saving || status?.applying}>Save network settings</button>
    </form>}
  </section>;
}

function ProcessingSettings({canManage}: {canManage: boolean}) {
  const [options, setOptions] = useState<FolderProcessingSettings>();
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);
  const [saved, setSaved] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    request<FolderProcessingSettings>('settings/folder-processing', 'GET', undefined, controller.signal)
      .then(setOptions).catch(reason => { if (!controller.signal.aborted) setError(String(reason)); });
    return () => controller.abort();
  }, []);
  async function save() {
    setSaving(true);
    setError('');
    try {
      setOptions(await request<FolderProcessingSettings>('settings/folder-processing', 'PUT', options));
      setSaved(true);
    } catch (reason) {
      setError(String(reason));
    } finally {
      setSaving(false);
    }
  }
  return <section className="settings-panel">
    <h2>Recording processing</h2>
    <a href="#folders">Manage watched folders</a>
    {error && <p className="error" role="alert">{error}</p>}
    {saved && <p role="status">Processing settings saved.</p>}
    {options && <form className="network-form" onSubmit={event => { event.preventDefault(); void save(); }}>
      <label className="daily-check"><input type="checkbox" checked={options.automaticHighlights} disabled={!canManage}
        onChange={event => { setSaved(false); setOptions({...options, automaticHighlights: event.target.checked}); }}/> Build highlights after import</label>
      <label>Check watched folders every (seconds)<input type="number" min={1} max={3600} step="any" required disabled={!canManage}
        value={options.scanIntervalSeconds || ''} onChange={event => {
          setSaved(false); setOptions({...options, scanIntervalSeconds: Number(event.target.value)});
        }}/></label>
      <label>Wait for unchanged files (seconds)<input type="number" min={1} max={3600} step="any" required disabled={!canManage}
        value={options.stabilitySeconds || ''} onChange={event => {
          setSaved(false); setOptions({...options, stabilitySeconds: Number(event.target.value)});
        }}/></label>
      {canManage && <button className="primary-button" disabled={saving}>Save processing settings</button>}
    </form>}
  </section>;
}
