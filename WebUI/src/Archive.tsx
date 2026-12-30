import { useMemo, useRef, useState } from 'react';
import type { CSSProperties, KeyboardEvent, WheelEvent } from 'react';
import { ArrowDown, ArrowRight, ArrowUp, Clapperboard, Clock3, Film, History, Play, Scissors } from 'lucide-react';
import { duration, recordingTitle, thumbURL } from './api';
import type { Job, Library, Recording } from './api';
import { HighlightBadges } from './HighlightBadges';
import { ReelLink } from './ReelLink';
import './time-machine.css';

const localStamp = new Intl.DateTimeFormat('en-CA', {year: 'numeric', month: '2-digit', day: '2-digit'});
const longDay = new Intl.DateTimeFormat(undefined, {weekday: 'long', month: 'long', day: 'numeric', year: 'numeric'});
const shortDay = new Intl.DateTimeFormat(undefined, {month: 'short', day: 'numeric'});
const clock = new Intl.DateTimeFormat(undefined, {hour: 'numeric', minute: '2-digit'});

function dayKey(date: string) {
  const parts = localStamp.formatToParts(new Date(date));
  return ['year', 'month', 'day'].map(type => parts.find(part => part.type === type)?.value).join('-');
}

function dayDate(day: string) { return new Date(day + 'T12:00:00'); }
export function montageCover(id: string) { return '/api/v1/montages/' + encodeURIComponent(id) + '/poster'; }
const recentFirst = (a: Recording, b: Recording) => Date.parse(b.recordedAt) - Date.parse(a.recordedAt);

export function completedMontages(library: Library) {
  return library.jobs.filter(job => job.type === 'dailyMontage' && job.state === 'completed' && !job.reelRemovedAt)
    .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
}

export function Cover({sources, lazy = false}: {sources: (string | undefined)[]; lazy?: boolean}) {
  const [failed, setFailed] = useState<string[]>([]);
  const url = sources.find(source => source && !failed.includes(source));
  return url ? <img key={url} src={url} alt="" loading={lazy ? 'lazy' : undefined} decoding="async"
    onError={() => setFailed(previous => [...previous, url])}/> : <Film aria-hidden="true"/>;
}

type FilmFrame = {id: string; sources: (string | undefined)[]};

export function FilmScreen({className, frame}: {className: string; frame: FilmFrame}) {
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

type ArchiveDay = {recordings: Recording[]; montages: Job[]};
type ArchiveProps = {
  library: Library; reels: Map<string, Job>; openRecording: (recording: Recording) => void; canBuildReels: boolean;
};

function groupDays(library: Library) {
  const archive = new Map<string, ArchiveDay>();
  function slot(day: string) {
    const entry = archive.get(day) ?? {recordings: [], montages: []};
    archive.set(day, entry);
    return entry;
  }
  for (const recording of library.recordings.filter(item => item.state === 'ready').sort(recentFirst)) {
    slot(dayKey(recording.recordedAt)).recordings.push(recording);
  }
  for (const montage of completedMontages(library)) {
    slot(montage.montageRequest?.day ?? dayKey(montage.createdAt)).montages.push(montage);
  }
  return {archive, days: [...archive.keys()].sort()};
}

function DayWindow({day, entry, front, reels, openRecording, canBuildReels}: Omit<ArchiveProps, 'library'> & {
  day: string; entry: ArchiveDay; front: boolean;
}) {
  const {recordings, montages} = entry;
  const title = longDay.format(dayDate(day));
  const poster = montages[0] && montageCover(montages[0].id);
  const thumbnail = recordings[0]?.thumbnail ? thumbURL(recordings[0].id) : undefined;
  return <div className="time-window" inert={!front}>
    <header>
      <Cover sources={[poster, thumbnail]}/>
      <time dateTime={day}>{title}</time>
      <span>{recordings.length} {recordings.length === 1 ? 'recording' : 'recordings'} · {montages.length} {montages.length === 1 ? 'reel' : 'reels'}</span>
      {canBuildReels && recordings.length > 0 &&
        <a href={'#daily-reels?view=new&sourceDate=' + day}><Clapperboard size={17}/>Build this day</a>}
    </header>
    <div className="time-entries" data-count={recordings.length + montages.length}>
      {(front ? montages : montages.slice(0, 2)).map(job => <ReelLink className="time-entry" key={job.id} id={job.id}>
        <span className="time-thumb"><Cover sources={[montageCover(job.id)]} lazy/><Play size={18}/></span>
        <span><strong>{job.montageRequest?.title || 'Highlight reel'}</strong><small><Clapperboard size={15}/>Reel</small></span>
      </ReelLink>)}
      {(front ? recordings : recordings.slice(0, 2)).map(recording => {
        const reel = reels.get(recording.id);
        return <div className="time-recording" key={recording.id}>
          <button className="time-entry" onClick={() => openRecording(recording)} aria-haspopup="dialog">
            <span className="time-thumb"><Cover sources={[recording.thumbnail ? thumbURL(recording.id) : undefined]} lazy/><Play size={18}/></span>
            <span><strong>{recordingTitle(recording)}</strong>
              <small><Clock3 size={14}/>{clock.format(new Date(recording.recordedAt))}
                {recording.metadata && ' · ' + duration(recording.metadata.duration)}</small>
              {reel && <HighlightBadges counts={reel.highlightCounts}/>}</span>
          </button>
          {reel && <ReelLink className="time-highlight" id={reel.id}><Scissors size={16}/>Highlights</ReelLink>}
        </div>;
      })}
    </div>
  </div>;
}

export function TimeMachine({library, ...actions}: ArchiveProps) {
  const {archive, days} = useMemo(() => groupDays(library), [library]);
  const [selection, setSelection] = useState<string>();
  const [previous, setPrevious] = useState<string>();
  const touch = useRef<{x: number; y: number} | null>(null);
  const wheel = useRef({delta: 0, last: 0, moved: 0});
  const day = selection && archive.has(selection) ? selection : days.at(-1);
  const index = day ? days.indexOf(day) : -1;
  const stack = useRef<HTMLDivElement>(null);

  if (!day) return <div className="empty"><History size={28}/><h2>Nothing to rewind yet</h2>
    <p>Imported recordings and completed reels will appear here.</p><a className="text-button" href="#library">Open library <ArrowRight size={16}/></a>
  </div>;

  function select(next: number) {
    if (!days[next] || next === index) return;
    if (stack.current?.contains(document.activeElement)) stack.current.focus({preventScroll: true});
    setPrevious(day);
    setSelection(days[next]);
  }

  function onKeyDown(event: KeyboardEvent<HTMLElement>) {
    if (event.altKey || event.ctrlKey || event.metaKey || event.target instanceof HTMLInputElement) return;
    const moves = {ArrowUp: index - 1, ArrowLeft: index - 1, ArrowDown: index + 1, ArrowRight: index + 1, Home: 0, End: days.length - 1};
    const next = moves[event.key as keyof typeof moves];
    if (next === undefined) return;
    event.preventDefault();
    select(next);
  }

  function onWheel(event: WheelEvent<HTMLElement>) {
    if (event.ctrlKey || event.shiftKey) return;
    const list = (event.target as Element).closest('.time-entries');
    if (list && list.scrollHeight > list.clientHeight && Math.abs(event.deltaY) > Math.abs(event.deltaX)) return;
    const state = wheel.current;
    if (event.timeStamp - state.last > 180) state.delta = 0;
    state.last = event.timeStamp;
    const amount = Math.abs(event.deltaX) > Math.abs(event.deltaY) ? event.deltaX : event.deltaY;
    state.delta += amount * (event.deltaMode ? 36 : 1);
    if (Math.abs(state.delta) < 38 || (state.moved && event.timeStamp - state.moved < 440)) return;
    select(index + Math.sign(state.delta));
    state.delta = 0;
    state.moved = event.timeStamp;
  }

  // Keep the outgoing window mounted for a long jump, without loading the entire library.
  const visible = days.slice(Math.max(0, index - 5), index + 3);
  if (previous && archive.has(previous) && !visible.includes(previous)) visible.push(previous);
  const date = longDay.format(dayDate(day));
  const ticks = Math.min(days.length - 1, 60);
  const drift = (index / Math.max(1, days.length - 1) - .5) * 10;
  return <section className="time-machine" aria-label="Browse the archive by date" onKeyDown={onKeyDown}>
    <div className="time-sky" aria-hidden="true" style={{'--drift': drift + '%'} as CSSProperties}/>
    <div className="time-stack" ref={stack} tabIndex={0} role="group" aria-label="Use arrow keys to change dates" onWheel={onWheel}
      onTouchStart={event => {
        const point = event.touches[0];
        touch.current = event.touches.length === 1 ? {x: point.clientX, y: point.clientY} : null;
      }}
      onTouchEnd={event => {
        if (!touch.current) return;
        const dx = event.changedTouches[0].clientX - touch.current.x;
        const dy = event.changedTouches[0].clientY - touch.current.y;
        touch.current = null;
        if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy) * 1.5) select(index - Math.sign(dx));
      }}>
      {visible.map(key => {
        const depth = index - days.indexOf(key);
        return <div key={key} className="time-layer" data-position={depth === 0 ? 'front' : depth > 0 ? 'past' : 'future'}
          style={{'--depth': Math.min(depth, 7), zIndex: 10 - depth} as CSSProperties}
          onClick={depth > 0 ? () => select(index - depth) : undefined}>
          <DayWindow day={key} entry={archive.get(key)!} front={!depth} {...actions}/>
        </div>;
      })}
    </div>
    <div className="time-ruler">
      <button type="button" disabled={index === 0} title="Older" aria-label="Older" onClick={() => select(index - 1)}><ArrowUp/></button>
      <div className="time-track">
        <div className="time-marks" aria-hidden="true">
          {Array.from({length: ticks + 1}, (_, tick) => <i key={tick} data-current={tick === index}>
            {days.length <= 8 && <span>{shortDay.format(dayDate(days[tick]))}</span>}
          </i>)}
        </div>
        <input aria-label="Archive date" aria-valuetext={date} type="range" min={0} max={days.length - 1}
          value={index} disabled={days.length === 1} onChange={event => select(event.target.valueAsNumber)}/>
        <output style={{'--progress': (days.length === 1 ? 50 : index * 100 / (days.length - 1)) + '%'} as CSSProperties}>
          {shortDay.format(dayDate(day))}
        </output>
      </div>
      <button type="button" disabled={index === days.length - 1} title="Newer" aria-label="Newer" onClick={() => select(index + 1)}><ArrowDown/></button>
    </div>
  </section>;
}
