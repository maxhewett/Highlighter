import { useEffect, useRef, useState } from 'react';
import { ArrowLeft, CalendarClock, CalendarDays, ChevronRight, Clapperboard, Download, Film, MessageSquareText, Play, Plus, RotateCcw, Settings2, VolumeX } from 'lucide-react';
import { Teaser } from './Teaser';
import { ReelLink, reelLink } from './ReelLink';
import { TabPill } from './TabPill';
import { VideoPlayer } from './VideoPlayer';
import { Talking } from './Talking';
import { PlaybackDetails } from './PlaybackDetails';
import { playbackTimeline, playbackTitle } from './playback-events';
import { DiscordReelButton } from './Publishing';
import { CopyLogs } from './Diagnostics';
import { DiscordMessage, useReplyInbox } from './SwiftBotReplies';
import { PlayerRankMark } from './LoadoutStrip';
import { bytes, duration, featuredReels, montageURL, recordingTitle, request, signedRankScore } from './api';
import type { DailyMontageRequest, DiscordSchedule, DiscordStatus, Job, MontageComment, MontagePlayerCard, MontageReport, Recording, ReelCadence } from './api';
import './daily-reels.css';

const localTimeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const stateNames: Record<Job['state'], string> = {
  queued: 'Queued', running: 'Building', completed: 'Ready', failed: 'Failed', cancelled: 'Cancelled',
};
const reelsHome = '#daily-reels';
const newReel = '#daily-reels?view=new';

type ReelPeriod = 'session' | 'week' | 'month' | 'season' | 'custom' | 'best';
type ReelDraft = Omit<DailyMontageRequest, 'title' | 'players'> & {title: string; players: string; period: ReelPeriod};
type ReelWindow = Pick<DailyMontageRequest, 'day' | 'throughDay' | 'fromTime' | 'throughTime' | 'bestOf'>;
const cadenceFor: Partial<Record<ReelPeriod, ReelCadence>> = {session: 'daily', week: 'weekly', month: 'monthly', season: 'rankedSeason'};
const periodTabs = [['best', 'Best of'], ['session', 'Session'], ['week', 'Weekly'], ['month', 'Monthly'], ['season', 'Ranked season'], ['custom', 'Custom']] as const;

function clockFor(timeZone: string) {
  return new Intl.DateTimeFormat('en-CA', {
    calendar: 'gregory', numberingSystem: 'latn', timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  });
}

function localStamp(formatter: Intl.DateTimeFormat, value: Date) {
  const parts = Object.fromEntries(formatter.formatToParts(value).map(({type, value}) => [type, value]));
  return {day: `${parts.year}-${parts.month}-${parts.day}`, time: `${parts.hour}:${parts.minute}`};
}

function dateValue(day: string) {
  return new Date(day + 'T00:00:00Z');
}

function shiftDay(day: string, amount: number) {
  const date = dateValue(day);
  date.setUTCDate(date.getUTCDate() + amount);
  return date.toISOString().slice(0, 10);
}

function weekOf(day: string) {
  const monday = shiftDay(day, -((dateValue(day).getUTCDay() + 6) % 7));
  return {day: monday, throughDay: shiftDay(monday, 6)};
}

function monthOf(day: string) {
  const start = day.slice(0, 7) + '-01';
  const next = dateValue(start);
  next.setUTCMonth(next.getUTCMonth() + 1);
  return {day: start, throughDay: shiftDay(next.toISOString().slice(0, 10), -1)};
}

function isWeek(source: ReelWindow) {
  return Boolean(source.day && !source.fromTime && !source.throughTime && source.throughDay &&
    dateValue(source.day).getUTCDay() === 1 && source.throughDay === shiftDay(source.day, 6));
}

const sessionDate = new Intl.DateTimeFormat(undefined, {day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC'});

export function sessionLabel(source: ReelWindow) {
  if (source.bestOf) return source.bestOf.days ? `Last ${source.bestOf.days} days` : 'All time';
  if (!source.day) return 'Choose dates';
  const start = dateValue(source.day);
  const end = dateValue(source.throughDay || source.day);
  if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) || end < start) return 'Choose dates';
  if (source.fromTime && source.throughTime) {
    return source.day === source.throughDay || !source.throughDay
      ? `${sessionDate.format(start)} · ${source.fromTime}–${source.throughTime}`
      : `${sessionDate.format(start)} ${source.fromTime} – ${sessionDate.format(end)} ${source.throughTime}`;
  }
  return sessionDate.formatRange(start, end);
}

function reelKind(source: ReelWindow & {cadence?: ReelCadence}) {
  if (source.bestOf) return 'Best plays';
  if (source.cadence === 'rankedSeason') return 'Ranked Season Highlights';
  if (source.cadence === 'monthly') return 'Monthly Highlights';
  return isWeek(source) ? 'Weekly Highlights' : source.throughDay && source.throughDay !== source.day ? 'Highlights' : 'Daily Highlights';
}

function defaultTitle(source: ReelWindow & {cadence?: ReelCadence}) {
  return `${reelKind(source)} · ${sessionLabel(source)}`;
}

export function reelTitle(job: Job) {
  const settings = job.montageRequest;
  if (!settings) return 'Highlight reel';
  const rawDates = settings.fromTime && settings.throughTime
    ? `${settings.day} ${settings.fromTime} – ${settings.throughDay ?? settings.day} ${settings.throughTime}`
    : settings.throughDay ? `${settings.day} – ${settings.throughDay}` : settings.day;
  const kind = reelKind(settings);
  const autoTitles = [defaultTitle(settings), `${kind} · ${rawDates}`, `Daily Highlights · ${rawDates}`, `Highlights · ${rawDates}`];
  return !settings.title || autoTitles.includes(settings.title) ? kind : settings.title;
}

function startingDraft(recordings: Recording[]): ReelDraft {
  const latest = recordings.map(item => item.recordedAt).sort().at(-1);
  return {day: localStamp(clockFor(localTimeZone), latest ? new Date(latest) : new Date()).day,
    dateBasis: 'recorded', timeZone: localTimeZone, transition: 'stinger', transitionSeconds: 0.45, period: 'session',
    maxSeconds: 90, title: '', cueOverlays: true, players: ''};
}

function reelPoster(id: string) {
  return `/api/v1/montages/${encodeURIComponent(id)}/poster`;
}

function ReelCard({job, preview, togglePreview, clearError}: {
  job: Job; preview: boolean; togglePreview: () => void; clearError: () => void;
}) {
  const [missingCover, setMissingCover] = useState(false);
  return <article className="reel-card" data-preview={preview}>
    <ReelLink id={job.id} onClick={clearError}>
      <div className="reel-card-cover">
        {job.state === 'completed' && !missingCover && <img src={reelPoster(job.id)} alt="" loading="lazy"
          onError={() => setMissingCover(true)}/>}
        <span className="reel-card-play">{job.state === 'completed' ? <Play size={18} fill="currentColor"/> : <Film size={18}/>}</span>
        {job.state !== 'completed' && <span className={`reels-state ${job.state}`}>{stateNames[job.state]}</span>}
      </div>
      <div className="reel-card-info">
        <div><strong>{reelTitle(job)}</strong><small>{job.montageRequest
          ? sessionLabel(job.montageRequest) : new Date(job.createdAt).toLocaleDateString()}</small></div>
        <ChevronRight size={17} aria-hidden="true"/>
      </div>
    </ReelLink>
    {job.state === 'completed' && (preview ?
      <Teaser src={montageURL(job.id)} title={reelTitle(job)} stop={togglePreview}/> :
      <button className="reel-tease" type="button" onClick={togglePreview} aria-label={'Preview ' + reelTitle(job)}>
        <VolumeX size={16}/>Preview
      </button>)}
  </article>;
}

export function DailyReels({recordings, jobs, creating, watching, canManage, canEdit, refresh, includeChildSources, sourceDate}: {
  recordings: Recording[]; jobs: Job[]; creating: boolean; watching: boolean; canManage: boolean; canEdit: boolean;
  refresh: () => Promise<void>; includeChildSources: boolean; sourceDate?: string;
}) {
  const [draft, setDraft] = useState<ReelDraft>();
  const [preview, setPreview] = useState<string>();
  useEffect(() => { setPreview(undefined); }, [creating, watching]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const byRecording = featuredReels(jobs);
  const available = recordings.filter(item => item.state === 'ready' && byRecording.has(item.id));
  const history = jobs.filter(job => job.type === 'dailyMontage' && !job.reelRemovedAt);
  const showBuilder = creating && canEdit;
  const initial = startingDraft(available);
  const linkedDate = sourceDate ? new Date(sourceDate) : undefined;
  const prefilled = sourceDate && /^\d{4}-\d{2}-\d{2}$/.test(sourceDate) && Number.isFinite(dateValue(sourceDate).getTime()) ? sourceDate
    : linkedDate && !isNaN(linkedDate.getTime()) ? localStamp(clockFor(initial.timeZone), linkedDate).day : undefined;
  const currentDraft = draft ?? (prefilled ? {...initial, day: prefilled} : initial);

  useEffect(() => { window.scrollTo({top: 0, behavior: 'instant'}); }, [creating]);

  async function build(payload: DailyMontageRequest) {
    setBusy(true);
    setError('');
    try {
      const job = await request<Job>('montages', 'POST', payload);
      location.replace(reelLink(job.id));
      await refresh();
    } catch (reason) {
      setError(String(reason));
    } finally {
      setBusy(false);
    }
  }

  function begin() {
    setDraft(startingDraft(available));
    setError('');
    location.hash = newReel;
  }

  return <div className="reels-studio">
    <div className="reels-toolbar">
      {showBuilder
        ? <a className="text-button reels-back" href={reelsHome}
            onClick={() => { setError(''); setDraft(undefined); }}><ArrowLeft size={17}/>All reels</a>
        : <p>Saved highlights from your sessions and scheduled runs.</p>}
      {!showBuilder && canEdit && <div className="reels-preview-actions">
        {canManage && <a href="#publishing" className="secondary-button"><CalendarClock size={16}/> Schedule</a>}
        <button className="primary-button" type="button" onClick={() => begin()}><Plus size={17}/> New reel</button>
      </div>}
    </div>
    {error && <div><p className="error" role="alert">{error}</p>
      {canManage && <CopyLogs area={includeChildSources ? 'instances' : 'processing'}
        message={error}/>}
    </div>}
    {showBuilder ? <ReelBuilder draft={currentDraft} change={value => { setDraft(value); setError(''); }}
      recordings={recordings} available={available} busy={busy} build={build} includeChildSources={includeChildSources}/>
      : history.length ? <div className="reels-gallery reels-arrive">
        {history.map(item => <ReelCard key={item.id} job={item} preview={!watching && item.id === preview}
          togglePreview={() => setPreview(current => current === item.id ? undefined : item.id)}
          clearError={() => setError('')}/>)}
      </div> : <section className="empty">
        <Film size={30}/><h2>No reels yet</h2>
        <p>{available.length || includeChildSources ? 'Choose a date range to make your first reel.' : 'Build some individual highlights to use in your first reel.'}</p>
        {!available.length && !includeChildSources && <a className="secondary-button" href="#highlights">Go to Highlights</a>}
      </section>}
  </div>;
}

export function ReelPlayback({report, canManage, rebuild, busy, onCommentCopy, autoPlay}: {
  report: MontageReport; canManage: boolean; rebuild?: () => void; busy: boolean; onCommentCopy: (job: Job) => void; autoPlay: boolean;
}) {
  const video = useRef<HTMLVideoElement>(null);
  const pending = useRef<number | null>(null);
  const {request: options, clips} = report.plan;
  const withActivity = clips.map(clip => ({
    ...clip,
    contributor: clip.child ?? clip.childRecording,
    activity: clip.activity ?? (clip.caption ? [{time: clip.caption.timestamp, kind: clip.caption.kind}] : []),
  }));
  const edited = playbackTimeline(withActivity, options.title ? 1.25 : 0, options.transition === 'cut' ? 0 : options.transitionSeconds);
  const {artifact} = report;
  const sources = new Map(withActivity.map(clip => [(clip.contributor?.instanceID ?? 'local') + '/' + clip.recordingID, clip]));
  const finalsCredit = options.cueOverlays !== false && clips.some(({caption}) =>
    caption?.rankedPlayer?.source === 'finalsID' || caption?.matchRank || caption?.rankedElimination);

  function jump(second: number) {
    if (video.current && video.current.readyState >= 1) video.current.currentTime = second;
    else pending.current = second;
    video.current?.scrollIntoView({block: 'nearest'});
  }

  return <div className="reels-playback">
    <VideoPlayer label="Highlight reel video" src={montageURL(report.jobID)} poster={reelPoster(report.jobID)} videoRef={video} autoPlay={autoPlay}
      markers={edited.markers} playStarts={edited.starts} onLoadedMetadata={event => {
        if (pending.current === null) return;
        event.currentTarget.currentTime = pending.current;
        pending.current = null;
      }}/>
    <div className="reels-watch-actions">
      {canManage && <DiscordReelButton key={report.jobID} reelID={report.jobID}/>}
      <a href={montageURL(report.jobID, true)} className="secondary-button"><Download size={15}/> Download MP4</a>
      {rebuild && <button type="button" className="secondary-button" onClick={rebuild} disabled={busy}
        title="Make a new copy with the current editor and saved analyses"><RotateCcw size={15}/> Rebuild reel</button>}
    </div>
    {canManage && <Talking video={video} check={report.jobID} jump={jump}
      clips={withActivity.flatMap((clip, index) => clip.contributor ? [] : [{
        recordingID: clip.recordingID, start: clip.start, end: clip.end, at: edited.starts[index], streak: clip.streak,
      }])}/>}
    <ReelCast clips={clips} starts={edited.starts} jump={jump}/>
    <PlaybackDetails chapters={withActivity.map((clip, index) => ({
      id: index, time: duration(edited.starts[index]), jump: () => jump(edited.starts[index]),
      title: clip.cameraCut ? 'Switch to ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : clip.alternateAngle ? 'Alternate angle · ' + (clip.playerCard?.name ?? clip.contributor?.name ?? clip.recordingTitle)
        : (clip.contributor ? (clip.playerCard?.name ?? clip.contributor.name) + ' · ' : '') +
          playbackTitle(index, clip.caption, clip.streak, clip.activity[0]?.kind),
    }))} details={<>
      {canManage && options.cueOverlays !== false && clips.length > 0 &&
        <DiscordCommentary report={report} onBuilt={onCommentCopy}/>}
    {Boolean(report.plan.childSummaries?.length) && <ul className="reels-child-summary" aria-label="Child highlights">
      {report.plan.childSummaries?.map(child => {
        const included = withActivity.filter(clip => clip.contributor?.instanceID === child.instanceID);
        const angles = included.filter(clip => clip.alternateAngle).length;
        const plays = included.filter(clip => !clip.alternateAngle && !clip.cameraCut).length;
        const basis = options.dateBasis === 'recorded' ? 'recording' : 'import';
        const outcome = included.length ? [
          plays ? plays + (plays === 1 ? ' play' : ' plays') : '',
          angles ? angles + (angles === 1 ? ' alternate angle' : ' alternate angles') : '',
        ].filter(Boolean).join(' · ')
          : child.availableHighlights === 0 ? 'No finished highlights in the selected ' + basis + ' dates'
          : child.eligiblePlays === 0 ? 'No available plays matched the reel settings'
          : 'No eligible plays selected within the reel length';
        return <li key={child.instanceID}><strong>{child.name}</strong><span>{outcome}</span></li>;
      })}
    </ul>}
      <dl className="playback-facts">
        <div><dt>Export</dt><dd>{artifact.height}p · {bytes(artifact.fileSize)}</dd></div>
        {canManage && artifact.savedPath && <div><dt>Saved file</dt><dd><code>{artifact.savedPath}</code></dd></div>}
      </dl>
      {finalsCredit && <p>Rank data from <a href="https://finals.id/" target="_blank" rel="noreferrer">Finals.ID</a>.</p>}
      {sources.size > 0 && <div className="playback-sources">
        <strong>{sources.size === 1 ? 'Source recording' : 'Source recordings'}</strong>
        <ul>{Array.from(sources, ([key, clip]) => <li key={key}>{clip.contributor
          ? clip.contributor.name + ' · ' + clip.recordingTitle
          : <a href={'#highlights?recording=' + encodeURIComponent(clip.recordingID)}>{clip.recordingTitle}</a>}</li>)}</ul>
      </div>}

    </>}/>
  </div>;
}

function ReelCast({clips, starts, jump}: {clips: MontageReport['plan']['clips']; starts: number[]; jump: (time:number) => void}) {
  const embarkID = (player: MontagePlayerCard) => player.embarkID ?? player.matchRank?.embarkID ?? player.rank?.embarkID;
  const handle = (name: string) => name.split('#')[0].trim().toLowerCase();
  const idsByHandle = new Map<string, Set<string>>();
  for (const {playerCard} of clips) {
    const id = playerCard && embarkID(playerCard)?.toLowerCase();
    if (!id) continue;
    const name = handle(id);
    const ids = idsByHandle.get(name) ?? new Set<string>();
    ids.add(id);
    idsByHandle.set(name, ids);
  }
  const cast = new Map<string, {player: MontagePlayerCard; time: number}>();
  clips.forEach(({playerCard: player}, index) => {
    if (!player || !Number.isFinite(starts[index])) return;
    const name = handle(player.name);
    const ids = idsByHandle.get(name);
    const identity = embarkID(player)?.toLowerCase() ?? (ids?.size === 1 ? [...ids][0] : name);
    const rank = player.matchRank;
    const key = identity + '/' + (rank?.matchID ?? (rank ? [rank.scoreAtStart, rank.delta].join('/') : 'profile'));
    const existing = cast.get(key);
    if (!existing || (!embarkID(existing.player) && embarkID(player)) ||
        (existing.player.matchRank?.scoreAtStart === undefined && rank?.scoreAtStart !== undefined)) {
      cast.set(key, {player, time: existing?.time ?? starts[index]});
    }
  });
  if (!cast.size) return null;
  return <section className="reels-cast" aria-label="Featuring">
    <h3>Featuring</h3>
    <ul>{Array.from(cast, ([key, {player, time}]) => {
      const id = embarkID(player);
      const score = player.matchRank?.scoreAtStart ?? player.rank?.score;
      const league = player.matchRank?.leagueAtStart ?? (player.rank?.score === score ? player.rank?.league : undefined);
      const ranked = score !== undefined || Boolean(league) || player.matchRank?.delta !== undefined;
      const profile = player.discord;
      return <li key={key}>
        <button type="button" onClick={() => jump(time)} aria-label={`Jump to ${player.name} at ${duration(time)}`}>
          <span className="reels-cast-avatar" aria-hidden="true">{profile?.avatarPNG
            ? <img src={`data:image/png;base64,${profile.avatarPNG}`} alt="" width={48} height={48}/>
            : <span>{Array.from(player.name.trim())[0]?.toUpperCase()}</span>}</span>
          <span className="reels-cast-name">
            <strong>{player.name}</strong>
            {profile && <small>{profile.displayName}{profile.username && ` · @${profile.username}`}</small>}
            {id && <small className="reels-cast-id">{id}</small>}
          </span>
          {ranked && <span className="reels-cast-rank" title={league}>
            <PlayerRankMark league={league} score={score}/>
            <span>{score !== undefined ? <>{score.toLocaleString('en-NZ')} <small>{player.matchRank?.scoreAtStart !== undefined ? 'RS at start' : 'RS · profile'}</small></>
              : league}
              {player.matchRank?.delta !== undefined && <small className="reel-rank-change" data-change={Math.sign(player.matchRank.delta)}>
                {signedRankScore(player.matchRank.delta)}
              </small>}
            </span>
          </span>}
          <ChevronRight className="reels-cast-arrow" size={16} aria-hidden="true"/>
        </button>
      </li>;
    })}</ul>
  </section>;
}

function DiscordCommentary({report, onBuilt}: {report: MontageReport; onBuilt: (job: Job) => void}) {
  const [sample, setSample] = useState('');
  const [index, setIndex] = useState(report.plan.clips.length === 1 ? 0 : -1);
  const [seconds, setSeconds] = useState('');
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);
  const [opened, setOpened] = useState(false);
  const [replyID, setReplyID] = useState('');
  const [credit, setCredit] = useState(true);
  const {inbox, problem: inboxProblem, refresh} = useReplyInbox(opened, report.jobID);
  const selected = inbox?.replies.find(entry => entry.reply.id === replyID);
  const clip = report.plan.clips[index];
  const saved = report.plan.clips.flatMap((part, i) => (part.comments ?? []).map(comment => ({comment, index: i})));
  let draft: Partial<MontageComment> | undefined;
  if (selected) draft = {...selected.reply, author: credit ? selected.reply.author ?? selected.reply.username : undefined};
  else if (!replyID && sample.trim()) {
    try {
      const block = sample.match(/```(?:json)?\s*([\s\S]+?)```/i);
      const value: unknown = JSON.parse(block?.[1] ?? sample);
      if (value && typeof value === 'object' && !Array.isArray(value)) {
        const candidate = value as Partial<MontageComment>;
        draft = {
          text: typeof candidate.text === 'string' ? candidate.text : undefined,
          author: typeof candidate.author === 'string' ? candidate.author : undefined,
          time: Number.isFinite(candidate.time) ? candidate.time : undefined,
          reactions: Array.isArray(candidate.reactions)
            ? candidate.reactions.filter(item => item && typeof item.symbol === 'string' && Number.isInteger(item.count)).slice(0, 16)
            : undefined,
        };
      }
    } catch { /* Keep the input available while an export is pasted or edited. */ }
  }
  const time = seconds !== '' ? Number(seconds) : draft?.time ?? clip?.start;
  const validTime = time !== undefined && clip && Number.isFinite(time) && time >= clip.start && time < clip.end;
  const ready = draft && (draft.text?.trim() || draft.reactions?.length);
  async function buildCopy() {
    if (!draft || !ready || !validTime) return;
    setBusy(true);
    setProblem('');
    try {
      const job = await request<Job>(`montages/${encodeURIComponent(report.jobID)}/comments`, 'POST',
        {clipIndex: index, discordReplyID: selected?.reply.id, comment: {...draft, time}});
      onBuilt(job);
    } catch (error) { setProblem(String(error)); }
    finally { setBusy(false); }
  }
  return <details className="reel-discord-commentary" onToggle={event => setOpened(event.currentTarget.open)}>
    <summary><MessageSquareText size={16}/> Discord commentary {saved.length > 0 && <span>{saved.length}</span>}</summary>
    {report.plan.request.cadence === 'weekly' &&
      <p className="publishing-help">Weekly reels include matched Discord replies automatically when SwiftBot is paired.</p>}
    {saved.length > 0 && <ul className="reel-saved-comments" aria-label="Comments rendered in this reel">
      {saved.map(({comment, index}, i) => <li key={i}><small>Play {index + 1} · {duration(comment.time)} in source
        {comment.automatic && ' · Added automatically'}</small>
        {comment.text && <q>{comment.text}</q>}
        {comment.reactions?.length ? <span>{comment.reactions.map(item => `${item.symbol} ${item.count}`).join(' · ')}</span> : null}
      </li>)}
    </ul>}
    <details className="reel-discord-manual">
    <summary>Add a specific message</summary>
    <form onSubmit={event => { event.preventDefault(); void buildCopy(); }}>
      {inbox?.channelURL && <div className="swiftbot-quote-picker">
        <label>From SwiftBot <select value={replyID} onChange={event => {
          const id = event.target.value;
          const entry = inbox.replies.find(item => item.reply.id === id);
          setReplyID(id);
          setIndex(entry?.suggestedClip ?? (report.plan.clips.length === 1 ? 0 : -1));
          setCredit(true);
          setSeconds('');
          setProblem('');
        }}>
          <option value="">Choose a Discord message</option>
          {inbox.replies.map(entry => <option key={entry.reply.id} value={entry.reply.id}>
            {entry.reply.author ?? entry.reply.username ?? 'Discord member'} · {entry.reply.text}
          </option>)}
        </select></label>
        {inbox.replies.length === 0 && <p className="publishing-help">SwiftBot has no synced messages for these dates yet.</p>}
        {replyID && !selected && <p className="media-error" role="status">This reply is no longer available. Pick another message.</p>}
        {selected && <div className="swiftbot-selected-quote">
          <DiscordMessage entry={selected}/>
          {selected.evidence && <p className="publishing-help">Suggested from {
            selected.evidence === 'sourceHighlight' ? 'the linked highlight' :
              selected.evidence === 'matchingDetails' ? 'matching play details' : 'similarity to the play description'
          }. Review the play before building.</p>}
          {(selected.reply.author || selected.reply.username) && <label className="swiftbot-credit">
            <input type="checkbox" checked={credit} onChange={event => setCredit(event.target.checked)}/> Show Discord name and avatar in the reel
          </label>}
        </div>}
      </div>}
      {inboxProblem && <p className="media-error" role="status">{inboxProblem} <button type="button" className="text-button"
        onClick={() => void refresh()}>Retry</button></p>}
      {!replyID && <label>Paste a SwiftBot quote or reaction totals
        <textarea value={sample} rows={3} maxLength={4096} spellCheck={false} placeholder="Paste the JSON from Export to Highlighter"
          onChange={event => { setSample(event.target.value); setProblem(''); }}/>
      </label>}
      {!replyID && sample.trim() && !ready && <p className="publishing-help">Paste a complete export with a quote or reaction counts.</p>}
      {!replyID && ready && <div className="reel-quote-preview">
        {draft?.text && <q>{draft.text.slice(0, 66)}</q>}
        {draft?.author && <small>{draft.author.slice(0, 26)}</small>}
        {draft?.reactions?.length ? <span>{draft.reactions.slice(0, 3).map(item => `${item.symbol} ${item.count}`).join(' · ')}</span> : null}
      </div>}
      <div className="reel-comment-fields">
        <label>Play <select value={index} onChange={event => { setIndex(Number(event.target.value)); setSeconds(''); }}>
          <option value={-1}>Choose a play</option>
          {report.plan.clips.map((part, i) => <option key={i} value={i}>
            {i + 1}. {part.caption?.story?.title ?? part.recordingTitle} ({duration(part.start)}–{duration(part.end)})
          </option>)}
        </select></label>
        <label>Original time (seconds)
          <input type="number" min={clip?.start} max={clip?.end} disabled={!clip} step="any" value={seconds}
            placeholder={time === undefined ? undefined : String(Number(time.toFixed(2)))}
            onChange={event => setSeconds(event.target.value)}/>
        </label>
      </div>
      {clip && !validTime && <p className="media-error" role="status">Choose a time from {clip.start.toFixed(2)} to {clip.end.toFixed(2)} seconds in this play.</p>}
      {problem && <p className="media-error" role="alert">{problem}</p>}
      <button type="submit" className="primary-button" disabled={!ready || !validTime || busy}>
        <Clapperboard size={16}/> {busy ? 'Queuing…' : 'Build a copy with commentary'}
      </button>
    </form>
    </details>
  </details>;
}

function ReelBuilder({draft, change, recordings, available, busy, build, includeChildSources}: {
  draft: ReelDraft; change: (draft: ReelDraft) => void; recordings: Recording[];
  available: Recording[]; busy: boolean; build: (payload: DailyMontageRequest) => Promise<void>;
  includeChildSources: boolean;
}) {
  const [schedule, setSchedule] = useState<DiscordSchedule>();
  useEffect(() => {
    const abort = new AbortController();
    request<DiscordStatus>('publishing/discord', 'GET', undefined, abort.signal)
      .then(status => { if (!abort.signal.aborted) setSchedule(status.schedule); })
      .catch(() => {});
    return () => abort.abort();
  }, []);

  const seasonMode = draft.period === 'season';
  const best = draft.period === 'best' ? draft.bestOf ?? {} : undefined;
  const today = localStamp(clockFor(draft.timeZone), new Date()).day;
  const season = schedule?.rankedSeason;
  const timeZone = seasonMode ? schedule?.timeZone ?? draft.timeZone : draft.timeZone;
  const formatter = clockFor(timeZone);
  const usesHours = !seasonMode && draft.fromTime !== undefined;
  const dayOf = (recording: Recording) => localStamp(formatter,
    new Date(seasonMode || draft.dateBasis === 'recorded' ? recording.recordedAt : recording.importedAt));
  const startDay = best ? best.days ? shiftDay(today, 1 - best.days) : '0001-01-01' : seasonMode ? season?.startDay ?? '' : draft.day;
  const endDay = best ? today : seasonMode ? season?.endDay ?? '' : draft.throughDay || draft.day;
  const startTime = draft.fromTime ?? '';
  const endTime = draft.throughTime ?? '';
  const rangeValid = Boolean(startDay) && endDay >= startDay &&
    (!usesHours || (Boolean(startTime && endTime) && (endDay > startDay || endTime > startTime)));
  function inRange(recording: Recording) {
    if (!rangeValid) return false;
    const {day, time} = dayOf(recording);
    if (day < startDay || day > endDay) return false;
    if (!usesHours) return true;
    return (day !== startDay || time >= startTime) && (day !== endDay || time < endTime);
  }
  const included = available.filter(inRange);
  const total = recordings.filter(item => item.game === 'the-finals' && inRange(item)).length;
  const useChildren = includeChildSources && draft.includeChildren !== false;
  const canBuild = rangeValid && (included.length > 0 || useChildren);
  const usefulDays = [...new Set(available.map(item => dayOf(item).day))].sort().reverse().slice(0, 4);
  const scope = {...draft, bestOf: best, day: best ? today : startDay, throughDay: best || endDay === startDay ? undefined : endDay, timeZone,
    cadence: cadenceFor[draft.period]};
  const subject = [draft.players.trim(), best?.build, best?.weapon].filter(Boolean).join(' · ');
  const fallbackTitle = best && subject ? `Best of ${subject}`.slice(0, 72) :
    seasonMode && season ? `${season.name} · Ranked Highlights` : defaultTitle(scope);
  const sightings = available.flatMap(item => item.loadoutSightings ?? []);
  const players = [...new Set([...available.map(item => item.player), ...sightings.map(item => item.player),
    ...(schedule?.players ?? [])].filter(Boolean))].sort();
  const weapons = [...new Set(sightings.filter(item => !best?.build || item.loadout.build === best.build)
    .map(item => item.loadout.weapon).filter(Boolean))].sort();

  function update(changes: Partial<ReelDraft>) { change({...draft, ...changes}); }

  function submit() {
    if (!canBuild) return;
    const {title, players, period, ...settings} = scope;
    if (period === 'week' && !settings.throughDay) return;
    const roster = players.split(',').map(player => player.trim()).filter(Boolean);
    void build({...settings, title: title.trim() || fallbackTitle, players: roster.length ? roster : undefined,
      dateBasis: seasonMode ? 'recorded' : settings.dateBasis,
      maxSeconds: period === 'week' ? 150 : period === 'month' || period === 'season' || period === 'best' ? 180 : 90,
      transition: 'stinger', transitionSeconds: 0.45, cueOverlays: true});
  }

  function choosePeriod(period: ReelPeriod) {
    if (period === draft.period) return;
    const day = draft.day || today;
    if (period === 'best') {
      update({period, bestOf: {}, dateBasis: 'recorded', fromTime: undefined, throughTime: undefined});
    } else if (period === 'week') {
      const previous = weekOf(shiftDay(weekOf(today).day, -7));
      update({...previous, period, fromTime: undefined, throughTime: undefined});
    } else if (period === 'month') {
      update({...monthOf(shiftDay(monthOf(today).day, -1)), period, fromTime: undefined, throughTime: undefined});
    } else {
      update({period, day: period === 'session' ? usefulDays[0] ?? today : day,
              throughDay: period === 'session' ? undefined : draft.throughDay,
              fromTime: undefined, throughTime: undefined});
    }
  }

  return <form className="reels-builder reels-arrive" onSubmit={event => { event.preventDefault(); submit(); }}>
    <section className="reels-panel reels-create">
      <h2>New reel</h2>
      <div className="reels-period" role="group" aria-label="Reel period">
        <TabPill active={draft.period}/>
        {periodTabs.map(([value, label]) =>
          <button key={value} type="button" aria-pressed={draft.period === value} onClick={() => choosePeriod(value)}>{label}</button>)}
      </div>
      <div className="reels-window" key={draft.period}>
        {best ? <>
          <div className="reels-fields">
            <label>Period<select value={best.days ?? 0} onChange={event =>
              update({bestOf: {...best, days: Number(event.target.value) || undefined}})}>
              <option value="0">All time</option><option value="1">Today</option>
              <option value="7">Last 7 days</option><option value="30">Last 30 days</option>
              <option value="90">Last 90 days</option><option value="365">Last year</option>
            </select></label>
            <label>Player<input list="best-players" value={draft.players} placeholder="Everyone"
              onChange={event => update({players: event.target.value})}/>
              <datalist id="best-players">{players.map(player => <option value={player} key={player}/>)}</datalist>
            </label>
            <label>Class<select value={best.build ?? ''} onChange={event => update({bestOf: {...best,
              build: (event.target.value || undefined) as typeof best.build, weapon: undefined}})}>
              <option value="">Any class</option><option>Light</option><option>Medium</option><option>Heavy</option>
            </select></label>
            <label>Weapon<input list="best-weapons" value={best.weapon ?? ''} placeholder="Any weapon" maxLength={80}
              onChange={event => update({bestOf: {...best, weapon: event.target.value || undefined}})}/>
              <datalist id="best-weapons">{weapons.map(weapon => <option value={weapon} key={weapon}/>)}</datalist>
            </label>
          </div>
          <p className="reels-help">Highlighter ranks plays using the action and your ratings. Class and weapon filters require a confirmed loadout for that play.</p>
        </> : draft.period === 'week' ? <>
          <div className="reels-fields">
            <label>Week of<input type="date" required value={draft.day} onChange={event => {
              const day = event.target.value;
              update(day ? weekOf(day) : {day: '', throughDay: undefined});
            }}/></label>
            <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
          </div>
          <div className="reels-quick-dates">
            <button type="button" className="secondary-button" onClick={() => update(weekOf(shiftDay(weekOf(today).day, -7)))}>Last week</button>
            <button type="button" className="secondary-button" onClick={() => update(weekOf(today))}>This week</button>
          </div>
        </> : draft.period === 'month' ? <div className="reels-fields">
          <label>Month of<input type="date" required value={draft.day} onChange={event => {
            const day = event.target.value;
            update(day ? monthOf(day) : {day: '', throughDay: undefined});
          }}/></label>
          <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
        </div> : seasonMode ? season ? <div>
          <strong>{season.name}</strong>
          <p className="reels-week-date"><CalendarDays size={18}/>{sessionLabel(scope)}</p>
          <p className="reels-help">Uses plays linked to ranked matches.</p>
        </div> : <p className="reels-help">Set your season dates in <a href="#publishing">Publishing</a>.</p> : <>
          <div className="reels-fields">
            <label>{draft.period === 'session' ? 'Session date' : 'Start date'}
              <input type="date" required value={draft.day} onChange={event => {
                const day = event.target.value;
                update({day, throughDay: draft.throughDay && draft.throughDay >= day ? draft.throughDay : undefined});
              }}/></label>
            {draft.period === 'custom' && <label>End date<input type="date" min={draft.day}
              value={draft.throughDay ?? ''} onChange={event => update({throughDay: event.target.value || undefined})}/></label>}
          </div>
          {draft.period === 'session' && usefulDays.some(day => day !== draft.day || usesHours) && <div className="reels-quick-dates" aria-label="Recent recording dates">
            {usefulDays.map(day => <button className="secondary-button" type="button" key={day}
              aria-pressed={day === draft.day && !usesHours} onClick={() => update({day, fromTime: undefined, throughTime: undefined})}>
              {sessionDate.format(dateValue(day))}</button>)}
          </div>}
        </>}
      </div>
      {(!seasonMode || season) && <div className="reels-summary" role="status">
        {!rangeValid ? 'Choose valid dates and session times.'
          : total ? `${included.length} of ${total} recordings ready`
          : useChildren ? 'Connected Macs are checked when you build.' : 'No recordings in this range.'}
        {included.length > 0 && useChildren && <span> · Includes connected Macs</span>}
        {rangeValid && included.length === 0 && !useChildren && <a href="#highlights" className="text-button"> Go to Highlights</a>}
      </div>}
      {rangeValid && included.length > 0 && <details className="reels-source-summary">
        <summary>View recordings</summary>
        <ul>{included.map(item => <li key={item.id}>{recordingTitle(item)}</li>)}</ul>
      </details>}
    </section>

    <details className="reels-panel reels-more-options">
      <summary><Settings2 size={17}/> Footage options</summary>
      {!seasonMode && !best && <div className="reels-fields">
        <label>Use date<select value={draft.dateBasis} onChange={event => {
          update({dateBasis: event.target.value === 'imported' ? 'imported' : 'recorded'});
        }}><option value="recorded">Recorded</option><option value="imported">Imported</option></select></label>
      </div>}
      {(draft.period === 'session' || draft.period === 'custom') && <label className="reels-check"><input type="checkbox" checked={usesHours}
        onChange={event => update(event.target.checked ? {fromTime: '09:00', throughTime: '23:00'}
          : {fromTime: undefined, throughTime: undefined})}/> Limit to session hours</label>}
      {usesHours && <div className="reels-fields">
        <label>Start time<input type="time" required value={startTime} onChange={event => update({fromTime: event.target.value})}/></label>
        <label>End time<input type="time" required value={endTime} onChange={event => update({throughTime: event.target.value})}/></label>
        <p className="reels-help">{draft.period === 'session' ? 'Choose Custom for an overnight session.' : 'For overnight, set the end date to the next day.'}</p>
      </div>}
      <label>Reel title<input maxLength={72} value={draft.title} placeholder={fallbackTitle}
        onChange={event => update({title: event.target.value})}/></label>
      {includeChildSources && <label className="reels-check"><input type="checkbox" checked={useChildren}
        onChange={event => update({includeChildren: event.target.checked ? undefined : false})}/> Include connected Macs</label>}
      {!best && <label>Filter by player<input value={draft.players} placeholder="Separate handles with commas"
        onChange={event => update({players: event.target.value})}/></label>}
      {!best && Boolean(schedule?.players.length) && <button type="button" className="text-button"
        onClick={() => update({players: schedule?.players.join(', ') ?? ''})}>Use saved players</button>}
      <p className="reels-help">Dates use {timeZone}.</p>
    </details>

    <div className="reels-build-footer">
      <span>Uses the standard Arena edit</span>
      <button type="submit" className="primary-button" disabled={busy || !canBuild}>
        <Film size={16}/> {busy ? 'Queuing…' : 'Build reel'}
      </button>
    </div>
  </form>;
}
