import { useEffect, useState } from 'react';
import { request } from './api';
import type { ArenyzeSettings, DiscordPlayerLinks, FinalsContextSettings, FinalsRoster, PlayScopeConnection, PlayScopeSettings } from './api';

export function FinalsIntegrationSettings({canManage}: {canManage: boolean}) {
  return <section className="settings-panel finals-integrations">
    <h2>THE FINALS integrations</h2>
    <h3>Saved players</h3>
    <p>Use one player list for match and rank lookups, reel filters, and scheduled Discord reels.</p>
    <div className="settings-actions">
      <a className="secondary-button" href="https://finals.id/player" target="_blank" rel="noreferrer">Find players</a>
    </div>
    {canManage && <RosterSettings/>}
    <ProviderKeySettings name="finals.id" route="settings/finals-id" keyURL="https://finals.id/account/api" canManage={canManage} check/>
    {canManage && <AutomaticFinalsContext/>}
    {canManage && <PlayScopeIntegrationSettings/>}
    <ProviderKeySettings name="Arenyze" route="settings/arenyze" keyURL="https://docs.arenyze.com/authentication" canManage={canManage}/>
    {!canManage && <p>Use a full-access Highlighter session to manage integrations.</p>}
  </section>;
}

function PlayScopeIntegrationSettings() {
  const route = 'settings/playscope';
  const [saved, setSaved] = useState<PlayScopeSettings>();
  const [address, setAddress] = useState('');
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{message: string; error?: boolean}>();

  useEffect(() => {
    const abort = new AbortController();
    request<PlayScopeSettings>(route, 'GET', undefined, abort.signal).then(settings => {
      setSaved(settings);
      setAddress(settings.dashboardURL ?? '');
    }).catch(reason => { if (!abort.signal.aborted) setFeedback({message: String(reason), error: true}); });
    return () => abort.abort();
  }, []);

  async function change(action: 'save' | 'disconnect' | 'check') {
    setBusy(true);
    setFeedback(undefined);
    try {
      if (action === 'check') {
        const connection = await request<PlayScopeConnection>(route + '/check', 'POST');
        const player = connection.embarkID ? ' as ' + connection.embarkID : '';
        const message = !connection.finalsConnected ? 'Dashboard reachable. Connect finals.id in PlayScope to look up rounds.'
          : connection.syncFailed ? 'Dashboard reachable. Check the finals.id sync error in PlayScope Settings.'
          : connection.syncing ? 'Dashboard reachable. PlayScope is syncing finals.id' + player + '.'
          : 'PlayScope connected' + player + '. Open Match stats on a recording to find rounds.';
        setFeedback({message, error: connection.syncFailed});
      } else {
        const settings = await request<PlayScopeSettings>(route, 'PUT', {dashboardURL: action === 'save' ? address.trim() : null});
        setSaved(settings);
        setAddress(settings.dashboardURL ?? '');
        setFeedback({message: action === 'save' ? 'PlayScope dashboard saved.' : 'PlayScope disconnected.'});
      }
    } catch (reason) {
      setFeedback({message: String(reason), error: true});
    } finally {
      setBusy(false);
    }
  }

  return <>
    <h3>PlayScope</h3>
    <p>Find matching rounds and see PC performance in a recording’s Match stats.</p>
    {saved && <form className="clip-destination-form" onSubmit={event => {
      event.preventDefault(); void change('save');
    }}>
      <label>Dashboard address<input type="url" required maxLength={500} value={address}
        placeholder="http://playscope.local:3060" disabled={busy} onChange={event => {
          setAddress(event.target.value);
          setFeedback(undefined);
        }}/></label>
      <div className="settings-actions">
        <button className="primary-button" type="submit"
          disabled={busy || !address.trim() || address.trim() === saved.dashboardURL}>Save dashboard</button>
        {saved.dashboardURL && <>
          <button className="secondary-button" type="button" disabled={busy || address.trim() !== saved.dashboardURL}
            onClick={() => void change('check')}>Check connection</button>
          <button className="text-button" type="button" disabled={busy} onClick={() => void change('disconnect')}>Disconnect</button>
        </>}
      </div>
    </form>}
    {feedback && <p role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'media-error' : undefined}>{feedback.message}</p>}
  </>;
}

function AutomaticFinalsContext() {
  const route = 'settings/finals-id/automatic-context';
  const [automatic, setAutomatic] = useState<boolean>();
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{message: string; error?: boolean}>();

  useEffect(() => {
    const abort = new AbortController();
    request<FinalsContextSettings>(route, 'GET', undefined, abort.signal)
      .then(settings => setAutomatic(settings.automatic))
      .catch(reason => { if (!abort.signal.aborted) setFeedback({message: String(reason), error: true}); });
    return () => abort.abort();
  }, []);

  async function save() {
    setBusy(true);
    setFeedback(undefined);
    try {
      const saved = await request<FinalsContextSettings>(route, 'PUT', {automatic});
      setAutomatic(saved.automatic);
      setFeedback({message: 'Saved for new highlights and re-edits.'});
    } catch (reason) {
      setFeedback({message: String(reason), error: true});
    } finally {
      setBusy(false);
    }
  }

  return <>
    <h3>Ranked context in highlights</h3>
    <p>Use your finals.id key and saved Embark IDs to look up the player’s rank. Highlighter adds match RS changes and opponent comparisons when it can verify the match and the opponent.</p>
    {automatic !== undefined && <form className="clip-destination-form" onSubmit={event => {
      event.preventDefault(); void save();
    }}>
      <label className="highlight-event-option">
        <input type="checkbox" checked={automatic} disabled={busy} onChange={event => {
          setAutomatic(event.target.checked);
          setFeedback(undefined);
        }}/>Look up ranked context automatically
      </label>
      <div><button className="primary-button" type="submit" disabled={busy}>Save ranked context settings</button></div>
    </form>}
    {feedback && <p role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'media-error' : undefined}>{feedback.message}</p>}
  </>;
}

function ProviderKeySettings({name, route, keyURL, canManage, check = false}: {
  name: string; route: string; keyURL: string; canManage: boolean; check?: boolean;
}) {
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
  }, [route]);

  async function change(action: 'save' | 'remove' | 'check') {
    setBusy(true); setError(''); setNotice('');
    try {
      if (action === 'check') {
        const account = await request<{embarkID?: string}>(route + '/check', 'POST');
        setNotice(account.embarkID ? `Connected as ${account.embarkID}.` : 'Key accepted.');
      } else {
        const next = await request<ArenyzeSettings>(route, action === 'remove' ? 'DELETE' : 'PUT',
          action === 'remove' ? undefined : {apiKey: key.trim()});
        setSettings(next);
        setKey('');
        setNotice(action === 'remove' ? 'Saved key removed.' : 'API key saved.');
      }
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  return <>
    <h3>{name}</h3>
    <p>{check ? <>Highlighter uses this key first for match and rank lookups. <a href="https://api.finals.id/" target="_blank" rel="noreferrer">API reference</a></>
      : 'Arenyze supplies match and rank lookups when only an Arenyze key is configured.'}</p>
    {settings && <p>{settings.keySource === 'settings' ? 'API key saved' :
      settings.keySource === 'environment' ? 'API key supplied by the server environment' : 'API key needed'}</p>}
    {canManage && settings?.canSaveKey && <form className="clip-destination-form" onSubmit={event => {
      event.preventDefault(); void change('save');
    }}>
      <label>{name} API key<input type="password" autoComplete="off" maxLength={512} placeholder={check ? 'ftk_…' : undefined}
        value={key} required onChange={event => setKey(event.target.value)}/></label>
      <div className="settings-actions">
        <button className="primary-button" type="submit" disabled={busy || !key.trim()}>Save {name} key</button>
        {settings.keySource === 'settings' && <button className="secondary-button" type="button" disabled={busy}
          onClick={() => void change('remove')}>Remove key</button>}
        {check && settings.lookupAvailable && <button className="secondary-button" type="button" disabled={busy}
          onClick={() => void change('check')}>Check connection</button>}
        <a href={keyURL} target="_blank" rel="noreferrer">Get a key</a>
      </div>
    </form>}
    {error && <p className="media-error" role="alert">{error}</p>}
    {notice && <p role="status">{notice}</p>}
  </>;
}

function RosterSettings() {
  const [draft, setDraft] = useState<{players: string; clubURL: string}>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [saved, setSaved] = useState(false);
  const [revision, setRevision] = useState(0);
  const apply = (roster: FinalsRoster) => setDraft({players: roster.players.join('\n'), clubURL: roster.clubURL ?? ''});
  useEffect(() => {
    const abort = new AbortController();
    request<FinalsRoster>('settings/finals-roster', 'GET', undefined, abort.signal).then(apply).catch(reason => {
      if (!abort.signal.aborted) setError(String(reason));
    });
    return () => abort.abort();
  }, []);

  async function save(value: {players: string; clubURL: string}) {
    setBusy(true); setSaved(false); setError('');
    try {
      apply(await request<FinalsRoster>('settings/finals-roster', 'PUT', {
        players: value.players.split('\n').map(line => line.trim()).filter(Boolean),
        clubURL: value.clubURL.trim() || undefined,
      }));
      setSaved(true);
      setRevision(value => value + 1);
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  return <>
    {draft && <form className="clip-destination-form" onSubmit={event => { event.preventDefault(); void save(draft); }}>
      <label>Saved players<textarea rows={4} value={draft.players} onChange={event => {
        setSaved(false); setDraft({...draft, players: event.target.value});
      }} placeholder="One finals.id profile link, Embark ID, or HUD handle per line"/></label>
      <label>finals.id club link<input type="url" value={draft.clubURL} onChange={event => {
        setSaved(false); setDraft({...draft, clubURL: event.target.value});
      }} placeholder="https://finals.id/club/…"/></label>
      <p>Profile links and full Embark IDs work for lookups. Plain HUD handles can filter reels.</p>
      <div className="settings-actions">
        <button type="submit" className="primary-button" disabled={busy}>Save players and club</button>
        {saved && <span role="status">Saved.</span>}
      </div>
    </form>}
    {error && <p className="media-error" role="alert">{error}</p>}
    <PlayerLinksSettings key={revision}/>
  </>;
}

function PlayerLinksSettings() {
  const [links, setLinks] = useState<DiscordPlayerLinks>();
  const [embarkID, selectPlayer] = useState('');
  const [discordUserID, selectMember] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [error, setError] = useState('');
  const route = 'settings/player-links';

  useEffect(() => {
    const abort = new AbortController();
    request<DiscordPlayerLinks>(route, 'GET', undefined, abort.signal).then(setLinks).catch(reason => {
      if (!abort.signal.aborted) setError(String(reason));
    });
    return () => abort.abort();
  }, []);

  async function save(player: string, member?: string) {
    setBusy(true); setNotice(''); setError('');
    try {
      setLinks(await request<DiscordPlayerLinks>(route, 'PUT', {embarkID: player, discordUserID: member}));
      selectPlayer(''); selectMember('');
      setNotice(member ? 'Player linked for future reels.' : 'Profile unlinked for future reels.');
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  const available = links?.members.filter(member => !links.links.some(link =>
    link.member.id === member.id && link.embarkID !== embarkID)) ?? [];
  return <div className="player-links">
    <h3>Discord player cards</h3>
    <p>Highlighter automatically uses the Discord profile linked to this server’s finals.id account. Other players can be linked from SwiftBot.</p>
    {links?.automatic && <ul className="player-links-list" aria-label="Automatic player link"><li>
      <span><strong>{links.automatic.embarkID}</strong><small>{links.automatic.member.displayName}</small></span>
      <small>Linked by finals.id</small>
    </li></ul>}
    {links && !links.paired && <p><a href="#publishing">Pair SwiftBot in Publishing</a> to find Discord profiles.</p>}
    {links?.paired && !links.players.length && <p>Save a full Embark ID or finals.id profile above to link a player.</p>}
    {links?.paired && links.players.length > 0 && links.members.length === 0 &&
      <p>Profiles appear when SwiftBot syncs an eligible message with name and avatar sharing enabled.</p>}
    {!!links?.links.length && <ul className="player-links-list" aria-label="Linked player profiles">
      {links.links.map(({embarkID: player, member}) => <li key={player}>
        <span><strong>{player}</strong><small>{member.displayName}{member.username && ` · @${member.username}`}</small></span>
        <button type="button" className="secondary-button" aria-label={`Unlink ${player}`} disabled={busy}
          onClick={() => void save(player)}>Unlink</button>
      </li>)}
    </ul>}
    {links?.paired && links.players.length > 0 && links.members.length > 0 &&
      <form className="clip-destination-form" onSubmit={event => { event.preventDefault(); void save(embarkID, discordUserID); }}>
        <div className="player-link-fields">
          <label>FINALS player<select value={embarkID} onChange={event => { selectPlayer(event.target.value); selectMember(''); }}>
            <option value="">Choose a saved player</option>
            {links.players.map(player => <option key={player} value={player}>{player}</option>)}
          </select></label>
          <label>Discord profile<select value={discordUserID} disabled={!embarkID} onChange={event => selectMember(event.target.value)}>
            <option value="">Choose a shared profile</option>
            {available.map(member => <option key={member.id} value={member.id}>
              {member.displayName}{member.username && ` (@${member.username})`}
            </option>)}
          </select></label>
        </div>
        <div className="settings-actions"><button type="submit" className="primary-button"
          disabled={busy || !embarkID || !discordUserID}>Link player</button></div>
      </form>}
    {notice && <p role="status">{notice}</p>}
    {error && <p className="media-error" role="alert">{error}</p>}
  </div>;
}
