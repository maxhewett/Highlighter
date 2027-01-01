import { useEffect, useState } from 'react';
import { ArrowRight, CalendarDays, Clapperboard, LoaderCircle, Play, RefreshCw, Search } from 'lucide-react';
import { duration, loadoutLabel, request, thumbURL, signedRankScore } from './api';
import type { DetectedLoadout } from './api';
import { arenaImage } from './arenaImages';
import { EmbarkCredit, LoadoutStrip, PlayerRankMark } from './LoadoutStrip';

type GamePerspective = {
  recordingID: string;
  title: string;
  childID?: string;
  childName?: string;
  embarkID?: string;
  range: {start: number; end: number};
  evidence: 'confirmed' | 'hudActivity' | 'playScope' | 'timeOverlap';
  thumbnail: boolean;
};
type Game = {
  id: string;
  startedAt: string;
  endedAt: string;
  maps: string[];
  mode?: string;
  players: {embarkID: string; matchRank?: {delta?: number}; rank?: {score: number; league?: string; capturedAt?: string}; loadouts?: DetectedLoadout[]}[];
  perspectives: GamePerspective[];
};
type GameLibrary = {games: Game[]; warnings: string[]; lookupAvailable: boolean};

const matchTime = new Intl.DateTimeFormat(undefined, {
  weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit',
});
const calendarDay = new Intl.DateTimeFormat('en-CA', {year: 'numeric', month: '2-digit', day: '2-digit'});
const confidence = {confirmed: 'Confirmed match', hudActivity: 'HUD and match timing agree', playScope: 'PlayScope and HUD agree', timeOverlap: 'Recording time overlaps'};

function perspectiveHref(view: GamePerspective) {
  const params = new URLSearchParams({view: 'recordings', recording: view.recordingID, at: view.range.start.toFixed(2)});
  if (view.childID) params.set('child', view.childID);
  return '#library?' + params.toString();
}

function GameArt({game}: {game: Game}) {
  const primary = game.perspectives.find(view => view.thumbnail);
  const fallback = primary?.childID
    ? `/api/v1/instances/${encodeURIComponent(primary.childID)}/recordings/${encodeURIComponent(primary.recordingID)}/thumbnail`
    : primary ? thumbURL(primary.recordingID) : undefined;
  const official = arenaImage(game.maps[0]);
  const [failed, setFailed] = useState<string[]>([]);
  const url = [official, fallback].find(candidate => candidate && !failed.includes(candidate));
  return <div className="game-art" aria-hidden="true">
    {url && <img src={url} alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer"
      onError={() => setFailed(items => [...items, url])}/>}
  </div>;
}

function GameCard({game}: {game: Game}) {
  const [expanded, setExpanded] = useState(false);
  const started = new Date(game.startedAt);
  const names = game.maps.length ? game.maps.join(' · ') : game.mode ?? 'THE FINALS';
  const cameras = new Set(game.perspectives.filter(view => view.evidence !== 'timeOverlap' && view.embarkID)
    .map(view => view.embarkID?.toLowerCase())).size;
  return <article className="game-card">
    <div className="game-cover">
      <GameArt game={game}/>
      {game.mode && game.maps.length > 0 && <span className="game-mode">{game.mode}</span>}
      <div className="game-cover-copy">
        <h2>{names}</h2>
        <time dateTime={game.startedAt}>{matchTime.format(started)}</time>
      </div>
    </div>
    <div className="game-card-body">
      <ul className="game-players" aria-label="Players">
        {game.players.map(player => <li key={player.embarkID}
          title={player.rank ? [player.rank.league, player.rank.score.toLocaleString() + ' RS',
            player.rank.capturedAt && 'Snapshot ' + matchTime.format(new Date(player.rank.capturedAt))].filter(Boolean).join(' · ') : undefined}>
          <span className="game-player-identity">
            {player.rank && <PlayerRankMark league={player.rank.league} score={player.rank.score}/>}
            <strong>{player.embarkID.split('#')[0]}</strong>
            {player.matchRank?.delta !== undefined
              ? <strong data-change={Math.sign(player.matchRank.delta)}>{signedRankScore(player.matchRank.delta)}</strong>
              : player.rank && <small>{player.rank.league ?? player.rank.score.toLocaleString() + ' RS'}</small>}
          </span>
          {player.loadouts && <LoadoutStrip loadouts={player.loadouts}/>}
        </li>)}
      </ul>
      <div className="game-card-actions">
        {game.perspectives.length > 0
          ? <button type="button" className="text-button" aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>
              <Clapperboard size={16}/> {game.perspectives.length} {game.perspectives.length === 1 ? 'recording' : 'recordings'}
              {cameras > 1 && <small>· {cameras} perspectives</small>}
            </button>
          : <span className="game-no-recording">No recording found</span>}
        <a className="icon-button" aria-label="Build a reel for this date"
          href={'#daily-reels?view=new&sourceDate=' + encodeURIComponent(calendarDay.format(started))}><ArrowRight size={17}/></a>
      </div>
      {expanded && <ul className="game-perspectives">
        {game.perspectives.map(view => <li key={(view.childID ?? 'local') + '/' + view.recordingID}>
          <a href={perspectiveHref(view)} title={view.title}>
            <Play size={15}/>
            <span><strong>{view.embarkID?.split('#')[0] ?? view.childName ?? view.title}</strong>
              <small>{[view.embarkID && (view.childName ?? 'This Mac'), confidence[view.evidence],
                duration(view.range.start) + '–' + duration(view.range.end)].filter(Boolean).join(' · ')}</small></span>
          </a>
        </li>)}
      </ul>}
    </div>
  </article>;
}

export function GamesLibrary() {
  const [library, setLibrary] = useState<GameLibrary>();
  const [query, setQuery] = useState('');
  const [before, setBefore] = useState<number>();
  const [generation, setGeneration] = useState(0);
  const [busy, setBusy] = useState(true);
  const [error, setError] = useState('');
  useEffect(() => {
    const controller = new AbortController();
    setBusy(true);
    setError('');
    void request<GameLibrary>('games' + (before ? '?before=' + before : ''), 'GET', undefined, controller.signal)
      .then(setLibrary).catch(reason => { if (!controller.signal.aborted) setError(String(reason)); })
      .finally(() => { if (!controller.signal.aborted) setBusy(false); });
    return () => controller.abort();
  }, [before, generation]);

  const filter = query.trim().toLowerCase();
  const games = (library?.games ?? []).filter(game => !filter ||
    [...game.maps, game.mode, ...game.players.flatMap(player => [player.embarkID, ...(player.loadouts ?? []).map(loadoutLabel)])]
      .join(' ').toLowerCase().includes(filter));
  return <section className="games-library" aria-label="Games">
    <div className="library-toolbar games-toolbar">
      <label className="search"><Search size={18}/><input type="search" placeholder="Search maps, players or loadouts"
        aria-label="Search games" value={query} onChange={event => setQuery(event.target.value)}/></label>
      <button type="button" className="secondary-button" disabled={busy} onClick={() => setGeneration(n => n + 1)}>
        <RefreshCw size={16} className={busy ? 'spin' : undefined}/> Refresh games
      </button>
    </div>
    {error && <p className="media-error" role="alert">{error}</p>}
    {Boolean(library?.warnings.length) && <ul className="library-source-notices">
      {[...new Set(library?.warnings ?? [])].map(warning => <li key={warning}>{warning}</li>)}
    </ul>}
    {busy && !library ? <div className="empty" role="status"><LoaderCircle size={23} className="spin"/><p>Loading match history…</p></div>
      : games.length ? <div className="games-grid">{games.map(game => <GameCard game={game} key={game.id}/>)}</div>
      : !error && <div className="empty"><CalendarDays size={26}/><h2>{filter ? 'No games match your search' : 'No games in this period'}</h2>
        {!filter && !library?.lookupAvailable && <a className="text-button" href="#settings?section=integrations">Connect finals.id</a>}
        <a className="text-button" href="#library?view=recordings">Open recordings</a>
      </div>}
    <div className="game-pagination">
      {before && <button type="button" className="secondary-button" disabled={busy} onClick={() => setBefore(undefined)}>Latest games</button>}
      <button type="button" className="text-button" disabled={busy}
        onClick={() => setBefore((before ?? Date.now() / 1000) - 14 * 86_400)}>Older games</button>
      <span className="game-credits">
        <a href="https://finals.id/" target="_blank" rel="noreferrer">Match data by finals.id</a>
        <EmbarkCredit/>
        <a href="https://www.thefinals.wiki/wiki/Weapons" target="_blank" rel="noreferrer">Weapon reference</a>
      </span>
    </div>
  </section>;
}
