import { Crosshair, FastForward, Flag, Handshake, UsersRound, Zap } from 'lucide-react';
import type { HighlightCounts, ReelStreak } from './api';
import './highlight-badges.css';

const events = [
  { key: 'eliminations', label: 'elimination', icon: Crosshair },
  { key: 'killStreaks', label: 'kill streak', icon: Zap },
  { key: 'teamWipes', label: 'team wipe', icon: UsersRound },
  { key: 'objectives', label: 'objective play', icon: Flag },
  { key: 'assists', label: 'assist', icon: Handshake },
] as const;

function badges(counts?: HighlightCounts) {
  if (!counts) return [];
  return events.flatMap(event => {
    const count = counts[event.key] ?? 0;
    return count > 0 ? [{ ...event, count, description: `${count} detected ${event.label}${count === 1 ? '' : 's'}` }] : [];
  });
}

export function StreakBadges({streak}: {streak: ReelStreak}) {
  const gaps = streak.fastForwards.length;
  const kills = streak.killNumbers?.at(-1) ?? streak.eliminations.length;
  if (kills < 3 && !gaps) return null;
  return <span className="highlight-badges">
    {kills >= 3 && <span className="highlight-badge killStreaks"><Zap size={13} aria-hidden="true"/>{kills}-kill streak</span>}
    {gaps > 0 && <span className="highlight-badge fast-forward" title={`${gaps} ${gaps === 1 ? 'gap' : 'gaps'} played at double speed`}>
      <FastForward size={13} aria-hidden="true"/>2× gaps
    </span>}
  </span>;
}

export function highlightDescription(counts?: HighlightCounts) {
  const details = badges(counts).map(item => item.description);
  return details.length ? `${details.join(', ')} in the highlight reel` : undefined;
}

export function HighlightBadges({ counts, overlay = false }: {counts?: HighlightCounts; overlay?: boolean}) {
  const items = badges(counts);
  if (!items.length) return null;
  return <span className={overlay ? 'highlight-badges on-thumbnail' : 'highlight-badges'}
    role="img" aria-label={highlightDescription(counts)}>
    {items.map(({ key, description, icon: Icon, count }) =>
      <span className={`highlight-badge ${key}`} key={key} title={`${description} in the reel`}>
        <Icon size={13} aria-hidden="true"/><span aria-hidden="true">{count}</span>
      </span>)}
  </span>;
}
