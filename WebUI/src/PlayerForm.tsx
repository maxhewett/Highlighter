import { useState } from 'react';
import { ArrowUpRight, Crosshair } from 'lucide-react';
import { PlayerRankMark } from './LoadoutStrip';
import { signedRankScore } from './api';
import type { RankedPlayerSnapshot, Recording } from './api';
import type { CoachingStatus } from './Coach';
import './player-form.css';

type Review = CoachingStatus['reviews'][number];
type Point = {date: string; value: number; review?: Review};
const handle = (name: string) => name.split('#')[0].trim().toLowerCase();
const stamp = new Intl.DateTimeFormat(undefined, {month: 'short', day: 'numeric'});
const day = (date: string) => stamp.format(new Date(date));

export function playerHistory(ready: Recording[], reviews: Review[], player: string) {
  const snapshots = ready.flatMap(recording => recording.rankedPlayers ?? [])
    .filter(rank => rank.source === 'finalsID' && Number.isFinite(rank.score) && handle(rank.embarkID) === handle(player) &&
      (!player.includes('#') || rank.embarkID.toLowerCase() === player.toLowerCase()))
    .sort((a, b) => (b.capturedAt ?? '').localeCompare(a.capturedAt ?? ''));
  const ids = new Set(snapshots.map(rank => rank.embarkID.toLowerCase()));
  const rank = ids.size === 1 ? snapshots[0] : undefined;
  const identity = rank?.embarkID ?? player;
  const dated = new Map<string, RankedPlayerSnapshot>();
  if (rank) {
    for (const snapshot of snapshots) {
      const date = snapshot.capturedAt;
      if (date && Number.isFinite(Date.parse(date)) && !dated.has(date)) dated.set(date, snapshot);
    }
  }
  const scores = [...dated.entries()].slice(0, 10).reverse().map(([date, item]) => ({date, value: item.score}));
  const full = reviews.filter(review => !review.sampleRange && (!identity || handle(review.player) === handle(identity)) &&
    (!identity.includes('#') || !review.player.includes('#') || review.player.toLowerCase() === identity.toLowerCase()))
    .sort((a, b) => b.recordedAt.localeCompare(a.recordedAt) || b.createdAt.localeCompare(a.createdAt));
  const latest = full[0];
  const sessions = new Map<string, Review>();
  if (latest) {
    for (const review of full) {
      if (review.player.toLowerCase() === latest.player.toLowerCase() && review.mode === latest.mode &&
        review.duration > 0 && !sessions.has(review.recordingID)) sessions.set(review.recordingID, review);
    }
  }
  const form = [...sessions.values()].slice(0, 10).reverse().map(review => ({
    date: review.recordedAt, value: review.observedEliminations * 600 / review.duration, review,
  }));
  return {rank, scores, form, latest};
}

function Trend({points, ranked}: {points: Point[]; ranked: boolean}) {
  const [selected, setSelected] = useState<number>();
  const last = points.length - 1;
  const index = selected ?? last;
  const point = points[index];
  const values = points.map(item => item.value);
  const high = Math.max(...values);
  const low = Math.min(...values);
  const delta = points[last].value - points[0].value;
  const coordinates = points.map((item, i) => ({
    x: i * 100 / last, y: high === low ? 50 : 100 - (item.value - low) / (high - low) * 100,
  }));
  const area = coordinates.map(p => p.x + '% ' + p.y + '%').join(',');
  const label = ranked ? 'Ranked score' : 'Eliminations per 10 min';
  const format = (value: number) => ranked ? value.toLocaleString() + ' RS' : value.toFixed(1);
  return <div className="form-trend" data-trend={delta > 0 ? 'up' : delta < 0 ? 'down' : 'even'}>
    <div className="form-caption">
      <span>{label}</span>
      {ranked && <strong>{signedRankScore(delta)}</strong>}
    </div>
    <div className="form-chart">
      <div className="form-plot" aria-hidden="true">
        <div className="form-area" style={{clipPath: 'polygon(0 100%, ' + area + ', 100% 100%)'}}/>
        {coordinates.slice(1).map((p, i) => {
          const previous = coordinates[i];
          return <span className="form-segment" key={i} style={{
            left: previous.x + '%', top: previous.y + '%', width: (p.x - previous.x) + '%',
            transform: 'skewY(atan2(' + (p.y - previous.y) + 'cqh, ' + (p.x - previous.x) + 'cqw))',
          }}/>;
        })}
        {coordinates.map((p, i) => <span className="form-dot" key={i} data-selected={i === index}
          style={{left: p.x + '%', top: p.y + '%'}}/>)}
      </div>
      <input aria-label={label} aria-valuetext={day(point.date) + ', ' + format(point.value)}
        type="range" min={0} max={last} value={index} onChange={event => setSelected(Number(event.target.value))}
        onPointerMove={event => {
          if (event.pointerType !== 'mouse') return;
          const rect = event.currentTarget.getBoundingClientRect();
          setSelected(Math.max(0, Math.min(last, Math.round((event.clientX - rect.left) / rect.width * last))));
        }}
        onPointerLeave={() => setSelected(undefined)}/>
    </div>
    <div className="form-dates">
      <span>{day(points[0].date)}</span>
      {point.review ? <a href={'#coach?review=' + encodeURIComponent(point.review.jobID)}>
        {format(point.value)} · Review <ArrowUpRight size={12}/></a> :
        <strong>{index !== 0 && index !== last && day(point.date) + ' · '}{format(point.value)}</strong>}
      <span>{day(points[last].date)}</span>
    </div>
  </div>;
}

export function PlayerForm({history, canManage}: {history: ReturnType<typeof playerHistory>; canManage: boolean}) {
  const {rank, latest, scores, form} = history;
  const ranked = scores.length >= 2;
  const points = ranked ? scores : form;
  return <div className="player-form">
    {rank ? <a className="home-rank" href="#library">
      <PlayerRankMark score={rank.score} league={rank.league}/>
      <div><strong>{rank.score.toLocaleString()} <span>RS</span></strong>
        <small>{rank.hudName} · {rank.league ?? 'Ranked'}</small></div>
      <small className="home-rank-source">Finals ID{rank.capturedAt && <time>{day(rank.capturedAt)}</time>}</small>
    </a> : latest ? <a className="home-rank" href="#coach">
      <Crosshair size={22}/><strong>{latest.player.split('#')[0]}</strong><ArrowUpRight size={16}/>
    </a> : canManage && <a className="home-rank" href="#settings?section=integrations">
      <span>Finals ID</span><small>Connect a player</small><ArrowUpRight size={16}/>
    </a>}
    {points.length >= 2 && <Trend key={points.map(point => point.date).join()} points={points} ranked={ranked}/>}
    {points.length < 2 && latest && <small className="form-single">
      {latest.observedEliminations} {latest.observedEliminations === 1 ? 'elimination' : 'eliminations'} · {latest.observedAssists} {latest.observedAssists === 1 ? 'assist' : 'assists'} · {day(latest.recordedAt)}
    </small>}
  </div>;
}
