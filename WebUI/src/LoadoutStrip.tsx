import { Crosshair, Layers2, Shield } from 'lucide-react';
import { useState } from 'react';
import { loadoutLabel } from './api';
import type { DetectedLoadout } from './api';

function WeaponMark({weapon}: {weapon: string}) {
  const [missing, setMissing] = useState(false);
  const slug = weapon.toLowerCase().match(/[a-z0-9]+/g)?.join('-');
  return slug && !missing
    ? <img src={`/embark/weapons/${slug}.webp`} alt="" loading="lazy" decoding="async" width={78} height={30} onError={() => setMissing(true)}/>
    : <Crosshair size={15} aria-hidden="true"/>;
}

export function LoadoutStrip({loadouts}: {loadouts: DetectedLoadout[]}) {
  if (!loadouts.length) return null;
  return <span className="loadout-strip" aria-label="Observed loadouts">
    {loadouts.map(loadout => (
      <span className="loadout-chip" data-build={loadout.build} key={loadoutLabel(loadout)} title={loadoutLabel(loadout)}>
        {loadout.weapon ? <WeaponMark weapon={loadout.weapon}/> : <Layers2 size={15} aria-hidden="true"/>}
        <span><small>{loadout.build}</small>{loadout.weapon && <b>{loadout.weapon}</b>}</span>
      </span>
    ))}
  </span>;
}

export function PlayerRankMark({league, score}: {league?: string; score?: number}) {
  const label = league?.toLowerCase().trim() ?? '';
  const division = /^((?:bronze|silver|gold|platinum|diamond))[\s–-]+([1-4])$/.exec(label);
  // Embark publishes fixed bands through Diamond 2. Ruby also depends on leaderboard place.
  const index = score !== undefined && score >= 0 && score < 47_500 ? Math.floor(score / 2_500) : undefined;
  const tier = index === undefined ? undefined : ['bronze', 'silver', 'gold', 'platinum', 'diamond'][Math.floor(index / 4)];
  const inferred = tier && index !== undefined && (!label || label === tier) ? `${tier}-${4 - index % 4}` : undefined;
  const asset = label === 'ruby' ? 'ruby' : division ? `${division[1]}-${division[2]}` : inferred;
  return asset ? <img className="game-player-rank" src={`/embark/ranks/${asset}.png`} alt="" width={22} height={22}/>
    : <Shield size={15} aria-hidden="true"/>;
}

export function EmbarkCredit() {
  return <a className="embark-credit" href="https://www.embark-studios.com/press" target="_blank" rel="noreferrer">
    <span><img src="/embark/studio-mark.webp" alt="" width={55} height={21}/></span> Arena art by Embark Studios
  </a>;
}
