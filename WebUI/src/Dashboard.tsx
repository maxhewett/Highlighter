import { ArrowRight, CircleAlert, Film, FolderPlus, Play } from 'lucide-react';
import { duration, recordingTitle, reelPosterURL, thumbURL } from './api';
import type { Job, Library, Recording } from './api';
import { HighlightBadges } from './HighlightBadges';
import { RecordingCard } from './LibraryView';
import './workspace.css';

export function Dashboard({library, reels, openRecording, highlightLink, canBuildReels}: {
  library: Library; reels: Map<string, Job>; openRecording: (item: Recording) => void; highlightLink: (id: string) => string;
  canBuildReels: boolean;
}) {
  const ready = library.recordings.filter(item => item.state === 'ready');
  const featuredJob = library.jobs.find(job => job.recordingID && reels.get(job.recordingID)?.id === job.id &&
    ready.some(item => item.id === job.recordingID));
  const featured = ready.find(item => item.id === featuredJob?.recordingID) ?? ready[0];
  const poster = featuredJob?.reelPosterTime !== undefined ? reelPosterURL(featuredJob.id) : undefined;
  const original = featured?.thumbnail ? thumbURL(featured.id) : undefined;
  const [reelName, ...reelDetails] = featuredJob?.reelTitle?.split(' · ') ?? [];
  const recent = ready.filter(item => item.id !== featured?.id)
    .sort((a, b) => b.recordedAt.localeCompare(a.recordedAt)).slice(0, 3);

  return <>
    <section className="dashboard-feature" aria-labelledby="feature-title">
      {(poster || original) && <div className="dashboard-feature-cover">
        <img className="dashboard-feature-image" src={poster ?? original} alt=""
          onError={event => { if (original && event.currentTarget.getAttribute('src') !== original) event.currentTarget.src = original; }}/>
      </div>}
      <div className="dashboard-feature-copy">
        {featured && <p className="feature-label">{featuredJob ? 'Latest highlight reel' : 'Latest recording'}</p>}
        <h2 id="feature-title">{reelName ?? (featured ? recordingTitle(featured) : 'Add your first recording')}</h2>
        {featured && <p className="feature-detail">{reelDetails.length ? reelDetails.join(' · ') :
          [featured.player, featured.metadata && duration(featured.metadata.duration)].filter(Boolean).join(' · ')}</p>}
        {!featured && <p className="feature-detail">Watch a local folder or mounted share for new gameplay.</p>}
        {featuredJob && <HighlightBadges counts={featuredJob.highlightCounts}/>}
        <div className="dashboard-actions">
          {featured && featuredJob ? <a className="primary-button" href={highlightLink(featured.id)}><Play size={16}/> Watch highlight</a>
            : featured ? <button className="primary-button" type="button" onClick={() => openRecording(featured)}><Play size={16}/> Play recording</button>
            : <a className="primary-button" href="#folders"><FolderPlus size={16}/> Add a watch folder</a>}
          {featuredJob && canBuildReels && <a className="secondary-button" href="#daily-reels?view=new"><Film size={16}/> New reel</a>}
        </div>
      </div>
    </section>
    {library.scanErrors.length > 0 && <a href="#folders" className="folder-review-link">
      <CircleAlert size={17}/>
      {library.scanErrors.length === 1 ? 'A watch folder needs attention' : 'Watch folders need attention'} <ArrowRight size={15}/>
    </a>}
    {recent.length > 0 && <section className="recent-recordings" aria-labelledby="recent-title">
      <div className="section-heading"><h2 id="recent-title">Recent recordings</h2>
        <a href="#library" className="text-button">View library <ArrowRight size={16}/></a>
      </div>
      <div className="media-grid">{recent.map(recording =>
        <RecordingCard key={recording.id} recording={recording} reel={reels.get(recording.id)} openRecording={openRecording}/>)}</div>
    </section>}
  </>;
}
