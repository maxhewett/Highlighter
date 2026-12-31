import { useEffect, useRef, useState } from 'react';
import { ArrowDown, Film, FolderPlus, Grid2X2, List, Play, Scissors, Search, SlidersHorizontal, Star, X } from 'lucide-react';
import { bytes, customRecordingTitle, duration, gameMode, gameModeEvidence, mediaURL, recordingLoadouts, recordingTitle, request, thumbURL } from './api';
import { LoadoutStrip } from './LoadoutStrip';
import type { Job, Library, Recording, RecordingTimeline } from './api';
import { HighlightBadges, highlightDescription } from './HighlightBadges';
import { RecordingTitle } from './RecordingTitle';
import { VideoPlayer } from './VideoPlayer';
import { TabPill } from './TabPill';
import { Talking } from './Talking';
import { PlaybackDetails } from './PlaybackDetails';
import { ChildRecordingCard, ChildRecordingViewer, LibraryActions, useConnectedLibrary } from './ConnectedLibrary';

export const initialFilters = {query: '', favorite: false, ready: false, folder: '', sort: 'newest', layout: 'grid'} as const;
export type Filters = {
  query: string; favorite: boolean; ready: boolean; folder: string;
  sort: 'newest' | 'oldest' | 'duration'; layout: 'grid' | 'list';
};

export function LibraryView({library, reels, filters, setFilters, openRecording, toggleFavorite, favoritePending,
  includeChildren, canManage, refreshLocal, linkedChildID, linkedRecordingID, linkedStart}: {
  library: Library; reels: Map<string, Job>; filters: Filters; setFilters: (filters: Filters) => void;
  openRecording: (recording: Recording) => void; toggleFavorite: (recording: Recording) => void; favoritePending: string | null;
  includeChildren: boolean; canManage: boolean; refreshLocal: () => Promise<void>;
  linkedChildID?: string; linkedRecordingID?: string; linkedStart?: number;
}) {
  const search = filters.query.trim().toLowerCase();
  const [source, setSource] = useState('all');
  const {peers, problem, refresh, older, queued, updateRecording} = useConnectedLibrary(includeChildren);
  const linkedPeer = peers.find(peer => peer.child.id === linkedChildID);
  const local = library.recordings.filter(recording =>
    (source === 'all' || source === 'local') &&
    (!filters.favorite || recording.favorite) && (!filters.ready || recording.state === 'ready') &&
    (!filters.folder || recording.folderID === filters.folder) &&
    `${recordingTitle(recording)} ${recording.filename} ${recording.player}`.toLowerCase().includes(search)
  ).map(recording => ({recordedAt: recording.recordedAt, duration: recording.metadata?.duration,
    card: <RecordingCard key={recording.id} recording={recording} reel={reels.get(recording.id)}
      openRecording={openRecording} favorite={() => toggleFavorite(recording)} favoritePending={Boolean(favoritePending)}/>}));
  const shared = peers.flatMap(({child, page}) => {
    if (filters.favorite || filters.folder || (source !== 'all' && source !== child.id)) return [];
    return (page?.recordings ?? []).filter(recording =>
      (!filters.ready || recording.state === 'ready') && `${recording.title} ${child.name}`.toLowerCase().includes(search)
    ).map(recording => ({recordedAt: recording.recordedAt, duration: recording.duration,
      card: <ChildRecordingCard key={child.id + '/' + recording.id} child={child} recording={recording}
        canManage={canManage} onQueued={() => queued(child.id, recording.id)}/>}));
  });
  const items = [...local, ...shared].sort((a, b) => filters.sort === 'duration' ? (b.duration ?? 0) - (a.duration ?? 0) :
    filters.sort === 'oldest' ? a.recordedAt.localeCompare(b.recordedAt) : b.recordedAt.localeCompare(a.recordedAt));
  const optionCount = Number(filters.ready) + Number(Boolean(filters.folder)) + Number(filters.sort !== 'newest') + Number(source !== 'all');
  const options = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    function close(event: PointerEvent) {
      if (options.current && !options.current.contains(event.target as Node)) options.current.open = false;
    }
    document.addEventListener('pointerdown', close);
    return () => document.removeEventListener('pointerdown', close);
  }, []);
  function update(changes: Partial<Filters>) { setFilters({...filters, ...changes}); }

  return <>
    <div className="library-toolbar">
      <label className="search"><Search size={18}/><input type="search" value={filters.query}
        onChange={event => update({query: event.target.value})} placeholder="Search recordings" aria-label="Search recordings"/></label>
      <button className="secondary-button library-favorites" aria-pressed={filters.favorite} type="button"
        onClick={() => update({favorite: !filters.favorite})}><Star size={16} fill={filters.favorite ? 'currentColor' : 'none'}/> Favorites</button>
      <details className="library-options" ref={options} onKeyDown={event => {
        if (event.key !== 'Escape' || !options.current?.open) return;
        options.current.open = false;
        options.current.querySelector('summary')?.focus();
      }}>
        <summary className="secondary-button"><SlidersHorizontal size={16}/> Filters{optionCount > 0 && ` (${optionCount})`}</summary>
        <div className="filter-menu">
          <label><span><ArrowDown size={14}/> Sort by</span>
            <select value={filters.sort} onChange={event => update({sort: event.target.value as Filters['sort']})}>
              <option value="newest">Newest recorded</option><option value="oldest">Oldest recorded</option><option value="duration">Longest</option>
            </select>
          </label>
          {library.folders.length > 1 && <label><span>Watch folder</span><select value={filters.folder}
            onChange={event => update({folder: event.target.value})}>
            <option value="">All folders</option>
            {library.folders.map(folder => <option key={folder.id} value={folder.id}>{folder.path.split('/').filter(Boolean).at(-1) ?? folder.player}</option>)}
          </select></label>}
          {peers.length > 0 && <label><span>Source</span><select value={source} onChange={event => setSource(event.target.value)}>
            <option value="all">All Macs</option><option value="local">This Mac</option>
            {peers.map(peer => <option key={peer.child.id} value={peer.child.id}>{peer.child.name}</option>)}
          </select></label>}
          <label className="filter-ready"><input type="checkbox" checked={filters.ready}
            onChange={event => update({ready: event.target.checked})}/> Ready to watch</label>
        </div>
      </details>
      <div className="view-toggle" role="group" aria-label="Library layout">
        <TabPill active={filters.layout}/>
        <button className="icon-button" aria-label="Grid view" aria-pressed={filters.layout === 'grid'}
          onClick={() => update({layout: 'grid'})}><Grid2X2 size={16}/></button>
        <button className="icon-button" aria-label="List view" aria-pressed={filters.layout === 'list'}
          onClick={() => update({layout: 'list'})}><List size={18}/></button>
      </div>
    </div>
    <div className="library-source-toolbar">
      <p className="library-count" role="status">{items.length} {items.length === 1 ? 'recording' : 'recordings'}</p>
      {includeChildren && <button className="text-button" type="button" onClick={() => void refresh()}>Refresh connected Macs</button>}
      {canManage && <LibraryActions peers={peers} refresh={refresh} refreshLocal={refreshLocal} includeChildren={includeChildren}/>}
    </div>
    {problem && <p role="alert" className="media-error">{problem}</p>}
    {peers.some(peer => peer.detail) && <ul className="library-source-notices">{peers.filter(peer => peer.detail).map(peer =>
      <li key={peer.child.id}><strong>{peer.child.name}</strong><span>{peer.detail}</span></li>)}</ul>}
    {items.length ? <div className={`media-${filters.layout}`}>{items.map(item => item.card)}</div>
      : <section className="empty">
        {library.recordings.length || peers.some(peer => peer.page?.recordings.length) ? <><Search size={28}/><h2>No matching recordings</h2>
          <button className="secondary-button" onClick={() => {
            setSource('all'); setFilters({...initialFilters, layout: filters.layout});
          }}>Clear filters</button></>
          : <><FolderPlus size={30}/><h2>No recordings yet</h2><a className="primary-button" href="#folders">Add a watch folder</a></>}
      </section>}
    <div className="settings-actions library-older">{peers.filter(peer =>
      peer.page?.next && !filters.favorite && !filters.folder && (source === 'all' || source === peer.child.id)).map(peer =>
      <button className="secondary-button" type="button" key={peer.child.id} onClick={() => void older(peer)}>Older recordings from {peer.child.name}</button>)}</div>
    {linkedPeer && linkedRecordingID && <ChildRecordingViewer key={linkedPeer.child.id + '/' + linkedRecordingID}
      child={linkedPeer.child} id={linkedRecordingID} initial={linkedPeer.page?.recordings.find(row => row.id === linkedRecordingID)}
      startAt={linkedStart} updateRecording={updateRecording} close={() => { location.hash = 'library?view=recordings'; }}/>}
  </>;
}

export function RecordingCard({recording, reel, openRecording, favorite, favoritePending}: {
  recording: Recording; reel?: Job; openRecording: (recording: Recording) => void;
  favorite?: () => void; favoritePending?: boolean;
}) {
  const ready = recording.state === 'ready';
  const mode = gameMode(recording);
  const title = recordingTitle(recording);
  const loadouts = recordingLoadouts(recording);
  const meta = customRecordingTitle(recording)
    ? [mode, new Date(recording.recordedAt).toLocaleDateString()].filter(Boolean).join(' · ') : recording.filename;
  const content = <>
    <div className="thumbnail">
      {recording.thumbnail
        ? <img src={thumbURL(recording.id)} alt="" loading="lazy"/>
        : <div className="thumbnail-placeholder"><Film size={27}/></div>}
      <HighlightBadges counts={reel?.highlightCounts} overlay/>
      {ready && <span className="play-overlay"><Play size={19} fill="currentColor"/></span>}
      <span className="duration">{recording.metadata ? duration(recording.metadata.duration) : recording.state}</span>
    </div>
    <div className="media-info">
      <strong className="media-title" title={title}>{title}</strong>
      <span className="media-meta" title={customRecordingTitle(recording) ? gameModeEvidence(recording) : recording.filename}>{meta}</span>
      <LoadoutStrip loadouts={loadouts}/>
      {recording.error && <p className="media-error">{recording.error}</p>}
    </div>
  </>;

  return <article className="media-card">
    {ready ? <button type="button" className="recording-card-action" aria-label={`Play ${title}`}
      aria-description={highlightDescription(reel?.highlightCounts)} onClick={() => openRecording(recording)}>{content}</button>
      : <div className="recording-card-action">{content}</div>}
    {favorite && <button className="icon-button favorite" type="button" aria-label={recording.favorite ? 'Remove favorite' : 'Add favorite'}
      title={recording.favorite ? 'Remove favorite' : 'Add favorite'} aria-pressed={recording.favorite} disabled={favoritePending}
      onClick={favorite}><Star size={17} fill={recording.favorite ? 'currentColor' : 'none'}/></button>}
  </article>;
}

export function RecordingViewer({recording, highlightHref, analysisKey, close, toggleFavorite, favoritePending, canEdit, voiceCheck, onRenamed, startAt}: {
  recording: Recording; highlightHref: string; close: () => void; toggleFavorite: (recording: Recording) => void;
  analysisKey?: string; favoritePending: string | null; canEdit: boolean; onRenamed: (recording: Recording) => void; startAt?: number;
  voiceCheck?: string;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const player = useRef<HTMLVideoElement>(null);
  const [timeline, setTimeline] = useState<RecordingTimeline>();
  const [markerError, setMarkerError] = useState(false);
  useEffect(() => {
    const viewer = dialog.current;
    viewer?.showModal();
    return () => viewer?.close();
  }, []);
  useEffect(() => {
    if (!analysisKey) return;
    const controller = new AbortController();
    setMarkerError(false);
    void request<RecordingTimeline>(`recordings/${recording.id}/events`, 'GET', undefined, controller.signal)
      .then(setTimeline).catch(() => { if (!controller.signal.aborted) setMarkerError(true); });
    return () => controller.abort();
  }, [analysisKey, recording.id]);

  return <dialog ref={dialog} className="viewer" aria-labelledby="viewer-title"
    onCancel={event => {
      event.preventDefault();
      if (!event.currentTarget.querySelector("[data-expanded='true']")) close();
    }}
    onClick={event => {
      if (event.target !== event.currentTarget) return;
      const rect = event.currentTarget.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close();
    }}>
    <header><h2 id="viewer-title">{recordingTitle(recording)}</h2>
      <button className="icon-button" aria-label="Close viewer" autoFocus onClick={close}><X size={21}/></button>
    </header>
    <VideoPlayer label="Original recording" videoRef={player} autoPlay src={mediaURL(recording.id)} markers={timeline?.markers}
      onLoadedMetadata={event => {
        if (startAt !== undefined && Number.isFinite(startAt) && startAt >= 0 && startAt < event.currentTarget.duration)
          event.currentTarget.currentTime = startAt;
      }}
      poster={recording.thumbnail ? thumbURL(recording.id) : undefined}/>
    {voiceCheck && <Talking recording={recording} recordingID={recording.id} check={voiceCheck} video={player}
      jump={time => { if (player.current) player.current.currentTime = time; }}/>}
    {markerError && <p className="compatibility" role="status">Event markers could not be loaded.</p>}
    <PlaybackDetails actions={<>
        {recording.game === 'the-finals' && <a href={highlightHref} onClick={close}><Scissors size={15}/> Highlights</a>}
        {canEdit && <button type="button" aria-label={recording.favorite ? 'Remove favorite' : 'Add favorite'}
          aria-pressed={recording.favorite} disabled={Boolean(favoritePending)} onClick={() => toggleFavorite(recording)}>
          <Star size={16} fill={recording.favorite ? 'currentColor' : 'none'}/>
        </button>}
      </>}
      details={<>
        <dl className="playback-facts">
          <div><dt>File name</dt><dd>{recording.filename}</dd></div>
          {recording.metadata && <div><dt>Video</dt><dd>{recording.metadata.height}p · {Math.round(recording.metadata.frameRate * 100) / 100} fps · {recording.metadata.codec}</dd></div>}
          <div><dt>File size</dt><dd>{bytes(recording.fileSize)}</dd></div>
        </dl>
        {canEdit && <div className="playback-detail-actions"><RecordingTitle recording={recording} onSaved={onRenamed}/></div>}
      </>}/>
    {recording.metadata?.playbackCompatible === false && <p className="compatibility">This format may require a local video player.</p>}
  </dialog>;
}
