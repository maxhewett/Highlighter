import { useEffect, useState } from 'react';
import { History, ListChecks, Plus } from 'lucide-react';
import { shortlist } from './ClipReviews';
import type { ReviewPlay } from './ClipReviews';
import { request } from './api';
import type { Job, Library } from './api';

const scenes: Record<string, string> = {
  dashboard: 'skyway-stadium', library: 'monaco', highlights: 'kyoto',
  'daily-reels': 'nozomi-citadel', coach: 'seoul', review: 'bernal',
  'time-machine': 'galaxy-estates', activity: 'sys-horizon', publishing: 'las-vegas',
};

export function Backdrop({page}: {page: string}) {
  const scene = scenes[page] ?? 'fortune-stadium';
  return <div className="arena-light" aria-hidden="true">
    <div key={scene} className="arena-scene" style={{backgroundImage: `url(/embark/arenas/${scene}.jpg)`}}/>
    <div className="arena-reflection"/>
  </div>;
}

function useReviewCount(enabled: boolean, jobs: Job[]) {
  const [count, setCount] = useState(0);
  const revision = jobs.filter(job => job.type === 'highlightReel' && job.state === 'completed')
    .map(job => job.id).join();
  useEffect(() => {
    if (!enabled) return;
    const control = new AbortController();
    const {signal} = control;
    request<ReviewPlay[]>('clip-reviews', 'GET', undefined, signal)
      .then(plays => setCount(shortlist(plays).length))
      .catch(() => { if (!signal.aborted) setCount(0); });
    return () => control.abort();
  }, [enabled, revision]);
  return count;
}

export function ActionRail({page, library, canBuildReels, canManage}: {
  page: string; library: Library; canBuildReels: boolean; canManage: boolean;
}) {
  const count = useReviewCount(canManage && page === 'dashboard', library.jobs);
  return <footer className="action-rail">
    <div className="rail-inner">
      <nav className="home-dock" aria-label="Quick actions">
        {canBuildReels && <a className="home-new" href="#daily-reels?view=new"><Plus size={18}/>New reel</a>}
        {canManage && <a href="#review" aria-current={page === 'review' ? 'page' : undefined}>
          <ListChecks size={18}/>Review clips{page === 'dashboard' && count > 0 && <b>{count}</b>}
        </a>}
        <a href="#time-machine" aria-current={page === 'time-machine' ? 'page' : undefined}><History size={18}/>Time Machine</a>
      </nav>
    </div>
  </footer>;
}
