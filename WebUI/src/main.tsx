import { StrictMode, useCallback, useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Activity, CalendarDays, Ellipsis, Film, FolderOpen, House, LoaderCircle, RefreshCw, ScanLine, Scissors, Send, Settings } from 'lucide-react';
import { featuredReels, request } from './api';
import type { Library, Recording, ServerStatus } from './api';
import { Highlights } from './Highlights';
import { DailyReels } from './DailyReels';
import { Publishing } from './Publishing';
import { WatchFolders } from './WatchFolders';
import { ClipDestinationSettings } from './ClipDestinationSettings';
import { HighlightSelectionSettings } from './HighlightSelectionSettings';
import { FinalsIntegrationSettings } from './FinalsIntegrationSettings';
import { Dashboard } from './Dashboard';
import { Calibration } from './Calibration';
import { ActivityView } from './ActivityView';
import { LibraryView, RecordingViewer, initialFilters } from './LibraryView';
import type { Filters } from './LibraryView';
import './tokens.css';
import './styles.css';

const primary = [
  {id: 'dashboard', label: 'Home', icon: House},
  {id: 'library', label: 'Library', icon: Film},
  {id: 'highlights', label: 'Highlights', icon: Scissors},
  {id: 'daily-reels', label: 'Reels', icon: CalendarDays},
] as const;
const secondary = [
  {id: 'activity', label: 'Activity', icon: Activity},
  {id: 'folders', label: 'Watch folders', icon: FolderOpen},
  {id: 'publishing', label: 'Publishing', icon: Send},
  {id: 'calibration', label: 'HUD calibration', icon: ScanLine},
  {id: 'settings', label: 'Settings', icon: Settings},
] as const;
const sections = [...primary, ...secondary];
const emptyLibrary: Library = {recordings: [], jobs: [], folders: [], scanErrors: []};
const highlightLink = (id: string) => `#highlights?${new URLSearchParams({recording: id})}`;

function NetworkSettings({status, failed}: {status?: ServerStatus; failed: boolean}) {
  const address = status?.phoneURL ?? (status?.localOnly === false ? location.origin : undefined);
  return <section className="settings-panel">
    <h2>Network access</h2>
    {address ? <><p>Open this address from another device on the same network.</p>
      <a className="secondary-button" href={address}>{address}</a></>
      : failed ? <p>Could not read the network status.</p>
      : status ? <p>The server is available on this Mac. In the Mac menu bar, open Highlighter → Network Access and turn on Enable Network Access.</p>
      : <p>Checking network status…</p>}
  </section>;
}

function App() {
  const [hash, setHash] = useState(location.hash);
  const [path, query] = hash.slice(1).split('?');
  const page = sections.find(item => item.id === path) ?? primary[0];
  const recordingID = new URLSearchParams(query).get('recording');
  const [status, setStatus] = useState<ServerStatus>();
  const [statusFailed, setStatusFailed] = useState(false);
  const canManage = status?.canManageSettings ?? (status?.localOnly === true || location.protocol === 'https:');
  const [library, setLibrary] = useState(emptyLibrary);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [actionError, setActionError] = useState('');
  const [favoritePending, setFavoritePending] = useState<string | null>(null);
  const [filters, setFilters] = useState<Filters>(initialFilters);
  const [selectedID, setSelectedID] = useState<string | null>(null);
  const [online, setOnline] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);
  const previousPage = useRef(page.id);
  const refreshID = useRef(0);

  useEffect(() => {
    const abort = new AbortController();
    request<ServerStatus>('status', 'GET', undefined, abort.signal).then(setStatus).catch(() => {
      if (!abort.signal.aborted) setStatusFailed(true);
    });
    return () => abort.abort();
  }, []);

  useEffect(() => {
    const navigate = () => { setHash(location.hash); setSelectedID(null); setActionError(''); };
    window.addEventListener('hashchange', navigate);
    return () => window.removeEventListener('hashchange', navigate);
  }, []);

  useEffect(() => {
    if (previousPage.current !== page.id) {
      previousPage.current = page.id;
      window.scrollTo({top: 0, behavior: 'instant'});
      heading.current?.focus({preventScroll: true});
    }
  }, [page.id]);

  const refresh = useCallback(async () => {
    const id = ++refreshID.current;
    try {
      const snapshot = await request<Library>('library');
      if (id !== refreshID.current) return;
      setLibrary(snapshot);
      setLoaded(true);
      setError('');
    } catch (reason) {
      if (id === refreshID.current) setError(String(reason));
    }
  }, []);

  useEffect(() => {
    void refresh();
    let disposed = false;
    let socket: WebSocket | undefined;
    let reconnect: ReturnType<typeof setTimeout>;
    let debounce: ReturnType<typeof setTimeout>;
    function connect() {
      const url = new URL('/api/v1/changes', location.href);
      url.protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
      socket = new WebSocket(url);
      socket.onopen = () => {
        if (disposed) return;
        setOnline(true);
        void refresh();
      };
      socket.onmessage = () => {
        clearTimeout(debounce);
        debounce = setTimeout(() => void refresh(), 200);
      };
      socket.onclose = () => {
        if (disposed) return;
        setOnline(false);
        reconnect = setTimeout(connect, 4000);
      };
    }
    const fallback = setInterval(() => {
      if (socket?.readyState !== WebSocket.OPEN) void refresh();
    }, 10000);
    connect();
    return () => {
      disposed = true;
      clearInterval(fallback);
      clearTimeout(reconnect);
      clearTimeout(debounce);
      socket?.close();
    };
  }, [refresh]);

  function applyRecording(recording: Recording) {
    setLibrary(previous => ({...previous, recordings: previous.recordings.map(item => item.id === recording.id ? recording : item)}));
  }

  async function toggleFavorite(recording: Recording) {
    if (favoritePending) return;
    setFavoritePending(recording.id);
    setActionError('');
    try {
      applyRecording(await request<Recording>(`recordings/${recording.id}/favorite?value=${!recording.favorite}`, 'POST'));
      await refresh();
    } catch (reason) {
      setActionError(String(reason));
    } finally {
      setFavoritePending(null);
    }
  }

  const reels = featuredReels(library.jobs);
  const active = library.jobs.filter(job => job.state === 'running' || job.state === 'queued').length;
  const selected = library.recordings.find(item => item.id === selectedID);
  const watch = (recording: Recording) => setSelectedID(recording.id);
  const connection = error ? 'Disconnected' : online ? 'Live updates' : loaded ? 'Polling for updates' : 'Connecting';

  return <div className="app">
    <a className="skip-link" href="#page-content" onClick={event => {
      event.preventDefault();
      heading.current?.focus();
    }}>Skip to content</a>
    <AppNav current={page.id} active={active} connection={connection} live={online && !error} refresh={refresh}/>
    <main className="content" id="page-content">
      {error && page.id !== 'settings' && <div className="error" role="alert"><span>{error}</span><button onClick={() => void refresh()}>Retry</button></div>}
      {actionError && <div className="error" role="alert"><span>{actionError}</span><button onClick={() => setActionError('')}>Dismiss</button></div>}
      <div className="page-enter" key={page.id}>
        <h1 ref={heading} tabIndex={-1} className={page.id === 'dashboard' ? 'sr-only' : 'page-title'}>{page.label}</h1>
        {!loaded && page.id !== 'settings' ? <div className="empty" role="status"><LoaderCircle className="spin" size={24}/>
          <p>{error ? 'Waiting for the server' : 'Opening your library…'}</p></div> : <>
          {page.id === 'dashboard' && <Dashboard library={library} reels={reels} openRecording={watch} highlightLink={highlightLink}/>}
          {page.id === 'library' && <LibraryView library={library} reels={reels} filters={filters} setFilters={setFilters}
            openRecording={watch} toggleFavorite={toggleFavorite} favoritePending={favoritePending}/>}
          {page.id === 'highlights' && <Highlights recordings={library.recordings} jobs={library.jobs} canManage={canManage}
            recordingID={recordingID} onSelect={id => { location.hash = highlightLink(id); }} refresh={refresh}/>}
          {page.id === 'daily-reels' && <DailyReels recordings={library.recordings} jobs={library.jobs} refresh={refresh}/>}
          {page.id === 'activity' && <ActivityView jobs={library.jobs} recordings={library.recordings} refresh={refresh}/>}
          {page.id === 'folders' && <WatchFolders recordings={library.recordings} refreshLibrary={refresh} canManage={canManage}/>}
          {page.id === 'publishing' && (canManage
            ? <Publishing removedReels={new Set(library.jobs.filter(job => job.reelRemovedAt).map(job => job.id))}/>
            : <section className="settings-panel">
            <h2>Publishing access</h2>
            <p>Use the WebUI on the server Mac or sign in over HTTPS to manage Discord webhooks and posting schedules.</p>
            <a href="#settings">View settings</a>
          </section>)}
          {page.id === 'calibration' && <Calibration key={hash} location={hash} recordings={library.recordings}/>}
          {page.id === 'settings' && <div className="settings-grid">
            {status && !canManage && <section className="settings-panel settings-access">
              <h2>Access-code-free LAN session</h2>
              <p>Manage highlight selection, existing watches, and standard clip destinations here. Use the WebUI on the server Mac or sign in over HTTPS to add paths, configure API keys, and manage publishing.</p>
            </section>}
            <ClipDestinationSettings canManage={canManage}/>
            <HighlightSelectionSettings/>
            <FinalsIntegrationSettings canManage={canManage}/>
            <NetworkSettings status={status} failed={statusFailed}/>
            <section className="settings-panel"><h2>Server configuration</h2>
              <p>Use <strong>Open Configuration</strong> in the Highlighter menu bar to change host or storage settings. Restart the server to apply them.</p>
              <a className="secondary-button" href="#folders">Manage watch folders</a>
            </section>
            <section className="settings-panel"><h2>Local processing</h2>
              <dl><dt>Originals</dt><dd>Referenced in place</dd><dt>Automatic deletion</dt><dd>Disabled</dd>
                <dt>Media processing</dt><dd>One worker</dd><dt>Event detection</dt><dd>THE FINALS HUD</dd></dl>
              <p>Highlighter is independent and unaffiliated with Embark Studios.</p>
            </section>
          </div>}
        </>}
      </div>
    </main>
    {selected && <RecordingViewer key={selected.id} recording={selected} highlightHref={highlightLink(selected.id)}
      close={() => setSelectedID(null)} toggleFavorite={toggleFavorite} favoritePending={favoritePending}
      onRenamed={recording => { applyRecording(recording); void refresh(); }}/>}
  </div>;
}

function AppNav({current, active, connection, live, refresh}: {
  current: string; active: number; connection: string; live: boolean; refresh: () => Promise<void>;
}) {
  const more = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    const close = (event: PointerEvent) => {
      if (more.current && !more.current.contains(event.target as Node)) more.current.open = false;
    };
    window.addEventListener('pointerdown', close);
    return () => window.removeEventListener('pointerdown', close);
  }, []);
  useEffect(() => { if (more.current) more.current.open = false; }, [current]);

  return <header className="app-header">
    <div className="header-inner">
      <a className="brand" href="#dashboard" aria-label="Highlighter home"><img src="/brand/wordmark.png" alt="Highlighter"/></a>
      <nav className="primary-nav" aria-label="Main navigation">
        {primary.map(({id, label, icon: Icon}) => <a key={id} href={`#${id}`} aria-current={current === id ? 'page' : undefined}>
          <Icon size={18} aria-hidden="true"/>{label}
        </a>)}
      </nav>
      <div className="header-actions">
        <span className="connection" title={connection}><i data-live={live}/><span className="sr-only">{connection}</span></span>
        {active > 0 && <a className="active-link" href="#activity"><Activity size={15}/><span>{active} processing</span></a>}
        <button className="icon-button refresh-button" type="button" aria-label="Refresh library" title="Refresh library"
          onClick={() => void refresh()}><RefreshCw size={17}/></button>
        <details className="more-nav" ref={more} onKeyDown={event => {
          if (event.key === 'Escape' && more.current?.open) {
            more.current.open = false;
            more.current.querySelector('summary')?.focus();
          }
        }}>
          <summary aria-label="More tools" title="More tools"><Ellipsis size={21}/><span>More</span></summary>
          <nav aria-label="More tools" className="more-menu">
            {secondary.map(({id, label, icon: Icon}) => <a key={id} href={`#${id}`}
              aria-current={current === id ? 'page' : undefined} onClick={() => { if (more.current) more.current.open = false; }}>
              <Icon size={17} aria-hidden="true"/>{label}
            </a>)}
            {location.protocol === 'https:' && <form method="post" action="/phone/sign-out">
              <button className="secondary-button" type="submit">Sign out</button>
            </form>}
          </nav>
        </details>
      </div>
    </div>
  </header>;
}

createRoot(document.getElementById('root')!).render(<StrictMode><App/></StrictMode>);
