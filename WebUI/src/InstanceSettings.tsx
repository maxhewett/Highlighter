import { useEffect, useState } from 'react';
import { Clipboard, Link2, Plus, X } from 'lucide-react';
import { request } from './api';
import type { InstanceChild, InstanceRole, InstanceStatus, NetworkAccessStatus } from './api';
import { CopyLogs, copyText } from './Diagnostics';

const path = 'settings/instances';
const emptyChild = {name: '', address: '', key: ''};

export function InstanceSettings({refresh}: {refresh: () => Promise<void>}) {
  const [status, setStatus] = useState<InstanceStatus>();
  const [role, setRole] = useState<InstanceRole>('standalone');
  const [draft, setDraft] = useState(emptyChild);
  const [key, setKey] = useState('');
  const [network, setNetwork] = useState<NetworkAccessStatus>();
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{message: string; error?: boolean; reference?: string}>();

  useEffect(() => {
    const abort = new AbortController();
    request<InstanceStatus>(path, 'GET', undefined, abort.signal).then(result => {
      if (!abort.signal.aborted) { setStatus(result); setRole(result.role); }
    }).catch(reason => { if (!abort.signal.aborted) setFeedback({message: String(reason), error: true}); });
    request<NetworkAccessStatus>('settings/network', 'GET', undefined, abort.signal).then(setNetwork).catch(() => {});
    return () => abort.abort();
  }, []);

  async function change(action: () => Promise<void>, reference?: string) {
    setBusy(true);
    setFeedback(undefined);
    try { await action(); }
    catch (reason) { setFeedback({message: String(reason), error: true, reference}); }
    finally { setBusy(false); }
  }

  function saveRole() {
    void change(async () => {
      setStatus(await request<InstanceStatus>(path, 'PUT', {role}));
      setKey('');
      setDraft(emptyChild);
      setFeedback({message: 'Instance role saved.'});
      await refresh();
    });
  }

  function saveChild() {
    void change(async () => {
      const result = await request<InstanceStatus>(path + '/children', 'POST',
        {name: draft.name.trim(), address: draft.address.trim(), key: draft.key.trim()});
      setStatus(result); setDraft(emptyChild);
      setFeedback({message: 'Child connection saved. Check the connection before the first session.'});
    });
  }

  function checkChild(child: InstanceChild) {
    void change(async () => {
      await request(path + '/children/' + child.id + '/check', 'POST');
      setFeedback({message: child.name + ' is reachable and the share key works.'});
    }, child.id);
  }

  async function copyKey() {
    try {
      const copied = await copyText(key);
      setFeedback({message: copied ? 'Share key copied.' : 'Select the share key to copy it.'});
    } catch { setFeedback({message: 'Select the share key to copy it.'}); }
  }

  const addresses = [...new Set([network?.passkeyURL, ...(network?.urls ?? [])].filter(Boolean))];
  return <section className="settings-panel instance-settings">
    <h2>Instances</h2>
    {status && <form className="clip-destination-form" onSubmit={event => {event.preventDefault(); saveRole();}}>
      <label>Instance role<select value={role} disabled={busy} onChange={event => setRole(event.target.value as InstanceRole)}>
        <option value="standalone">Standalone</option>
        <option value="parent">Parent · combines and posts highlights</option>
        <option value="child">Child · shares finished highlights</option>
      </select></label>
      <div><button className="primary-button" disabled={busy || role === status.role} type="submit">Save role</button></div>
    </form>}
    {status?.role === 'parent' && <>
      <h3>Child instances</h3>
      <p>Finished plays from each connected child can contribute to daily reels. The parent waits for the children before posting the session to Discord.</p>
      {status.children.length > 0 && <ul className="instance-children">{status.children.map(child => <li key={child.id}>
        <div><strong>{child.name}</strong><small>{child.address}</small></div>
        <div className="settings-actions">
          <button type="button" className="secondary-button" disabled={busy} onClick={() => checkChild(child)}>
            <Link2 size={14}/> Check connection</button>
          <button type="button" className="text-button" disabled={busy} onClick={() => {
            setDraft({...child, key: ''}); setFeedback(undefined);
          }}>Update key</button>
          <button type="button" className="text-button" disabled={busy} onClick={() => void change(async () => {
            setStatus(await request<InstanceStatus>(path + '/children/' + child.id, 'DELETE'));
            setFeedback({message: child.name + ' disconnected.'});
          })}>Disconnect</button>
        </div>
      </li>)}</ul>}
      <form className="clip-destination-form" onSubmit={event => {event.preventDefault(); saveChild();}}>
        <div className="instance-fields">
          <label>Child name<input required value={draft.name} maxLength={80}
            onChange={event => setDraft({...draft, name: event.target.value})} placeholder="Gaming Mac"/></label>
          <label>Child address<input type="url" required value={draft.address} maxLength={500}
            onChange={event => setDraft({...draft, address: event.target.value})} placeholder="https://highlighter.example.com"/></label>
          <label>Share key<input type="password" autoComplete="new-password" required value={draft.key}
            onChange={event => setDraft({...draft, key: event.target.value})}/></label>
        </div>
        <div><button className="primary-button" type="submit" disabled={busy}>
          <Plus size={15}/> {status.children.some(child => child.address === draft.address.trim().replace(/\/$/, '')) ? 'Update child' : 'Add child'}
        </button></div>
      </form>
    </>}
    {status?.role === 'child' && <>
      <h3>Share with the parent</h3>
      <p>Send the parent an address it can reach and a share key. The key grants access to finished highlight videos from this instance. Discord posting runs on the parent.</p>
      {addresses.length > 0 ? <ul className="instance-addresses">{addresses.map(address => <li key={address}>{address}</li>)}</ul>
        : <p><a href="#settings?section=network">Set up network access</a> so the parent can reach this Mac.</p>}
      <div className="settings-actions">
        <button className="primary-button" type="button" disabled={busy} onClick={() => void change(async () => {
          const result = await request<{key: string}>(path + '/key', 'POST');
          setKey(result.key);
          setStatus({...status, hasShareKey: true});
        })}>{status.hasShareKey ? 'Replace share key' : 'Generate share key'}</button>
        {status.hasShareKey && !key && <small>Replacing the key revokes the previous one.</small>}
      </div>
      {key && <div className="clip-destination-form instance-key">
        <label>Share key<input readOnly value={key} spellCheck={false} onFocus={event => event.currentTarget.select()}/></label>
        <div className="settings-actions">
          <button type="button" className="secondary-button" onClick={() => void copyKey()}><Clipboard size={14}/> Copy share key</button>
          <button type="button" className="text-button" onClick={() => setKey('')}><X size={14}/> Hide key</button>
        </div>
      </div>}
    </>}
    {feedback && <div role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'media-error' : undefined}>
      <p>{feedback.message}</p>
      {feedback.error && <CopyLogs area="instances" reference={feedback.reference} message={feedback.message}/>}
    </div>}
  </section>;
}
