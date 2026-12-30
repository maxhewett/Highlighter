import { useEffect, useRef, useState } from 'react';
import { Talking } from './Talking';
import { AudioLines, Check, ChevronLeft, ChevronRight, Film, ListChecks, RotateCw } from 'lucide-react';
import { cueNames, duration, reelURL, request } from './api';
import type { DialogueContext, Recording, ReelActivityCue, ReelStreak, ScanRange } from './api';
import { VideoPlayer } from './VideoPlayer';
import './clip-reviews.css';

type Rating = { rating: number; comment: string };
export type ReviewPlay = {
  jobID: string;
  recordingID: string;
  index: number;
  title: string;
  source: ScanRange;
  playback: ScanRange;
  streak?: ReelStreak;
  events: ReelActivityCue[];
  patterns: string[];
  dialogue?: DialogueContext;
  review?: Rating;
};
const ratings = ['Very bad', 'Bad', 'OK', 'Good', 'Very good'];
const key = (play: ReviewPlay) => `${play.jobID}/${play.index}`;
const hasReaction = (play: ReviewPlay) => play.events.some(event => ['reaction', 'laughter', 'frustration'].includes(event.kind));
const topics = {voiceEffect: 'Voice effect', banter: 'Joking', conversation: 'Conversation', response: 'Spoken response'};
type Filter = 'shortlist' | 'pending' | 'all' | 'voice' | 'rated';

export function shortlist(plays: ReviewPlay[]) {
  const rated = plays.filter(play => play.review);
  const eligible = plays.filter(play => !play.review && play.playback.end - play.playback.start >= 12 &&
    (play.dialogue || play.patterns.some(pattern => ['streak', 'multiKill', 'objective', 'voiceWithAction'].includes(pattern))) &&
    !rated.some(previous => previous.recordingID === play.recordingID &&
      Math.min(previous.source.end, play.source.end) - Math.max(previous.source.start, play.source.start) >
      (play.source.end - play.source.start) * 0.6));
  function score(play: ReviewPlay) {
    return (play.patterns.includes('streak') ? 5 : 0) + (play.patterns.includes('multiKill') ? 3 : 0) +
      (play.patterns.includes('objective') ? 3 : 0) + (hasReaction(play) ? 1 : 0) + (play.dialogue ? 4 : 0);
  }
  const counts = new Map<string, number>();
  return eligible.sort((a, b) => score(b) - score(a)).filter(play => {
    const count = counts.get(play.recordingID) ?? 0;
    counts.set(play.recordingID, count + 1);
    return count < 2;
  }).slice(0, 12).map(key);
}

export function ClipReviews({recordings, canManage, linkedJob}: {
  recordings: Recording[]; canManage: boolean; linkedJob?: string;
}) {
  const [plays, setPlays] = useState<ReviewPlay[]>();
  const [selection, setSelection] = useState('');
  const [filter, setFilter] = useState<Filter>(linkedJob ? 'all' : 'shortlist');
  const [suggested, setSuggested] = useState<string[]>([]);
  const [error, setError] = useState('');
  const [revision, setRevision] = useState(0);
  const video = useRef<HTMLVideoElement>(null);
  useEffect(() => {
    if (!canManage) return;
    const abort = new AbortController();
    setError('');
    request<ReviewPlay[]>('clip-reviews', 'GET', undefined, abort.signal).then(result => {
      setPlays(result);
      setSuggested(shortlist(result));
      const linked = result.find(play => play.jobID === linkedJob);
      setSelection(previous => result.some(play => key(play) === previous) ? previous : linked ? key(linked) : '');
    }).catch(reason => { if (!abort.signal.aborted) setError(String(reason)); });
    return () => abort.abort();
  }, [canManage, linkedJob, revision]);

  if (!canManage) return <p>Clip reviews require full access.</p>;
  const queue = filter === 'shortlist'
    ? suggested.flatMap(id => (plays ?? []).filter(play => key(play) === id && !play.review))
    : (plays ?? []).filter(play => filter === 'all' ||
    (filter === 'pending' && !play.review) || (filter === 'rated' && !!play.review) ||
    (filter === 'voice' && hasReaction(play)));
  const active = queue.find(play => key(play) === selection) ?? queue[0];
  const index = active ? queue.indexOf(active) : -1;
  const rated = plays?.filter(play => play.review).length ?? 0;
  const recording = recordings.find(recording => recording.id === active?.recordingID);
  function saved(review: Rating) {
    if (!active || !plays) return;
    const updated = plays.map(play => play === active ? {...play, review} : play);
    setPlays(updated);
    const next = queue.slice(index + 1).find(play => !play.review) ?? queue.find(play => !play.review && play !== active);
    if (next) setSelection(key(next));
    else if (filter !== 'pending') setSelection(key(active));
  }

  return <div className="clip-review">
    <div className="review-tools">
      <div><strong>{filter === 'shortlist' ? `${queue.length} to review · ${rated} rated` : `${rated} of ${plays?.length ?? 0} rated`}</strong>
        <small>{filter === 'shortlist' ? 'Up to two standout plays per recording.' : 'Ratings guide future clip selection. Comments stay with the play.'}</small></div>
      <label>Show<select value={filter} onChange={event => {
        setFilter(event.target.value as Filter);
        setSelection('');
      }}>
        <option value="shortlist">Shortlist</option><option value="pending">All unrated</option><option value="voice">Voice reactions</option>
        <option value="rated">Rated</option><option value="all">All plays</option>
      </select></label>
      <button className="icon-button" aria-label="Refresh review queue" onClick={() => setRevision(n => n + 1)}><RotateCw size={17}/></button>
    </div>
    {error && <p role="alert" className="media-error">{error}</p>}
    {!plays && !error && <p role="status">Loading plays…</p>}
    {plays && !active && <div className="empty"><ListChecks size={32}/>
      <h3>{(filter === 'pending' || filter === 'shortlist') && rated > 0 ? 'All caught up' : 'No plays in this view'}</h3>
      <button className="secondary-button" onClick={() => setFilter('all')}>Show all plays</button>
    </div>}
    {active && <div className="review-layout">
      <div className="review-stage">
        <div className="review-head">
          <div><h2>{active.title}</h2>
            <small>{recording?.player} · {recording && new Date(recording.recordedAt).toLocaleDateString()} · {duration(active.source.start)}–{duration(active.source.end)}</small>
          </div>
          <div className="review-pagination">
            <button className="icon-button" aria-label="Previous play" disabled={index === 0} onClick={() => setSelection(key(queue[index - 1]))}><ChevronLeft size={18}/></button>
            <span>{index + 1} / {queue.length}</span>
            <button className="icon-button" aria-label="Next play" disabled={index === queue.length - 1} onClick={() => setSelection(key(queue[index + 1]))}><ChevronRight size={18}/></button>
          </div>
        </div>
        <VideoPlayer key={key(active)} videoRef={video} src={reelURL(active.jobID)} label={active.title} playbackRange={active.playback}/>
        <Talking key={key(active)} recordingID={active.recordingID} check={active.jobID} video={video}
          clips={[{...active.source, at: active.playback.start, streak: active.streak}]}
          jump={time => { if (video.current) video.current.currentTime = time; }}/>
        <div className="review-context">
          <a href={`#library?recording=${active.recordingID}&at=${Math.max(0, active.source.start - 5)}`}><Film size={15}/> Original footage</a>
          {active.dialogue && <a href={`#library?recording=${active.recordingID}&at=${Math.max(0, active.dialogue.start - 1)}`}>
            <AudioLines size={15}/>{topics[active.dialogue.topic]} · {duration(active.dialogue.start)}–{duration(active.dialogue.end)}
          </a>}
          {active.events.map((event, i) => <span key={i} className={event.kind === 'reaction' ? 'review-voice' : ''}>
            {event.kind === 'reaction' && <AudioLines size={14}/>}{cueNames[event.kind]} · {duration(event.time)}
          </span>)}
        </div>
      </div>
      <RatingForm key={key(active)} play={active} onSaved={saved}/>
    </div>}
  </div>;
}

function RatingForm({play, onSaved}: {play: ReviewPlay; onSaved: (review: Rating) => void}) {
  const [rating, setRating] = useState(play.review?.rating ?? 0);
  const [comment, setComment] = useState(play.review?.comment ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function save() {
    setBusy(true);
    setError('');
    try {
      const result = await request<Rating>(`clip-reviews/${key(play)}`, 'PUT', {rating, comment});
      onSaved(result);
    } catch (reason) { setError(String(reason)); }
    finally { setBusy(false); }
  }
  return <form className="review-form" onSubmit={event => {event.preventDefault(); void save();}}>
    <fieldset disabled={busy}>
      <legend>How was this clip?</legend>
      <div className="review-ratings">{ratings.map((label, i) =>
        <label key={label} data-score={i+1} className={rating === i + 1 ? 'selected' : ''}>
          <input type="radio" name="rating" value={i+1} checked={rating === i + 1} onChange={() => setRating(i + 1)}/>
          {label}
        </label>)}</div>
      <label className="review-comment">Why? <small>Optional</small>
        <textarea rows={4} maxLength={1000} value={comment} onChange={event => setComment(event.target.value)}
          placeholder="What made this worth watching? Was anything missing from the cut?"/>
      </label>
    </fieldset>
    {error && <p role="alert" className="media-error">{error}</p>}
    <button type="submit" className="primary-button" disabled={!rating || busy}>
      <Check size={16}/>{busy ? 'Saving…' : play.review ? 'Update rating' : 'Save rating'}
    </button>
  </form>;
}
