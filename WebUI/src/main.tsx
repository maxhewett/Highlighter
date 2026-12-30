import { StrictMode, useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { createRoot } from 'react-dom/client';
import { Activity, BrainCircuit, CalendarDays, Clock3, Ellipsis, Film, FolderOpen, History, House, LoaderCircle, Palette, RefreshCw, ScanLine, Scissors, Send, Settings, SunMoon } from 'lucide-react';
import type { CSSProperties } from 'react';
import { featuredReels, request } from './api';
import type { Job, Library, Recording, ServerStatus } from './api';
import { Highlights } from './Highlights';
import { Coach } from './Coach';
import { DailyReels } from './DailyReels';
import { Publishing } from './Publishing';
import { WatchFolders } from './WatchFolders';
import { SettingsView } from './SettingsView';
import { Dashboard } from './Dashboard';
import { AfterimageHome, TimeMachine } from './Archive';
import { Calibration } from './Calibration';
import { ActivityView } from './ActivityView';
import { DiagnosticsPanel } from './Diagnostics';
import { LibraryView, RecordingViewer, initialFilters } from './LibraryView';
import { GamesLibrary } from './GamesLibrary';
import { People } from './People';
import { TroubleshootingPanel } from './Troubleshooting';
import type { Filters } from './LibraryView';
import './tokens.css';
import './styles.css';
import './afterimage.css';

const primary = [
  {id: 'dashboard', label: 'Home', icon: House},
  {id: 'library', label: 'Library', icon: Film},
  {id: 'highlights', label: 'Highlights', icon: Scissors},
  {id: 'daily-reels', label: 'Reels', icon: CalendarDays},
  {id: 'coach', label: 'Coach', icon: BrainCircuit},
] as const;
const secondary = [
  {id: 'time-machine', label: 'Time Machine', icon: History},
  {id: 'activity', label: 'Activity', icon: Activity},
  {id: 'folders', label: 'Watch folders', icon: FolderOpen},
  {id: 'publishing', label: 'Publishing', icon: Send},
  {id: 'calibration', label: 'HUD calibration', icon: ScanLine},
  {id: 'settings', label: 'Settings', icon: Settings},
] as const;
const sections = [...primary, ...secondary];
const emptyLibrary: Library = {recordings: [], jobs: [], folders: [], scanErrors: []};
const highlightLink = (id: string) => `#highlights?${new URLSearchParams({recording: id})}`;
const isAfterimage = () => document.documentElement.dataset.theme === 'afterimage';
function subscribeToAppearance(listener: () => void) {
  document.addEventListener('highlighter-appearance', listener);
  return () => document.removeEventListener('highlighter-appearance', listener);
}

function App() {
  const [hash, setHash] = useState(location.hash);
  const afterimage = useSyncExternalStore(subscribeToAppearance, isAfterimage);
  const [path, query] = hash.slice(1).split('?');
  const page = sections.find(item => item.id === path) ?? primary[0];
  const params = new URLSearchParams(query);
  const recordingID = params.get('recording');
  const recordingsView = params.get('view') === 'recordings' || Boolean(recordingID);
  const seekTime = params.has('at') ? Number(params.get('at')) : undefined;
  const focusSkipped = page.id === 'settings' && params.get('focus') === 'skipped';
  const [status, setStatus] = useState<ServerStatus>();
  const canManage = status?.canManageSettings ?? status?.localOnly ?? false;
  const peopleView = canManage && !recordingsView && params.get('view') === 'people';
  const canBuildReels = location.protocol !== 'https:' || canManage;
  const focusedReel = page.id === 'daily-reels' && (params.has('reel') || (params.get('view') === 'new' && canBuildReels));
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
  const [manualSync, setManualSync] = useState(false);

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
    if (focusSkipped) {
      const skipped = document.getElementById('skipped-recordings');
      skipped?.scrollIntoView({block: 'start', behavior: 'instant'});
      skipped?.focus({preventScroll: true});
    }
  }, [page.id, focusSkipped]);

  const refresh = useCallback(async () => {
    const id = ++refreshID.current;
    try {
      const [snapshot, currentStatus] = await Promise.all([
        request<Library>('library'), request<ServerStatus>('status').catch(() => undefined),
      ]);
      if (id !== refreshID.current) return;
      setLibrary(snapshot);
      if (currentStatus) setStatus(currentStatus);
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
  const running = library.jobs.find(job => job.state === 'running');
  const queued = library.jobs.filter(job => job.state === 'queued').length;
  const selected = library.recordings.find(item => item.id === (selectedID ?? (page.id === 'library' && !params.has('child') ? recordingID : null)));
  const watch = (recording: Recording) => setSelectedID(recording.id);
  const connection = error ? 'Disconnected' : online ? 'Live updates' : loaded ? 'Polling for updates' : 'Connecting';
  async function syncLibrary() {
    setManualSync(true);
    try { await refresh(); } finally { setManualSync(false); }
  }

  return <div className="app">
    <a className="skip-link" href="#page-content" onClick={event => {
      event.preventDefault();
      heading.current?.focus();
    }}>Skip to content</a>
    <AppNav current={page.id} running={running} queued={queued} libraryLoaded={loaded}
      connection={connection} live={online && !error} refresh={syncLibrary} syncing={manualSync} afterimage={afterimage}/>
    <main className="content" id="page-content">
      {error && page.id !== 'settings' && <div className="error" role="alert"><span>{error}</span><button onClick={() => void refresh()}>Retry</button></div>}
      {actionError && <div className="error" role="alert"><span>{actionError}</span><button onClick={() => setActionError('')}>Dismiss</button></div>}
      <div className="page-enter" key={page.id} data-page={page.id}>
        <h1 ref={heading} tabIndex={-1} className={page.id === 'dashboard' || focusedReel ? 'sr-only' : 'page-title'}>{page.label}</h1>
        {!loaded && page.id !== 'settings' ? <div className="empty" role="status"><LoaderCircle className="spin" size={24}/>
          <p>{error ? 'Waiting for the server' : 'Opening your library…'}</p></div> : <>
          {page.id === 'dashboard' && (afterimage
            ? <AfterimageHome library={library} reels={reels} openRecording={watch} highlightLink={highlightLink} canBuildReels={canBuildReels}/>
            : <Dashboard library={library} reels={reels} openRecording={watch} highlightLink={highlightLink} canBuildReels={canBuildReels}/>)}
          {page.id === 'time-machine' && <TimeMachine library={library} reels={reels}
            openRecording={watch} highlightLink={highlightLink} canBuildReels={canBuildReels}/>}
          {page.id === 'library' && <>
            <nav className="activity-tabs library-tabs" aria-label="Library views">
              <a className="secondary-button" href="#library" aria-current={!recordingsView && !peopleView ? 'page' : undefined}>Games</a>
              <a className="secondary-button" href="#library?view=recordings" aria-current={recordingsView ? 'page' : undefined}>Recordings</a>
              {canManage && <a className="secondary-button" href="#library?view=people" aria-current={peopleView ? 'page' : undefined}>People</a>}
            </nav>
            {recordingsView
              ? <LibraryView library={library} reels={reels} filters={filters} setFilters={setFilters}
                openRecording={watch} toggleFavorite={toggleFavorite} favoritePending={favoritePending} refreshLocal={refresh}
                canManage={canManage} includeChildren={status?.instanceRole === 'parent'}
                linkedChildID={params.get('child') ?? undefined} linkedRecordingID={recordingID ?? undefined} linkedStart={seekTime}/>
              : peopleView ? <People recordings={library.recordings} jobs={library.jobs}/> : <GamesLibrary/>}
          </>}
          {page.id === 'highlights' && <Highlights recordings={library.recordings} jobs={library.jobs} canManage={canManage}
            includeChildSources={status?.instanceRole === 'parent'}
            recordingID={recordingID} onSelect={id => { location.hash = highlightLink(id); }} refresh={refresh}/>}
          {page.id === 'daily-reels' && <DailyReels recordings={library.recordings} jobs={library.jobs} canManage={canManage} canEdit={canBuildReels}
            includeChildSources={status?.instanceRole === 'parent'} sourceDate={params.get('sourceDate') ?? undefined}
            linkedReelID={params.get('reel') ?? undefined} creating={params.get('view') === 'new'} refresh={refresh}/>}
          {page.id === 'coach' && <Coach recordings={library.recordings} jobs={library.jobs} canManage={canManage} refresh={refresh} linkedReviewID={params.get('review') ?? undefined}/>}
          {page.id === 'activity' && <>
            {canManage && <nav className="activity-tabs" aria-label="Activity views">
              <a className="secondary-button" href="#activity" aria-current={!params.get('view') ? 'page' : undefined}>Jobs</a>
              <a className="secondary-button" href="#activity?view=logs" aria-current={params.get('view') === 'logs' ? 'page' : undefined}>Logs</a>
              <a className="secondary-button" href="#activity?view=troubleshoot" aria-current={params.get('view') === 'troubleshoot' ? 'page' : undefined}>Troubleshoot</a>
            </nav>}
            {canManage && params.get('view') === 'logs' ? <DiagnosticsPanel/> :
              canManage && params.get('view') === 'troubleshoot' ? <TroubleshootingPanel/> :
              <ActivityView jobs={library.jobs} recordings={library.recordings} refresh={refresh} canManage={canManage}/>}
          </>}
          {page.id === 'folders' && <WatchFolders recordings={library.recordings} refreshLibrary={refresh} canManage={canManage}/>}
          {page.id === 'publishing' && (canManage
            ? <Publishing removedReels={new Set(library.jobs.filter(job => job.reelRemovedAt).map(job => job.id))}/>
            : <section className="settings-panel">
            <h2>Publishing access</h2>
            <p>This address is configured for limited settings. Use a full-access Highlighter address to manage Discord.</p>
            <a href="#settings?section=network">View settings</a>
          </section>)}
          {page.id === 'calibration' && <Calibration key={hash} location={hash} recordings={library.recordings}/>}
          {page.id === 'settings' && <SettingsView section={params.get('section')} version={status?.version}
            canManage={canManage} limited={Boolean(status && !canManage)} recordings={library.recordings} jobs={library.jobs}
            libraryLoaded={loaded} libraryError={error} onRecordingUpdated={applyRecording} refresh={refresh}/>}
        </>}
      </div>
    </main>
    {selected && <RecordingViewer key={selected.id} recording={selected} highlightHref={highlightLink(selected.id)}
      startAt={page.id === 'library' && recordingID === selected.id ? seekTime : undefined}
      analysisKey={library.jobs.find(job => job.recordingID === selected.id && job.type === 'highlightReel' && job.state === 'completed')?.id}
      close={() => {
        setSelectedID(null);
        if (page.id === 'library' && recordingID) {
          params.delete('recording');
          params.delete('at');
          location.hash = params.size ? 'library?' + params.toString() : 'library';
        }
      }} toggleFavorite={toggleFavorite} favoritePending={favoritePending}
      canEdit={location.protocol !== 'https:' || canManage}
      onRenamed={recording => { applyRecording(recording); void refresh(); }}/>}
  </div>;
}

function AppNav({current, running, queued, libraryLoaded, connection, live, refresh, syncing, afterimage}: {
  current: string; running?: Job; queued: number; libraryLoaded: boolean; connection: string;
  live: boolean; refresh: () => Promise<void>; syncing: boolean; afterimage: boolean;
}) {
  const more = useRef<HTMLDetailsElement>(null);
  const progress = running ? Math.round(100 * Math.min(1, Math.max(0, running.progress))) : undefined;
  const activityText = progress !== undefined ? `Activity · ${progress}% complete${queued ? ` · ${queued} queued` : ''}`
    : queued ? `Activity · ${queued} queued` : libraryLoaded ? 'Activity · Idle' : 'Activity';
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
        {afterimage && <a className="afterimage-nav-history" href="#time-machine" aria-label="Time Machine"
          aria-current={current === 'time-machine' ? 'page' : undefined}>
          <History size={18} aria-hidden="true"/><span>Time Machine</span><small>Rewind</small>
        </a>}
      </nav>
      <div className="header-actions">
        <span className="connection" title={connection}><i data-live={live}/><span className="sr-only">{connection}</span></span>
        <button className="icon-button refresh-button" type="button" aria-label="Refresh library" title="Refresh library"
          aria-busy={syncing} disabled={syncing} onClick={() => void refresh()}><RefreshCw size={17}/></button>
        <a className="icon-button activity-link" href="#activity" aria-label={activityText} title={activityText}
          aria-current={current === 'activity' ? 'page' : undefined}>
          {progress !== undefined ? <>
            <span className="activity-pie" style={{'--progress': `${progress}%`} as CSSProperties} aria-hidden="true"/>
            <span aria-hidden="true">{progress}%</span>
          </> : queued ? <Clock3 size={18} aria-hidden="true"/> : <Activity size={18} aria-hidden="true"/>}
        </a>
        <details className="more-nav" ref={more} onKeyDown={event => {
          if (event.key === 'Escape' && more.current?.open) {
            more.current.open = false;
            more.current.querySelector('summary')?.focus();
          }
        }}>
          <summary aria-label="More tools" title="More tools" data-current={current !== 'activity' && secondary.some(item => item.id === current)}>
            <Ellipsis size={21}/><span>More</span>
          </summary>
          <nav aria-label="More tools" className="more-menu">
            {secondary.filter(item => item.id !== 'activity').map(({id, label, icon: Icon}) => <a key={id} href={`#${id}`}
              aria-current={current === id ? 'page' : undefined} onClick={() => { if (more.current) more.current.open = false; }}>
              <Icon size={17} aria-hidden="true"/>{label}
            </a>)}
            <button className="appearance-toggle" type="button" data-appearance-toggle aria-pressed={afterimage}>
              <Palette size={17} aria-hidden="true"/> Afterimage theme
            </button>
            {afterimage && <label className="appearance-color">
              <SunMoon size={17} aria-hidden="true"/><span>Color scheme</span>
              <select data-color-preference-control defaultValue={document.documentElement.dataset.colorPreference ?? 'system'}>
                <option value="system">System</option><option value="light">Light</option><option value="dark">Dark</option>
              </select>
            </label>}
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
