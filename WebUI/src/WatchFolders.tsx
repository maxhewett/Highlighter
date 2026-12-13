import { useEffect, useRef, useState } from 'react';
import { FolderOpen, FolderPlus, Pause, Play, RefreshCw } from 'lucide-react';
import { request } from './api';
import { CopyLogs } from './Diagnostics';
import type { FolderMonitor, FolderScanStatus, Recording } from './api';
import './workspace.css';

const labels: Record<FolderScanStatus['state'], string> = {
  waiting: 'Waiting for scan',
  watching: 'Watching',
  paused: 'Paused',
  offline: 'Unavailable',
  partial: 'Needs attention',
};

export function WatchFolders({ recordings, refreshLibrary, canManage }: {
  recordings: Recording[];
  refreshLibrary: () => Promise<void>;
  canManage: boolean;
}) {
  const [monitor, setMonitor] = useState<FolderMonitor | null>(null);
  const [path, setPath] = useState('');
  const [player, setPlayer] = useState('');
  const [game, setGame] = useState('the-finals');
  const [includeSubfolders, setIncludeSubfolders] = useState(true);
  const [working, setWorking] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const loadID = useRef(0);

  async function load(signal?: AbortSignal) {
    const id = ++loadID.current;
    const value = await request<FolderMonitor>('folders/monitor', 'GET', undefined, signal);
    if (id === loadID.current && !signal?.aborted) setMonitor(value);
  }

  useEffect(() => {
    const abort = new AbortController();
    const poll = () => void load(abort.signal).catch(reason => {
      if (!abort.signal.aborted) setError(String(reason));
    });
    poll();
    const timer = window.setInterval(poll, 5000);
    return () => { abort.abort(); window.clearInterval(timer); };
  }, []);

  async function mutate(route: string, body?: unknown, message?: string) {
    setWorking(true);
    setError('');
    setNotice('');
    try {
      await request(route, 'POST', body);
      await Promise.all([load(), refreshLibrary()]);
      if (message) setNotice(message);
      return true;
    } catch (reason) {
      setError(String(reason));
      return false;
    } finally {
      setWorking(false);
    }
  }

  return <div className="folder-workspace">
    {error && <div className="error folder-alert" role="alert">{error}</div>}
    <section className="folder-list-panel" aria-labelledby="watch-list">
      <div className="folder-panel-heading">
        <div><h2 id="watch-list">Monitored folders</h2>
          {monitor && <p>Checks every {monitor.scanIntervalSeconds}s. Files must stay unchanged for {monitor.stabilitySeconds}s before import.</p>}</div>
        <button className="secondary-button" disabled={working || !monitor?.folders.some(item => item.state !== 'paused')}
          onClick={() => void mutate('scan', undefined, 'Scan requested.')}><RefreshCw size={16}/> Scan now</button>
      </div>
      {!monitor ? <p role="status">Loading folder status…</p> :
        monitor.folders.length === 0 ? <div className="folder-empty"><FolderOpen size={28}/><p>Add a folder to start importing recordings.</p></div> :
        <ul className="folder-monitor-list">{monitor.folders.map(item => {
          const folder = item.folder;
          const ready = recordings.filter(recording => recording.folderID === folder.id && recording.state === 'ready').length;
          return <li key={folder.id} className="folder-monitor-row">
            <div className="folder-identity">
              <FolderOpen size={21} aria-hidden="true"/>
              <div>
                <strong>{folder.player}</strong>
                <code>{folder.path}</code>
                <div className="folder-meta">
                  <span>{folder.game === 'the-finals' ? 'THE FINALS' : folder.game === 'other' ? 'Other game' : folder.game}</span>
                  <span>{ready} {ready === 1 ? 'recording' : 'recordings'} ready</span>
                  {item.waitingForStability > 0 && <span>{item.waitingForStability} settling</span>}
                  {item.lastScanAt && <span>Last checked {new Date(item.lastScanAt).toLocaleTimeString([], {hour: 'numeric', minute: '2-digit'})}</span>}
                </div>
              </div>
            </div>
            <div className="folder-actions">
              <label className="folder-checkbox">
                <input type="checkbox" checked={folder.includeSubfolders !== false} disabled={working}
                  aria-label={`Include subfolders for ${folder.player}`}
                  onChange={event => void mutate(`folders/${encodeURIComponent(folder.id)}/subfolders`,
                    {includeSubfolders: event.target.checked})}/>
                Include subfolders
              </label>
              <span className={`folder-state ${item.state}`}>{labels[item.state]}</span>
              <button type="button" className="secondary-button" disabled={working}
                aria-label={`${item.state === 'paused' ? 'Resume' : 'Pause'} ${folder.player}`}
                onClick={() => void mutate(`folders/${encodeURIComponent(folder.id)}/pause`, {paused: item.state !== 'paused'})}>
                {item.state === 'paused' ? <><Play size={14}/> Resume</> : <><Pause size={14}/> Pause</>}
              </button>
            </div>
            {item.issues.length > 0 && <ul className="folder-issues">{item.issues.map((issue, index) => <li key={index}>{issue}</li>)}</ul>}
            {canManage && item.issues.length > 0 && <CopyLogs area="folders" reference={folder.id} message={item.issues.join('\n')}/>}
          </li>;
        })}</ul>}
    </section>
    {canManage ? <form className="folder-add-panel" onSubmit={async event => {
      event.preventDefault();
      if (await mutate('folders', {path, player, game, includeSubfolders}, 'Folder added.')) {
        setPath(''); setPlayer('');
      }
    }}>
      <h2><FolderPlus size={20}/> Watch a folder</h2>
      <p>Use a recordings folder on this Mac or a mounted network share.</p>
      <label>Folder path<input type="text" value={path} spellCheck={false} required
        placeholder="/Volumes/Gameplay/Recordings" onChange={event => setPath(event.target.value)}/></label>
      <label>Player<input type="text" value={player} maxLength={80} required
        placeholder="Player name" onChange={event => setPlayer(event.target.value)}/></label>
      <label>Game<select value={game} onChange={event => setGame(event.target.value)}>
        <option value="the-finals">THE FINALS</option><option value="other">Other game</option>
      </select></label>
      <label className="folder-checkbox"><input type="checkbox" checked={includeSubfolders}
        onChange={event => setIncludeSubfolders(event.target.checked)}/> Include subfolders</label>
      {monitor?.automaticHighlights && game === 'the-finals' && <p>New THE FINALS recordings queue for highlight analysis after import.</p>}
      <button type="submit" className="primary-button" disabled={working || !path.trim() || !player.trim()}><FolderPlus size={16}/> Add folder</button>
    </form> : <section className="folder-add-panel">
      <h2><FolderPlus size={20}/> Add a watch folder</h2>
      <p>This address has limited settings. Use a full-access Highlighter address to add a watch path.</p>
    </section>}
    {notice && <span role="status">{notice}</span>}
  </div>;
}
