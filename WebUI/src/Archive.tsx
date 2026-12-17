import { useEffect, useRef, useState } from 'react';
import type { KeyboardEvent } from 'react';
import { ArrowLeft, ArrowRight, ArrowUpRight, Clapperboard, Clock3, Film, History, Play } from 'lucide-react';
import { duration, recordingTitle, reelPosterURL, thumbURL } from './api';
import type { Job, Library, Recording } from './api';
import { HighlightBadges } from './HighlightBadges';

const localStamp = new Intl.DateTimeFormat('en-CA', {year: 'numeric', month: '2-digit', day: '2-digit'});
const longDay = new Intl.DateTimeFormat(undefined, {weekday: 'long', month: 'long', day: 'numeric', year: 'numeric'});
const monthAndYear = new Intl.DateTimeFormat(undefined, {month: 'long', year: 'numeric'});
const shortDay = new Intl.DateTimeFormat(undefined, {month: 'short', day: 'numeric'});
const weekday = new Intl.DateTimeFormat(undefined, {weekday: 'short'});
const clock = new Intl.DateTimeFormat(undefined, {hour: 'numeric', minute: '2-digit'});

function dayKey(date: string) {
  const parts = localStamp.formatToParts(new Date(date));
  return ['year', 'month', 'day'].map(type => parts.find(part => part.type === type)?.value).join('-');
}

function dayDate(day: string) { return new Date(day + 'T12:00:00'); }
function montageCover(id: string) { return '/api/v1/montages/' + encodeURIComponent(id) + '/poster'; }
const recentFirst = (a: Recording, b: Recording) => Date.parse(b.recordedAt) - Date.parse(a.recordedAt);

function completedMontages(library: Library) {
  return library.jobs.filter(job => job.type === 'dailyMontage' && job.state === 'completed' && !job.reelRemovedAt)
    .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
}

function Cover({sources, lazy = false}: {sources: (string | undefined)[]; lazy?: boolean}) {
  const [failed, setFailed] = useState<string[]>([]);
  const url = sources.find(source => source && !failed.includes(source));
  return url ? <img key={url} src={url} alt="" loading={lazy ? 'lazy' : undefined} decoding="async"
    onError={() => setFailed(previous => [...previous, url])}/> : <Film aria-hidden="true"/>;
}

type FilmFrame = {id: string; sources: (string | undefined)[]};

function FilmScreen({className, frame}: {className: string; frame: FilmFrame}) {
  const [splice, setSplice] = useState<{current: FilmFrame; outgoing?: FilmFrame}>({current: frame});
  if (splice.current.id !== frame.id) setSplice({current: frame, outgoing: splice.current});
  return <div className={'cut-screen ' + className} aria-hidden="true">
    {splice.outgoing && <div className="cut-outgoing" key={splice.outgoing.id}>
      <Cover sources={splice.outgoing.sources}/>
    </div>}
    <div className="cut-incoming" data-splice={Boolean(splice.outgoing)} key={frame.id}>
      <Cover sources={frame.sources}/>
    </div>
    {splice.outgoing && <span className="cut-gate" key={frame.id + '-gate'}/>}
  </div>;
}

type DeskFrame = {
  id: string;
  kind: string;
  title: string;
  date: Date;
  sources: (string | undefined)[];
  recording?: Recording;
  href?: string;
};

export function AfterimageHome({library, reels, openRecording, highlightLink, canBuildReels}: {
  library: Library; reels: Map<string, Job>; openRecording: (recording: Recording) => void;
  highlightLink: (id: string) => string; canBuildReels: boolean;
}) {
  const [selection, setSelection] = useState<string>();
  const [direction, setDirection] = useState<'back' | 'forward'>('forward');
  const recent = library.recordings.filter(item => item.state === 'ready').sort(recentFirst).slice(0, 4);
  const latest = completedMontages(library)[0];
  const frames: DeskFrame[] = recent.map(recording => {
    const highlight = reels.get(recording.id);
    return {
      id: recording.id,
      kind: highlight ? 'Highlight' : 'Recording',
      title: highlight?.reelTitle || recordingTitle(recording),
      date: new Date(recording.recordedAt),
      sources: [highlight?.reelPosterTime !== undefined ? reelPosterURL(highlight.id) : undefined,
        recording.thumbnail ? thumbURL(recording.id) : undefined],
      recording,
      href: highlight ? highlightLink(recording.id) : undefined,
    };
  });
  if (latest) frames.unshift({
    id: latest.id, kind: 'Reel', title: latest.montageRequest?.title || 'Highlight reel',
    date: latest.montageRequest?.day ? dayDate(latest.montageRequest.day) : new Date(latest.createdAt),
    sources: [montageCover(latest.id)], href: '#daily-reels?reel=' + encodeURIComponent(latest.id),
  });
  const index = Math.max(0, frames.findIndex(frame => frame.id === selection));
  const frame = frames[index];

  function choose(next: number) {
    if (next === index || !frames[next]) return;
    setDirection(next < index ? 'back' : 'forward');
    setSelection(frames[next].id);
  }

  return <section className="afterimage-home" aria-labelledby="replay-desk-title">
    <div className="desk-station" data-direction={direction}>
      <div className="desk-copy">
        <h2 id="replay-desk-title">Replay <span>Desk</span></h2>
        <div className="desk-slip" key={frame?.id}>
          {frame ? <>
            <p className="desk-caption"><time>{longDay.format(frame.date)}</time></p>
            <h3>{frame.title}</h3>
            {frame.href
              ? <a className="primary-button" href={frame.href}><Play size={16}/> Watch {frame.kind.toLowerCase()}</a>
              : <button className="primary-button" onClick={() => frame.recording && openRecording(frame.recording)}>
                <Play size={16}/> Play recording
              </button>}
          </> : <>
            <h3>Add your first recording</h3>
            <a className="primary-button" href="#folders">Add a watch folder <ArrowUpRight size={17}/></a>
            {canBuildReels && <a className="text-button" href="#daily-reels?view=new">New reel <ArrowUpRight size={14}/></a>}
          </>}
        </div>
      </div>
      <div className="desk-projector">
        <div className="desk-frame-label">
          <span><span className="desk-channel" aria-hidden="true"/> {frame?.kind ?? 'Library'}</span>
          {frames.length > 1 && <span aria-label={'Frame ' + (index + 1) + ' of ' + frames.length}>{index + 1} / {frames.length}</span>}
        </div>
        <FilmScreen className="desk-screen" frame={{id: frame?.id ?? 'empty',
          sources: [...(frame?.sources ?? []), '/embark/arenas/skyway-stadium.jpg']}}/>
        <div className="desk-frame-footer">
          {frames.length > 1 && <div className="desk-transport">
            <button className="icon-button" onClick={() => choose(index - 1)} disabled={index === 0} aria-label="Previous frame" title="Previous frame"><ArrowLeft size={17}/></button>
            <button className="icon-button" onClick={() => choose(index + 1)} disabled={index === frames.length - 1} aria-label="Next frame" title="Next frame"><ArrowRight size={17}/></button>
          </div>}
          <a href="#time-machine"><History size={16}/> Time Machine <ArrowUpRight size={14}/></a>
        </div>
      </div>
    </div>
    {frames.length > 0 && <section className="desk-contact" aria-labelledby="contact-sheet-title">
      <div className="desk-contact-heading">
        <h3 id="contact-sheet-title">Recent footage</h3>
        {canBuildReels && <a className="secondary-button" href="#daily-reels?view=new"><Clapperboard size={17}/> New reel</a>}
      </div>
      <div className="desk-frames" role="group" aria-label="Choose footage to preview">
        {frames.map((item, itemIndex) => <button key={item.id} type="button" className="desk-thumb"
          aria-pressed={itemIndex === index} onClick={() => choose(itemIndex)}>
          <span className="desk-thumb-picture"><Cover sources={item.sources} lazy/></span>
          <span className="desk-thumb-copy"><strong>{item.title}</strong><small>{shortDay.format(item.date)} · {item.kind}</small></span>
        </button>)}
      </div>
      <a className="text-button desk-library-link" href="#library?view=recordings">View recordings <ArrowUpRight size={15}/></a>
    </section>}
    {library.scanErrors.length > 0 && <a className="text-button" href="#folders">Review watch folder errors <ArrowUpRight size={15}/></a>}
  </section>;
}

type ArchiveDay = {recordings: Recording[]; montages: Job[]};

export function TimeMachine({library, reels, highlightLink, openRecording, canBuildReels}: {
  library: Library; reels: Map<string, Job>; highlightLink: (id: string) => string;
  openRecording: (recording: Recording) => void; canBuildReels: boolean;
}) {
  const [selection, setSelection] = useState<string>();
  const [direction, setDirection] = useState<'back' | 'forward'>('forward');
  const strip = useRef<HTMLDivElement>(null);
  const archive = new Map<string, ArchiveDay>();
  function slot(day: string) {
    let entry = archive.get(day);
    if (!entry) {
      entry = {recordings: [], montages: []};
      archive.set(day, entry);
    }
    return entry;
  }
  for (const recording of library.recordings.filter(recording => recording.state === 'ready').sort(recentFirst)) {
    slot(dayKey(recording.recordedAt)).recordings.push(recording);
  }
  for (const montage of completedMontages(library)) {
    slot(montage.montageRequest?.day ?? dayKey(montage.createdAt)).montages.push(montage);
  }
  const days = [...archive.keys()].sort();
  const day = selection && archive.has(selection) ? selection : days.at(-1);
  const index = day ? days.indexOf(day) : -1;
  const current = day ? archive.get(day) : undefined;
  const firstVisible = Math.max(0, Math.min(days.length - 7, index - 3));
  const visible = days.slice(firstVisible, firstVisible + 7);
  useEffect(() => {
    const reel = strip.current;
    const active = reel?.querySelector('[aria-pressed="true"]');
    if (!reel || !active) return;
    const frame = reel.getBoundingClientRect();
    const tab = active.getBoundingClientRect();
    if (tab.left < frame.left || tab.right > frame.right) {
      const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
      reel.scrollBy({left: (tab.left + tab.right - frame.left - frame.right) / 2,
        behavior: !selection || reduced ? 'instant' : 'smooth'});
    }
  }, [day, selection]);

  function sources(entry: ArchiveDay) {
    const montage = entry.montages[0];
    const recording = entry.recordings.find(item => item.thumbnail);
    return [montage && montageCover(montage.id), recording && thumbURL(recording.id)];
  }

  function select(next: number, moveFocus = false) {
    if (!days[next] || next === index) return;
    setDirection(next < index ? 'back' : 'forward');
    setSelection(days[next]);
    if (moveFocus) requestAnimationFrame(() => strip.current?.querySelector<HTMLButtonElement>('[aria-pressed="true"]')?.focus());
  }

  function handleStripKeys(event: KeyboardEvent<HTMLDivElement>) {
    const move = {ArrowLeft: index - 1, ArrowRight: index + 1, Home: 0, End: days.length - 1};
    const next = move[event.key as keyof typeof move];
    if (next === undefined) return;
    event.preventDefault();
    select(next, true);
  }

  if (!day || !current) return <div className="empty"><History size={28}/><h2>Nothing to rewind yet</h2>
    <p>Imported recordings and completed reels will appear here.</p><a className="text-button" href="#library">Open library <ArrowRight size={16}/></a>
  </div>;

  const date = dayDate(day);
  return <section className="time-machine" aria-label="Browse the archive by date" data-direction={direction}>
    <div className="time-controls">
      <h2>{monthAndYear.format(date)}</h2>
      <label>Jump to date <select value={day} onChange={event => select(days.indexOf(event.target.value))}>
        {[...days].reverse().map(key => <option key={key} value={key}>{longDay.format(dayDate(key))}</option>)}
      </select></label>
    </div>
    <div className="time-reel">
      <div className="time-reel-card">
        <div className="time-reel-copy" key={day}>
          <time dateTime={day}>{longDay.format(date)}</time>
          <p>{current.recordings.length} {current.recordings.length === 1 ? 'recording' : 'recordings'} · {current.montages.length} {current.montages.length === 1 ? 'reel' : 'reels'}</p>
          {canBuildReels && current.recordings.length > 0 &&
            <a className="primary-button" href={'#daily-reels?view=new&sourceDate=' + day}><Clapperboard size={16}/> Build this day</a>}
        </div>
        <FilmScreen className="time-reel-art" frame={{id: day, sources: sources(current)}}/>
      </div>
      <div className="time-strip">
        <button className="time-step" type="button" disabled={index === 0} title="Older" aria-label="Older"
          onClick={() => select(index - 1)}><ArrowLeft size={20}/></button>
        <div className="time-dates" role="group" aria-label="Nearby dates" ref={strip} onKeyDown={handleStripKeys}>
          {visible.map((key, offset) => {
            const item = archive.get(key);
            return item && <button key={key} type="button" className="time-date"
              aria-label={longDay.format(dayDate(key))} aria-pressed={key === day}
              onClick={() => select(firstVisible + offset)}>
              <span className="time-date-picture"><Cover sources={sources(item)} lazy/></span>
              <span>{weekday.format(dayDate(key))} {shortDay.format(dayDate(key))}</span>
            </button>;
          })}
        </div>
        <button className="time-step" type="button" disabled={index === days.length - 1} title="Newer" aria-label="Newer"
          onClick={() => select(index + 1)}><ArrowRight size={20}/></button>
      </div>
    </div>
    <div className="time-entries" key={day}>
      {current.montages.map(job => <a className="archive-row" key={job.id} href={'#daily-reels?reel=' + encodeURIComponent(job.id)}>
        <span className="archive-row-cover"><Cover sources={[montageCover(job.id)]} lazy/></span>
        <span><strong>{job.montageRequest?.title ?? 'Highlight reel'}</strong><small>Reel</small></span><Play size={16}/>
      </a>)}
      {current.recordings.map(recording => {
        const reel = reels.get(recording.id);
        return <div className="time-recording" key={recording.id}>
          <button className="archive-row" onClick={() => openRecording(recording)}>
            <span className="archive-row-cover"><Cover sources={[recording.thumbnail ? thumbURL(recording.id) : undefined]} lazy/></span>
            <span><strong>{recordingTitle(recording)}</strong>
              <small><Clock3 size={13}/>{clock.format(new Date(recording.recordedAt))}
                {recording.metadata && ' · ' + duration(recording.metadata.duration)}</small>
              {reel && <HighlightBadges counts={reel.highlightCounts}/>}</span><Play size={16}/>
          </button>
          {reel && <a className="text-button time-highlight-link" href={highlightLink(recording.id)}>Highlights <ArrowUpRight size={15}/></a>}
        </div>;
      })}
    </div>
  </section>;
}
