import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { ArrowUpRight, ClipboardList, Link2, Play, Search } from 'lucide-react';
import { cueNames, duration, request, signedRankScore } from './api';
import type { HUDCue, MatchSource, Recording, ReelReport } from './api';
import { lookupChoices, PlayerLookupField } from './PlayerLookupField';
import './match-review.css';

type MatchStats = {
  eliminations?: number; deaths?: number; assists?: number; revives?: number;
  combatScore?: number; supportScore?: number; objectiveScore?: number;
};
type Match = {
  source: MatchSource; providerID?: string; providerMatchID?: string; url?: string; embarkID: string;
  map?: string; mode?: string; startedAt?: string; endedAt?: string; placement?: number;
  stats: MatchStats; recordedByPlayer?: boolean; rankedScoreDelta?: number;
};
type Timing = {overlapSeconds: number; assumedCaptureEdge: 'start' | 'end'};
type Candidate = {match: Match; timing?: Timing};
type Review = {
  clock: {timestamp: string; source: 'embeddedDate' | 'fileModified'; duration: number};
  linkedMatch?: Match; lookupAvailable: boolean; lookupSource?: MatchSource;
};

const statsFields = [
  ['eliminations', 'Eliminations'], ['deaths', 'Deaths'], ['assists', 'Assists'], ['revives', 'Revives'],
  ['combatScore', 'Combat score'], ['supportScore', 'Support score'], ['objectiveScore', 'Objective score'],
] as const;
const message = (error: unknown) => error instanceof Error ? error.message : String(error);
const localTime = (iso?: string) => iso ? new Date(iso).toLocaleString() : undefined;
function dateInputValue(iso?: string) {
  if (!iso) return '';
  const date = new Date(iso);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 19);
}

export function MatchReviewPanel({ recording, playerHints, savedPlayers }: {recording: Recording; playerHints: string[]; savedPlayers: string[]}) {
  const [review, setReview] = useState<Review>();
  const [retry, setRetry] = useState(0);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false);
  const [candidates, setCandidates] = useState<Candidate[]>();
  const [notice, setNotice] = useState('');
  const [lookupID, setLookupID] = useState<string>();
  const path = `recordings/${recording.id}/match`;

  useEffect(() => {
    const abort = new AbortController();
    request<Review>(path, 'GET', undefined, abort.signal).then(setReview)
      .catch(reason => { if (!abort.signal.aborted) setError(message(reason)); });
    return () => abort.abort();
  }, [path, retry]);

  async function change(task: () => Promise<void>) {
    setBusy(true); setError(''); setNotice('');
    try { await task(); }
    catch (reason) { setError(message(reason)); }
    finally { setBusy(false); }
  }

  async function link(match: Match) {
    const saved = await request<Match>(path, 'PUT', match);
    setReview(current => current && {...current, linkedMatch: saved});
    setEditing(false); setCandidates(undefined); setNotice('Match linked to this recording.');
  }

  function addManual(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const value = (key: string) => String(data.get(key) ?? '').trim();
    const date = (key: string) => {
      const entered = value(key);
      return entered ? new Date(entered).toISOString().replace(/\.\d{3}Z$/, 'Z') : undefined;
    };
    void change(async () => {
      const stats: MatchStats = {};
      for (const [key] of statsFields) {
        if (value(key)) stats[key] = Number(value(key));
      }
      await link({
        source: 'manual', embarkID: value('embarkID'), url: value('url') || undefined,
        mode: value('mode') || undefined, map: value('map') || undefined,
        startedAt: date('startedAt'), endedAt: date('endedAt'), stats,
        placement: value('placement') ? Number(value('placement')) : undefined,
      });
    });
  }

  function lookup(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    setCandidates(undefined);
    void change(async () => {
      const rows = await request<Candidate[]>(`${path}/lookup`, 'POST', {embarkID: String(data.get('embarkID') ?? '')});
      setCandidates(rows);
    });
  }

  const linked = review?.linkedMatch;
  const editable = linked?.source === 'manual' ? linked : undefined;
  const choices = lookupChoices(savedPlayers, linked ? [linked.embarkID, recording.player] : [recording.player],
    [...playerHints, recording.player]);
  const suggestedID = lookupID ?? choices.preferred;
  return <details className="match-review">
    <summary><ClipboardList size={17}/> Match stats {linked && <span>{linked.map ?? linked.mode ?? linked.embarkID}</span>}</summary>
    {review && <div className="match-review-body">
      <p>Recording timestamp {localTime(review.clock.timestamp)} · {review.clock.source === 'embeddedDate'
        ? 'embedded media date' : 'file modification date'} · {duration(review.clock.duration)} long.</p>
      {playerHints.length > 0 && <p>First-person HUD names {playerHints.join(', ')}.</p>}
      {linked && <>
        <div className="match-linked">
          <div><h4>{[linked.map, linked.mode].filter(Boolean).join(' · ') || 'Linked match'}</h4>
            <p>{linked.embarkID} · {linked.source === 'finalsID'
              ? <a href={linked.url ?? 'https://finals.id/'} target="_blank" rel="noreferrer">finals.id</a>
              : linked.source === 'arenyze' ? 'Arenyze' : 'Manually entered'}
              {linked.startedAt ? ` · ${localTime(linked.startedAt)}` : ''}</p></div>
          {linked.url && <a className="secondary-button" href={linked.url} target="_blank" rel="noreferrer">Open source <ArrowUpRight size={14}/></a>}
          <button type="button" className="secondary-button" disabled={busy} onClick={() => void change(async () => {
            setReview(await request<Review>(path, 'DELETE')); setEditing(false); setNotice('Match unlinked.');
          })}>Unlink</button>
        </div>
        <dl className="match-stat-list">
          {linked.placement !== undefined && <div><dt>Placement</dt><dd>{linked.placement}</dd></div>}
          {linked.rankedScoreDelta !== undefined && <div><dt>Match RS change</dt><dd>{signedRankScore(linked.rankedScoreDelta)}</dd></div>}
          {statsFields.map(([key, name]) => linked.stats[key] !== undefined &&
            <div key={key}><dt>{name}</dt><dd>{linked.stats[key]}</dd></div>)}
        </dl>
        {linked.recordedByPlayer === false && <p>Provider data from another player's capture.</p>}
      </>}
      <div className="match-actions">
        <button type="button" className="text-button" disabled={busy} onClick={() => {
          setEditing(value => !value); setError(''); setNotice('');
        }}><Link2 size={15}/> {editing ? 'Close entry form' : editable ? 'Edit match stats' : linked ? 'Enter replacement match' : 'Enter match stats'}</button>
      </div>
      {editing && <form className="match-form" onSubmit={addManual}>
        <div className="match-fields">
          <label>Embark ID<input name="embarkID" defaultValue={editable?.embarkID ?? suggestedID} placeholder="Name#1234" maxLength={80} required/></label>
          <label>finals.id link <input name="url" type="url" defaultValue={editable?.url} placeholder="https://finals.id/…"/></label>
          <label>Map<input name="map" maxLength={96} defaultValue={editable?.map}/></label>
          <label>Mode<input name="mode" maxLength={96} defaultValue={editable?.mode}/></label>
          <label>Match start<input type="datetime-local" name="startedAt" step={1} defaultValue={dateInputValue(editable?.startedAt)}/></label>
          <label>Match end<input type="datetime-local" name="endedAt" step={1} defaultValue={dateInputValue(editable?.endedAt)}/></label>
          <label>Placement<input type="number" min={1} max={100} name="placement" defaultValue={editable?.placement}/></label>
          {statsFields.map(([key, label]) => <label key={key}>{label}
            <input type="number" min={0} max={1000000000} name={key} defaultValue={editable?.stats[key]}/>
          </label>)}
        </div>
        <button type="submit" className="primary-button" disabled={busy}>Save match</button>
      </form>}
      {review.lookupAvailable ? <>
        <form className="match-lookup" onSubmit={lookup}>
          <PlayerLookupField ids={choices.ids} value={suggestedID} onChange={setLookupID} disabled={busy}/>
          <button type="submit" className="secondary-button" disabled={busy}><Search size={15}/> Look up recent matches</button>
        </form>
        {candidates && <div className="match-candidates">
          {review.lookupSource === 'finalsID' && <p>Match data from <a href="https://finals.id/" target="_blank" rel="noreferrer">finals.id</a>.</p>}
          <p>{candidates.some(candidate => (candidate.timing?.overlapSeconds ?? 0) > 0)
            ? 'Confirm the match using the map, mode, and footage. Timing overlap is a suggestion.'
            : 'No returned matches overlapped the file timestamp. Check the date or review the recent matches below.'}</p>
          {candidates.length ? <ul>{candidates.map(({match, timing}) => <li key={match.providerMatchID ?? match.providerID}>
            <div><strong>{[match.map, match.mode].filter(Boolean).join(' · ') || 'Match'}</strong>
              <small>{match.embarkID} · {localTime(match.startedAt)}</small>
              {match.rankedScoreDelta !== undefined && <small>{signedRankScore(match.rankedScoreDelta)} this match</small>}
              {timing && timing.overlapSeconds > 0 && <small>{duration(timing.overlapSeconds)} overlap if file date is the capture {timing.assumedCaptureEdge}</small>}</div>
            <button type="button" className="secondary-button" disabled={busy} onClick={() => void change(() => link(match))}>Link match</button>
          </li>)}</ul> : <p>No recent matches were available for this player.</p>}
        </div>}
      </> : <p><a href="#settings?section=integrations">Set up match lookup in Settings</a>{choices.preferred && <>
        {' · '}<a href={`https://finals.id/player/${encodeURIComponent(choices.preferred)}`} target="_blank" rel="noreferrer">Open saved player on finals.id</a>
      </>}</p>}
    </div>}
    {!review && !error && <p>Loading match review…</p>}
    {error && <div className="error" role="alert">{error}
      {!review && <button type="button" onClick={() => {setError(''); setRetry(value => value + 1);}}>Retry</button>}</div>}
    {notice && <p className="match-notice" role="status">{notice}</p>}
  </details>;
}

type DeathMoment = {cue: HUDCue; lastSeen: number; spectatorOnly: boolean};

function deathMoments(cues: HUDCue[]) {
  const repeated = cues.filter(cue => cue.kind === 'death' && cue.samples >= 2)
    .sort((a, b) => a.firstSeen - b.firstSeen);
  const moments: DeathMoment[] = [];
  for (const cue of repeated) {
    const last = moments.at(-1);
    if (last && cue.firstSeen <= last.lastSeen + 3) {
      last.lastSeen = Math.max(last.lastSeen, cue.lastSeen);
      last.spectatorOnly &&= cue.perspective === 'spectator';
    } else {
      moments.push({cue, lastSeen: cue.lastSeen, spectatorOnly: cue.perspective === 'spectator'});
    }
  }
  return moments;
}

export function DeathReview({ report, seekOriginal }: {report: ReelReport; seekOriginal: (time: number) => void}) {
  const moments = deathMoments(report.cues);
  return <details className="match-review death-review">
    <summary><Play size={15}/> Death review <span>{moments.length} {moments.length === 1 ? 'moment' : 'moments'}</span></summary>
    <div className="match-review-body">
      <p>{moments.length
        ? 'Review points come from repeated death cards in this scan. Start with the eight seconds before each card and check cover, teammate distance, and objective pressure.'
        : 'No repeated death cards were detected in this scan.'}</p>
      {moments.length > 0 && <ul>{moments.map(({cue, spectatorOnly}) => {
        const start = Math.max(0, cue.firstSeen - 8);
        const nearby = report.cues.filter(item => item.kind !== 'death' && item.kind !== 'revivePrompt' &&
          (item.samples >= 2 || item.cashGain !== undefined) && item.perspective !== 'spectator' && !item.deathOverlay &&
          item.firstSeen >= start && item.firstSeen < cue.firstSeen).at(-1);
        return <li key={cue.id}>
          <div><strong>Death card at {duration(cue.firstSeen)}</strong>
            {spectatorOnly && <small>Spectator HUD visible</small>}
            {nearby && <small>Preceding cue {cueNames[nearby.kind].toLowerCase()} at {duration(nearby.firstSeen)}</small>}
          </div>
          <button type="button" className="secondary-button" onClick={() => seekOriginal(start)}
            aria-label={`Review footage before the death card at ${duration(cue.firstSeen)}`}><Play size={14}/> Review lead-in</button>
        </li>;
      })}</ul>}
    </div>
  </details>;
}
