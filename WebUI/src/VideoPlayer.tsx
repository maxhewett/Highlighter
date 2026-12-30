import { useEffect, useMemo, useRef, useState } from 'react';
import type { KeyboardEvent, ReactEventHandler, RefObject } from 'react';
import { AudioLines, ChevronDown, CircleDollarSign, Crosshair, Flag, Frown, Handshake, HeartPulse, Laugh, LoaderCircle, Maximize, Minimize, Pause, Play, RotateCcw, RotateCw, ShieldCheck, Skull, UsersRound, Volume2, VolumeX } from 'lucide-react';
import { cueNames } from './api';
import type { HUDCue, ScanRange } from './api';
import type { PlaybackMarker } from './playback-events';
import './video-player.css';

type VideoPlayerProps = {
  src: string;
  label: string;
  poster?: string;
  autoPlay?: boolean;
  videoRef?: RefObject<HTMLVideoElement | null>;
  onLoadedMetadata?: ReactEventHandler<HTMLVideoElement>;
  playStarts?: number[];
  playbackRange?: ScanRange;
  markers?: PlaybackMarker[];
  showMarkersByDefault?: boolean;
};

type SafariVideo = HTMLVideoElement & {
  webkitEnterFullscreen?: () => void;
  webkitExitFullscreen?: () => void;
  webkitDisplayingFullscreen?: boolean;
  webkitSupportsFullscreen?: boolean;
};

const playRates = [0.5, 0.75, 1, 1.25, 1.5, 2];
const seekStep = 10;

function timeLabel(seconds: number) {
  const total = Math.max(0, Math.floor(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor(total / 60) % 60;
  const secs = String(total % 60).padStart(2, '0');
  return hours ? `${hours}:${String(minutes).padStart(2, '0')}:${secs}` : `${minutes}:${secs}`;
}

const markerIcons = {
  elimination: Crosshair, assist: Handshake, death: Skull, teamWipe: UsersRound, cashoutComplete: CircleDollarSign,
  cashoutSteal: Flag, stealStopped: ShieldCheck, revive: HeartPulse, revivePrompt: HeartPulse, laughter: Laugh, frustration: Frown, reaction: AudioLines,
};

function PlaybackEventIcon({kind}: {kind: HUDCue['kind']}) {
  const Icon = markerIcons[kind];
  return <Icon className={`event-symbol ${kind}`} size={16} aria-hidden="true"/>;
}

export function VideoPlayer({ src, label, poster, autoPlay, videoRef, onLoadedMetadata, playStarts, markers, playbackRange,
  showMarkersByDefault = true }: VideoPlayerProps) {
  const root = useRef<HTMLDivElement>(null);
  const internalVideo = useRef<HTMLVideoElement>(null);
  const fullscreenButton = useRef<HTMLButtonElement>(null);
  const media = videoRef ?? internalVideo;
  const [paused, setPaused] = useState(true);
  const [waiting, setWaiting] = useState(false);
  const [position, setPosition] = useState(0);
  const [duration, setDuration] = useState(0);
  const [aspect, setAspect] = useState<number>();
  const [previewed, setPreviewed] = useState(false);
  const [buffered, setBuffered] = useState<{ start: number; end: number }[]>([]);
  const [{ volume, muted }, setAudio] = useState({ volume: 1, muted: false });
  const [rate, setRate] = useState(1);
  const [fullscreen, setFullscreen] = useState(false);
  const [expanded, setExpanded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [message, setMessage] = useState('');
  const [showMarkers, setShowMarkers] = useState(showMarkersByDefault);
  const [eventSeek, setEventSeek] = useState<{time: number; count: number}>();

  useEffect(() => {
    const video = media.current as SafariVideo | null;
    function syncFullscreen(event: Event) {
      setFullscreen(event.type === 'webkitbeginfullscreen' || document.fullscreenElement === root.current);
    }
    document.addEventListener('fullscreenchange', syncFullscreen);
    video?.addEventListener('webkitbeginfullscreen', syncFullscreen);
    video?.addEventListener('webkitendfullscreen', syncFullscreen);
    return () => {
      document.removeEventListener('fullscreenchange', syncFullscreen);
      video?.removeEventListener('webkitbeginfullscreen', syncFullscreen);
      video?.removeEventListener('webkitendfullscreen', syncFullscreen);
    };
  }, [media]);

  useEffect(() => {
    const player = root.current;
    if (!expanded || !player) return;
    const savedFocus = document.activeElement;
    fullscreenButton.current?.focus({preventScroll: true});
    const handleExpandedKey = (event: globalThis.KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault();
        setExpanded(false);
      } else if (event.key === 'Tab') {
        const controls = Array.from(player.querySelectorAll<HTMLElement>('button, input, select'))
          .filter(control => control.tabIndex >= 0 && !control.matches(':disabled') && control.getClientRects().length);
        const edge = event.shiftKey ? controls[0] : controls.at(-1);
        if (document.activeElement === edge) {
          event.preventDefault();
          (event.shiftKey ? controls.at(-1) : controls[0])?.focus();
        }
      }
    };
    document.addEventListener('keydown', handleExpandedKey);
    return () => {
      document.removeEventListener('keydown', handleExpandedKey);
      if (savedFocus instanceof HTMLElement && player.isConnected && player.contains(savedFocus)) {
        savedFocus.focus({preventScroll: true});
      }
    };
  }, [expanded]);

  const start = playbackRange?.start ?? 0;
  function syncDuration(video: HTMLVideoElement) {
    setDuration(Number.isFinite(video.duration) ? Math.max(0, Math.min(video.duration, playbackRange?.end ?? video.duration) - start) : 0);
  }

  function syncBuffered(video: HTMLVideoElement) {
    const ranges = video.buffered;
    setBuffered(Array.from({ length: ranges.length }, (_, index) => ({ start: ranges.start(index) - start, end: ranges.end(index) - start })));
  }

  async function togglePlayback() {
    const video = media.current;
    if (!video) return;
    setMessage('');
    if (!video.paused && !video.ended) {
      video.pause();
      return;
    }
    if (video.error) {
      setFailed(false);
      video.load();
    }
    try {
      if (playbackRange && video.currentTime >= playbackRange.end - 0.05) video.currentTime = start;
      await video.play();
    } catch (error) {
      if (!video.error && !(error instanceof DOMException && error.name === 'AbortError')) {
        setMessage('Playback could not start. Try pressing play again.');
      }
    }
  }

  function seek(seconds: number) {
    const video = media.current;
    if (!video || !duration || video.readyState === 0) return;
    const next = Math.min(duration, Math.max(0, seconds));
    video.currentTime = start + next;
    setPosition(next);
  }

  function skip(seconds: number) {
    if (media.current) seek(media.current.currentTime - start + seconds);
  }

  function seekEvent(seconds: number) {
    seek(seconds);
    setEventSeek(previous => ({time: seconds, count: (previous?.count ?? 0) + 1}));
  }

  function toggleMute() {
    const video = media.current;
    if (!video) return;
    const unmute = video.muted || video.volume === 0;
    if (unmute && video.volume === 0) video.volume = 1;
    video.muted = !unmute;
  }

  async function toggleFullscreen() {
    const player = root.current;
    const video = media.current as SafariVideo | null;
    if (!player || !video) return;
    setMessage('');
    if (expanded) {
      setExpanded(false);
      return;
    }
    try {
      if (document.fullscreenElement === player) await document.exitFullscreen();
      else if (video.webkitDisplayingFullscreen) video.webkitExitFullscreen?.();
      else {
        if (document.fullscreenEnabled && player.requestFullscreen) {
          try {
            await player.requestFullscreen();
            return;
          } catch (error) {
            if (!video.webkitEnterFullscreen || video.webkitSupportsFullscreen === false) throw error;
          }
        }
        if (video.webkitEnterFullscreen && video.webkitSupportsFullscreen !== false) video.webkitEnterFullscreen();
        else setExpanded(true);
      }
    } catch {
      setExpanded(true);
    }
  }

  function handleKey(event: KeyboardEvent<HTMLDivElement>) {
    const target = event.target as HTMLElement;
    if (event.altKey || event.metaKey || event.ctrlKey || target.closest('input, select, button')) return;
    switch (event.key) {
      case ' ':
      case 'k': void togglePlayback(); break;
      case 'ArrowLeft': skip(-seekStep); break;
      case 'ArrowRight': skip(seekStep); break;
      case 'm': toggleMute(); break;
      case 'f': void toggleFullscreen(); break;
      default: return;
    }
    event.preventDefault();
  }

  const progress = (second: number) => duration ? Math.min(100, Math.max(0, second / duration * 100)) : 0;
  const silent = muted || volume === 0;
  const playbackAction = failed ? 'Retry playback' : paused ? 'Play' : 'Pause';
  const fullscreenAction = fullscreen || expanded ? 'Exit fullscreen' : 'Fullscreen';

  return <div ref={root} className="video-player" role={expanded ? 'dialog' : 'group'}
    aria-modal={expanded || undefined} aria-label={label} data-expanded={expanded} data-playing={!paused && !waiting}
    tabIndex={0} onKeyDown={handleKey}>
    <div className="video-player-stage" style={{aspectRatio: aspect}}>
      <video ref={media} src={src} poster={previewed ? undefined : poster} autoPlay={autoPlay} playsInline
        preload="metadata" tabIndex={-1}
        onLoadedMetadata={event => {
          const video = event.currentTarget;
          if (video.videoWidth && video.videoHeight) setAspect(video.videoWidth / video.videoHeight);
          syncDuration(video);
          syncBuffered(video);
          if (playbackRange) video.currentTime = start;
          onLoadedMetadata?.(event);
          setPosition(video.currentTime - start);
        }}
        onDurationChange={event => syncDuration(event.currentTarget)}
        onProgress={event => syncBuffered(event.currentTarget)}
        onTimeUpdate={event => {
          const video = event.currentTarget;
          if (playbackRange && video.currentTime >= playbackRange.end) {
            video.pause();
            if (video.currentTime > playbackRange.end) video.currentTime = playbackRange.end;
          }
          setPosition(Math.max(0, video.currentTime - start));
        }}
        onSeeking={event => {
          if (event.currentTarget.currentTime > 0) setPreviewed(true);
        }}
        onSeeked={event => {
          setPosition(Math.max(0, event.currentTarget.currentTime - start));
          setWaiting(false);
        }}
        onPlay={() => { setPaused(false); setPreviewed(true); }}
        onPause={() => { setPaused(true); setWaiting(false); }}
        onEnded={() => { setPaused(true); setWaiting(false); }}
        onWaiting={event => setWaiting(!event.currentTarget.paused)}
        onPlaying={() => { setWaiting(false); setMessage(''); }}
        onVolumeChange={event => setAudio({volume: event.currentTarget.volume, muted: event.currentTarget.muted})}
        onRateChange={event => setRate(event.currentTarget.playbackRate)}
        onError={() => { setFailed(true); setPaused(true); setWaiting(false); }}/>
      <button className="video-player-hit" type="button" tabIndex={-1} aria-label={`${playbackAction} video`}
        data-idle={paused || waiting} onClick={() => void togglePlayback()}>
        <span className="video-player-emblem">
          {waiting ? <LoaderCircle className="video-player-spinner" size={28}/> : paused ? <Play size={28}/> : <Pause size={28}/>}
        </span>
      </button>
      {waiting && <span className="video-player-sr" role="status">Buffering video</span>}
    </div>

    <div className="video-player-controls">
      {showMarkers && duration > 0 && !!markers?.length && <EventRail markers={markers} duration={duration} onSeek={seekEvent}/>}
      <div className="video-player-seek">
        <div className="video-player-rail" aria-hidden="true">
          {buffered.map(({start, end}) => <span className="video-player-buffer" key={start}
            style={{left: `${progress(start)}%`, width: `${progress(end) - progress(start)}%`}}/>)}
          <span className="video-player-played" style={{width: `${progress(position)}%`}}/>
          {(!showMarkers || !markers?.length) && playStarts?.filter(second => second > 0 && second < duration).map(second =>
            <span className="video-player-cut" key={second} style={{left: `${progress(second)}%`}}/>)}
        </div>
        {eventSeek && <span key={eventSeek.count} className="video-player-seek-flash" aria-hidden="true"
          style={{left: `${progress(eventSeek.time)}%`}}/>}
        <input type="range" aria-label="Playback position" aria-valuetext={`${timeLabel(position)} of ${timeLabel(duration)}`}
          title={showMarkers && markers?.length ? 'Scrub video or select an event above' : 'Scrub video'}
          min={0} max={duration || 1} step={0.1} value={Math.min(position, duration)} disabled={!duration}
          onChange={event => seek(event.currentTarget.valueAsNumber)}/>
      </div>
      <div className="video-player-toolbar">
        <div className="video-player-cluster">
          <button className="video-player-toggle" type="button" aria-label={playbackAction} title={playbackAction}
            onClick={() => void togglePlayback()}>
            <span className="video-player-toggle-symbol" key={paused ? 'play' : 'pause'}>
              {paused ? <Play size={19}/> : <Pause size={19}/>}
            </span>
          </button>
          <button className="video-player-skip" type="button" aria-label="Back 10 seconds" title="Back 10 seconds"
            disabled={!duration} onClick={() => skip(-seekStep)}><RotateCcw size={20}/><span>10</span></button>
          <button className="video-player-skip" type="button" aria-label="Forward 10 seconds" title="Forward 10 seconds"
            disabled={!duration} onClick={() => skip(seekStep)}><RotateCw size={20}/><span>10</span></button>
        </div>
        <span className="video-player-time"><strong>{timeLabel(position)}</strong><span aria-hidden="true">/</span>
          {duration ? timeLabel(duration) : '–:–'}</span>
        <div className="video-player-cluster video-player-tools">
          {!!markers?.length && <button className="video-player-events-toggle" type="button" aria-label="Event markers"
            aria-pressed={showMarkers} title={showMarkers ? 'Hide event markers' : 'Show event markers'}
            onClick={() => setShowMarkers(value => !value)}><Crosshair size={19}/></button>}
          <button type="button" aria-label={silent ? 'Unmute' : 'Mute'} title={silent ? 'Unmute' : 'Mute'}
            onClick={toggleMute}>{silent ? <VolumeX size={19}/> : <Volume2 size={19}/>}</button>
          <input className="video-player-volume" type="range" aria-label="Volume" title="Volume"
            aria-valuetext={`${Math.round((silent ? 0 : volume) * 100)}%`} min={0} max={1} step={0.05}
            value={silent ? 0 : volume} onChange={event => {
              const video = media.current;
              if (video) { video.volume = event.currentTarget.valueAsNumber; video.muted = false; }
            }}/>
          <label className="video-player-rate">
            <select aria-label="Playback speed" value={rate} title="Playback speed" onChange={event => {
              if (media.current) media.current.playbackRate = Number(event.currentTarget.value);
            }}>
              {playRates.map(speed => <option key={speed} value={speed}>{speed}×</option>)}
            </select>
            <ChevronDown size={11} aria-hidden="true"/>
          </label>
          <button ref={fullscreenButton} type="button" aria-label={fullscreenAction} title={fullscreenAction}
            onClick={() => void toggleFullscreen()}>{fullscreen ? <Minimize size={19}/> : <Maximize size={19}/>}</button>
          <img className="video-player-mark" src="/brand/glyph.png" alt="" width={16} height={16}/>
        </div>
      </div>
    </div>
    {failed || message ? <p className="video-player-message" role="status">
      {failed ? 'This video could not be played. Press Retry playback to try again.' : message}
    </p> : null}
  </div>;
}

function EventRail({markers, duration, onSeek}: {markers: PlaybackMarker[]; duration: number; onSeek: (time: number) => void}) {
  const rail = useRef<HTMLDivElement>(null);
  const menu = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const [width, setWidth] = useState(320);
  const [open, setOpen] = useState<string>();
  const groups = useMemo(() => {
    const buckets: PlaybackMarker[][] = [];
    const minimum = 51 / Math.max(width, 1) * duration;
    for (const marker of markers.filter(item => item.time >= 0 && item.time <= duration).sort((a, b) => a.time - b.time)) {
      const last = buckets.at(-1);
      if (last && marker.time - last[0].time < minimum) last.push(marker);
      else buckets.push([marker]);
    }
    return buckets;
  }, [markers, duration, width]);

  useEffect(() => {
    const element = rail.current;
    if (!element) return;
    const observer = new ResizeObserver(([entry]) => { if (entry.contentRect.width > 0) setWidth(entry.contentRect.width); });
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    if (!open) return;
    menu.current?.querySelector('button')?.focus({preventScroll: true});
    const dismiss = (event: PointerEvent) => {
      if (!rail.current?.contains(event.target as Node)) setOpen(undefined);
    };
    document.addEventListener('pointerdown', dismiss);
    return () => document.removeEventListener('pointerdown', dismiss);
  }, [open]);

  function choose(marker: PlaybackMarker) {
    onSeek(Math.max(marker.clipStart ?? 0, marker.time - 2));
    if (open) trigger.current?.focus({preventScroll: true});
    setOpen(undefined);
  }

  return <div className="video-player-event-rail" ref={rail} role="group" aria-label="Detected gameplay events"
    onKeyDown={event => {
      if (event.key !== 'Escape' || !open) return;
      event.preventDefault(); event.stopPropagation();
      setOpen(undefined); trigger.current?.focus({preventScroll: true});
    }}>
    {groups.map(group => {
      const marker = group[0];
      const position = `${marker.time / duration * 100}%`;
      const multiple = group.length > 1;
      const kinds = [...new Set(group.map(item => item.kind))];
      const inset = kinds.length > 1 ? 23 : 14;
      const description = multiple ? `${group.length} events near ${timeLabel(marker.time)} · ${kinds.map(kind => cueNames[kind]).join(', ')}` : `${cueNames[marker.kind]} at ${timeLabel(marker.time)}`;
      return <div key={marker.id}>
        <button type="button" className={`video-player-event-mark ${multiple ? 'cluster' : marker.kind}`}
          aria-label={description} title={description} aria-expanded={multiple ? open === marker.id : undefined}
          style={{left: `clamp(${inset}px, ${position}, 100% - ${inset}px)`}} onClick={event => {
            if (!multiple) { choose(marker); return; }
            if (open === marker.id) setOpen(undefined);
            else { trigger.current = event.currentTarget; setOpen(marker.id); }
          }}>{kinds.slice(0, 2).map(kind => <PlaybackEventIcon key={kind} kind={kind}/>)}
          {multiple && <span className="event-marker-count" aria-hidden="true">{group.length}</span>}</button>
        {open === marker.id && multiple && <div ref={menu} className="video-player-event-list" role="group"
          aria-label={description} style={{left: `clamp(0px, ${position} - 90px, 100% - min(220px, 100%))`}}>
          {group.map(item => <button key={item.id} type="button" onClick={() => choose(item)}>
            <PlaybackEventIcon kind={item.kind}/>{cueNames[item.kind]}<time>{timeLabel(item.time)}</time>
          </button>)}
        </div>}
      </div>;
    })}
  </div>;
}
