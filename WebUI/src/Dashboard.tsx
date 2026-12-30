import { useEffect, useRef, useState } from 'react';
import { ArrowLeft, ArrowRight, ArrowUpRight, CircleAlert,
  Clapperboard, Film, FolderOpen, FolderPlus, Play, Scissors, Send, VolumeX } from 'lucide-react';
import { Teaser } from './Teaser';
import { duration, gameMode, montageURL, recordingTitle, reelPosterURL, reelURL, request, thumbURL } from './api';
import type { DiscordStatus, Job, Library, Recording } from './api';
import { completedMontages, Cover, FilmScreen, montageCover } from './Archive';
import { ReelLink } from './ReelLink';
import { PlayerForm, playerHistory } from './PlayerForm';
import { CoachIcon } from './CoachIcon';
import { TabPill } from './TabPill';
import { reelTitle } from './DailyReels';
import { HighlightBadges } from './HighlightBadges';
import type { CoachingStatus } from './Coach';
import './dashboard.css';

const date = new Intl.DateTimeFormat(undefined, {day: 'numeric', month: 'short'});
const stamp = new Intl.DateTimeFormat(undefined, {day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit'});
const dateText = (value: string) => date.format(new Date(value));
const dayLabel = (value: string) => dateText(value + 'T12:00:00');

type HomeProps = {
  library: Library;
  reels: Map<string, Job>;
  openRecording: (recording: Recording) => void;
  watching: boolean;
  canManage: boolean;
};

function useHomeDetails(enabled: boolean, revision: string) {
  const [coach, setCoach] = useState<CoachingStatus>();
  const [unavailable, setUnavailable] = useState<string[]>([]);
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!enabled) return;
    const control = new AbortController();
    const signal = control.signal;
    setUnavailable([]);
    const failed = (key: string) => {
      if (!signal.aborted) setUnavailable(keys => [...keys, key]);
    };
    request<CoachingStatus>('coach', 'GET', undefined, signal).then(setCoach).catch(() => failed('coach'));
    return () => control.abort();
  }, [enabled, revision, attempt]);
  useEffect(() => {
    if (!unavailable.length) return;
    const timer = window.setTimeout(() => setAttempt(value => value + 1), 15000);
    return () => window.clearTimeout(timer);
  }, [unavailable]);
  return {coach, unavailable};
}

function usePublishingActivity(enabled: boolean, revision: string) {
  const [discord, setDiscord] = useState<DiscordStatus>();
  const [unavailable, setUnavailable] = useState(false);
  useEffect(() => {
    if (!enabled) return;
    const control = new AbortController();
    const {signal} = control;
    let timer: number;
    async function update() {
      try {
        const status = await request<DiscordStatus>('publishing/discord', 'GET', undefined, signal);
        if (signal.aborted) return;
        setDiscord(status);
        setUnavailable(false);
        timer = window.setTimeout(update, 60000);
      } catch {
        if (signal.aborted) return;
        setUnavailable(true);
        timer = window.setTimeout(update, 15000);
      }
    }
    void update();
    return () => {
      control.abort();
      window.clearTimeout(timer);
    };
  }, [enabled, revision]);
  return {discord, unavailable};
}

export function Dashboard({library, reels, openRecording, watching, canManage}: HomeProps) {
  const ready = library.recordings.filter(item => item.state === 'ready')
    .sort((a, b) => b.recordedAt.localeCompare(a.recordedAt));
  const montages = completedMontages(library);
  const highlights = ready.filter(item => reels.has(item.id));
  const [current, setCurrent] = useState<string>();
  const [back, setBack] = useState(false);
  const [raw, setRaw] = useState(false);
  const [preview, setPreview] = useState<string>();
  const swipe = useRef<{x: number; y: number} | null>(null);
  const selection = Math.max(0, montages.findIndex(job => job.id === current));
  const selected = montages[selection];
  const featured = highlights[0] ?? ready[0];
  const highlight = featured && reels.get(featured.id);
  const previewURL = selected ? montageURL(selected.id) : highlight ? reelURL(highlight.id) : undefined;
  const previewing = !watching && preview !== undefined && preview === previewURL;
  useEffect(() => { if (watching) setPreview(undefined); }, [watching]);
  const revision = library.jobs.filter(job => job.state === 'completed').map(job => job.id).join();
  const details = useHomeDetails(canManage, revision);
  const {discord, unavailable: publishingUnavailable} = usePublishingActivity(canManage, revision);
  const isRecent = (item: Recording) => selected || item.id !== featured?.id;
  const recentHighlights = highlights.filter(isRecent);
  const showRecordings = raw || !recentHighlights.length;
  const latest = (showRecordings ? ready.filter(isRecent) : recentHighlights).slice(0, 3);
  const history = playerHistory(ready, details.coach?.reviews ?? [], ready[0]?.player ?? '');
  const review = history.latest;
  const priority = review?.priorities[0] || review?.practice[0] || review?.summary;
  const cover = selected ? [montageCover(selected.id)] :
    [highlight?.reelPosterTime !== undefined ? reelPosterURL(highlight.id) : undefined, featured?.thumbnail ? thumbURL(featured.id) : undefined];
  const title = selected ? reelTitle(selected) : highlight?.reelTitle?.split(' · ')[0] ?? (featured ? recordingTitle(featured) : 'Add your first recording');
  const label = selected ? 'Watch reel' : highlight ? 'Watch highlight' : 'Play recording';
  const reelID = selected?.id ?? highlight?.id;
  const featuredDay = selected?.montageRequest?.day ? dayLabel(selected.montageRequest.day) : selected ? dateText(selected.createdAt) :
    featured ? dateText(featured.recordedAt) : '';
  const latestPost = discord?.latestPost ?? discord?.deliveries.find(item => item.state === 'posted');
  const deliveryError = discord?.problem || discord?.deliveries[0]?.state === 'failed';
  function switchReel(step: number) {
    setPreview(undefined);
    setBack(step < 0);
    setCurrent(montages[(selection + step + montages.length) % montages.length].id);
  }

  return <div className="home-layout" data-solo={!canManage && !history.rank && !library.scanErrors.length}>
    <section className="home-stage" aria-label="Watch">
      <div className="home-feature" data-direction={back ? 'back' : 'forward'} data-preview={previewing}
        onTouchStart={event => {
          const touch = event.touches[0];
          swipe.current = event.touches.length === 1 && montages.length > 1 && !previewing
            ? {x: touch.clientX, y: touch.clientY} : null;
        }}
        onTouchEnd={event => {
          const start = swipe.current;
          swipe.current = null;
          if (!start) return;
          const dx = event.changedTouches[0].clientX - start.x;
          const dy = event.changedTouches[0].clientY - start.y;
          if (Math.abs(dx) > 45 && Math.abs(dx) > Math.abs(dy) * 1.5) switchReel(dx < 0 ? 1 : -1);
        }}>
        <FilmScreen className="home-screen" frame={{id: selected?.id ?? featured?.id ?? 'empty',
          sources: [...cover, '/embark/arenas/skyway-stadium.jpg']}}/>
        {previewing && <Teaser src={preview} title={title} stop={() => setPreview(undefined)}/>}
        <div className="home-feature-top">
          <span>{previewing ? <VolumeX size={16}/> : selected ? <Clapperboard size={16}/> : highlight ? <Scissors size={16}/> : <Film size={16}/>}
            {selected ? 'Reel' : highlight ? 'Highlight' : 'Recordings'}{featuredDay && <time>{featuredDay}</time>}
          </span>
          {montages.length > 1 && <div className="home-transport">
            <button type="button" aria-label="Previous reel" onClick={() => switchReel(-1)}><ArrowLeft size={18}/></button>
            <span aria-label={`Reel ${selection + 1} of ${montages.length}`} key={selection}>{selection + 1} / {montages.length}</span>
            <button type="button" aria-label="Next reel" onClick={() => switchReel(1)}><ArrowRight size={18}/></button>
          </div>}
        </div>
        <div className="home-feature-body">
          <h2 key={title} aria-live="polite">{title}</h2>
          {!featured && !selected && <p>{library.folders.length ? 'Add a recording to a watched folder.' : 'Choose a folder for Highlighter to watch.'}</p>}
          <div className="home-controls">
            {reelID ? <ReelLink className="home-play" id={reelID}><Play size={16} fill="currentColor"/>{label}</ReelLink>
              : featured ? <button className="home-play" type="button" onClick={() => openRecording(featured)}>
                <Play size={16} fill="currentColor"/>{label}</button>
              : canManage ? <a className="home-play" href="#folders">{library.folders.length ?
                <><FolderOpen size={17}/>Watch folders</> : <><FolderPlus size={17}/>Watch a folder</>}</a>
              : <a className="home-play" href="#library">Open library</a>}
            {previewURL && !previewing && <button type="button" className="home-preview-toggle"
              onClick={() => setPreview(previewURL)}>
              <VolumeX size={16}/>Preview
            </button>}
          </div>
        </div>
      </div>
      {latest.length > 0 && <section className="home-recent" aria-label="Recent footage">
        <div className="home-recent-head">
          <div className="home-switch" role="group" aria-label="Footage type">
            <TabPill active={showRecordings ? 'recordings' : 'highlights'}/>
            <button aria-pressed={!showRecordings} disabled={!recentHighlights.length} onClick={() => setRaw(false)}>Highlights</button>
            <button aria-pressed={showRecordings} onClick={() => setRaw(true)}>Recordings</button>
          </div>
          <a href={showRecordings ? '#library?view=recordings' : '#highlights'}>View all <ArrowUpRight size={16}/></a>
        </div>
        <div className="home-strip" key={String(showRecordings)}>
          {latest.map(recording => {
            const job = showRecordings ? undefined : reels.get(recording.id);
            const name = job?.reelTitle?.split(' · ')[0] || recordingTitle(recording);
            const picture = <><span className="home-shot">
              <Cover sources={[job?.reelPosterTime !== undefined ? reelPosterURL(job.id) : undefined,
                recording.thumbnail ? thumbURL(recording.id) : undefined]}/>
              {job ? <HighlightBadges counts={job.highlightCounts} overlay/> :
                recording.metadata && <small>{duration(recording.metadata.duration)}</small>}
            </span><strong title={name}>{name}</strong>
            <small>{[dateText(recording.recordedAt), gameMode(recording), recording.player].filter(Boolean).join(' · ')}</small></>;
            return job ? <ReelLink key={recording.id} id={job.id}>{picture}</ReelLink> :
              <button key={recording.id} onClick={() => openRecording(recording)}>{picture}</button>;
          })}
        </div>
      </section>}
    </section>

    <aside className="home-side" aria-label="Performance and publishing">
      {(canManage || history.rank) && <section className="home-panel home-performance">
        <PlayerForm history={history} canManage={canManage}/>
        {canManage && <a href={review ? '#coach?review=' + review.jobID : '#coach'} className="home-coach">
          <div className="home-heading"><CoachIcon size={19}/><h2>Coach</h2><ArrowUpRight size={17}/></div>
          {review ? <>
            <p className="home-priority">{priority}</p>
            <small>{dateText(review.recordedAt)} · {review.mode ?? 'Game review'}</small>
          </> : <p>{details.unavailable.includes('coach') ? 'Coaching unavailable' : details.coach ? 'Review a game to get a practice goal.' : 'Loading coaching…'}</p>}
        </a>}
      </section>}
      {library.scanErrors.length > 0 && <a className="home-panel home-alert" href="#folders">
        <CircleAlert size={16}/>Check watch folders<ArrowUpRight size={16}/>
      </a>}
      {canManage && <section className="home-panel home-system">
        <a className="home-discord" href="#publishing">
          <div className="home-heading"><Send size={17}/><h2>Discord</h2><ArrowUpRight size={17}/></div>
          {publishingUnavailable ? <p className="home-alert">Publishing unavailable</p> :
            deliveryError ? <p className="home-alert">Check publishing</p> :
            latestPost ? <><strong>{latestPost.title || 'Latest post'}</strong>
              <small>Posted {stamp.format(new Date(latestPost.postedAt ?? latestPost.createdAt))}</small></> :
            <p>{!discord ? 'Loading posts…' : discord.configured ? 'No posts yet' : 'Set up publishing'}</p>}
          {!publishingUnavailable && discord?.nextPost && <small>Next post · {stamp.format(new Date(discord.nextPost))}</small>}
        </a>
      </section>}
    </aside>
  </div>;
}
