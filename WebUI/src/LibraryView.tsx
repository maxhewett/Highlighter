import { useEffect, useRef } from 'react';
import { ArrowDown, Film, FolderPlus, Grid2X2, List, Play, Scissors, Search, SlidersHorizontal, Star, X } from 'lucide-react';
import { bytes, duration, gameMode, gameModeEvidence, mediaURL, thumbURL } from './api';
import type { Job, Library, Recording } from './api';
import { HighlightBadges, highlightDescription } from './HighlightBadges';
import { RecordingTitle } from './RecordingTitle';
import { VideoPlayer } from './VideoPlayer';

export const initialFilters = {query: '', favorite: false, ready: false, folder: '', sort: 'newest', layout: 'grid'} as const;
export type Filters = {
  query: string; favorite: boolean; ready: boolean; folder: string;
  sort: 'newest' | 'oldest' | 'duration'; layout: 'grid' | 'list';
};

export function LibraryView({library, reels, filters, setFilters, openRecording, toggleFavorite, favoritePending}: {
  library: Library; reels: Map<string, Job>; filters: Filters; setFilters: (filters: Filters) => void;
  openRecording: (recording: Recording) => void; toggleFavorite: (recording: Recording) => void; favoritePending: string | null;
}) {
  const search = filters.query.trim().toLowerCase();
  const items = library.recordings.filter(recording =>
    (!filters.favorite || recording.favorite) && (!filters.ready || recording.state === 'ready') &&
    (!filters.folder || recording.folderID === filters.folder) &&
    `${recording.title} ${recording.filename} ${recording.player} ${gameMode(recording) ?? ''}`.toLowerCase().includes(search)
  ).sort((a, b) => filters.sort === 'duration' ? (b.metadata?.duration ?? 0) - (a.metadata?.duration ?? 0) :
    filters.sort === 'oldest' ? a.recordedAt.localeCompare(b.recordedAt) : b.recordedAt.localeCompare(a.recordedAt));
  const optionCount = Number(filters.ready) + Number(Boolean(filters.folder)) + Number(filters.sort !== 'newest');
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
          <label className="filter-ready"><input type="checkbox" checked={filters.ready}
            onChange={event => update({ready: event.target.checked})}/> Ready to watch</label>
        </div>
      </details>
      <div className="view-toggle" role="group" aria-label="Library layout">
        <button className="icon-button" aria-label="Grid view" aria-pressed={filters.layout === 'grid'}
          onClick={() => update({layout: 'grid'})}><Grid2X2 size={16}/></button>
        <button className="icon-button" aria-label="List view" aria-pressed={filters.layout === 'list'}
          onClick={() => update({layout: 'list'})}><List size={18}/></button>
      </div>
    </div>
    <p className="library-count" role="status">{items.length} {items.length === 1 ? 'recording' : 'recordings'}</p>
    {items.length ? <div className={`media-${filters.layout}`}>{items.map(recording =>
      <RecordingCard key={recording.id} recording={recording} reel={reels.get(recording.id)}
        openRecording={openRecording} favorite={() => toggleFavorite(recording)} favoritePending={Boolean(favoritePending)}/>)}</div>
      : <section className="empty">
        {library.recordings.length ? <><Search size={28}/><h2>No matching recordings</h2>
          <button className="secondary-button" onClick={() => setFilters({...initialFilters, layout: filters.layout})}>Clear filters</button></>
          : <><FolderPlus size={30}/><h2>No recordings yet</h2><a className="primary-button" href="#folders">Add a watch folder</a></>}
      </section>}
  </>;
}

export function RecordingCard({recording, reel, openRecording, favorite, favoritePending}: {
  recording: Recording; reel?: Job; openRecording: (recording: Recording) => void;
  favorite?: () => void; favoritePending?: boolean;
}) {
  const ready = recording.state === 'ready';
  const mode = gameMode(recording);
  const meta = [mode ?? (recording.game === 'the-finals' ? 'THE FINALS' : recording.game), new Date(recording.recordedAt).toLocaleDateString()];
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
      <strong className="media-title" title={recording.title}>{recording.title}</strong>
      <span className="media-meta" title={mode ? gameModeEvidence(recording) : undefined}>{meta.join(' · ')}</span>
      {recording.error && <p className="media-error">{recording.error}</p>}
    </div>
  </>;

  return <article className="media-card">
    {ready ? <button type="button" className="recording-card-action" aria-label={`Play ${recording.title}`}
      aria-description={highlightDescription(reel?.highlightCounts)} onClick={() => openRecording(recording)}>{content}</button>
      : <div className="recording-card-action">{content}</div>}
    {favorite && <button className="icon-button favorite" type="button" aria-label={recording.favorite ? 'Remove favorite' : 'Add favorite'}
      title={recording.favorite ? 'Remove favorite' : 'Add favorite'} aria-pressed={recording.favorite} disabled={favoritePending}
      onClick={favorite}><Star size={17} fill={recording.favorite ? 'currentColor' : 'none'}/></button>}
  </article>;
}

export function RecordingViewer({recording, highlightHref, close, toggleFavorite, favoritePending, onRenamed}: {
  recording: Recording; highlightHref: string; close: () => void; toggleFavorite: (recording: Recording) => void;
  favoritePending: string | null; onRenamed: (recording: Recording) => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const viewer = dialog.current;
    viewer?.showModal();
    return () => viewer?.close();
  }, []);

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
    <header><h2 id="viewer-title">{recording.title}</h2>
      <button className="icon-button" aria-label="Close viewer" autoFocus onClick={close}><X size={21}/></button>
    </header>
    <VideoPlayer label="Original recording" autoPlay src={mediaURL(recording.id)}
      poster={recording.thumbnail ? thumbURL(recording.id) : undefined}/>
    <div className="viewer-meta">
      <span>{recording.metadata ? `${recording.metadata.height}p · ${duration(recording.metadata.duration)} · ${bytes(recording.fileSize)}` : 'Metadata pending'}</span>
      <div>
        {recording.game === 'the-finals' && <a className="secondary-button" href={highlightHref} onClick={close}><Scissors size={16}/> Highlights</a>}
        <button className="icon-button" type="button" aria-label={recording.favorite ? 'Remove favorite' : 'Add favorite'}
          aria-pressed={recording.favorite} disabled={Boolean(favoritePending)} onClick={() => toggleFavorite(recording)}>
          <Star size={18} fill={recording.favorite ? 'currentColor' : 'none'}/>
        </button>
      </div>
    </div>
    <details className="recording-details"><summary>Recording details</summary>
      <p>{recording.filename}{recording.metadata ? ` · ${recording.metadata.frameRate.toFixed(2)} fps · ${recording.metadata.codec}` : ''}</p>
      <RecordingTitle recording={recording} onSaved={onRenamed}/>
    </details>
    {recording.metadata?.playbackCompatible === false && <p className="compatibility">This format may require a local video player.</p>}
  </dialog>;
}
