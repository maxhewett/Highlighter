import { AudioLines, Crosshair, DollarSign, Frown, HeartPulse, Laugh, Shield, Skull, Swords, Target, Users } from 'lucide-react';
import { cueNames, duration, jobPreviewURL } from './api';
import type { HUDCue, Job, ReelProgressMarker, ReelProcessingProgress } from './api';
import './processing.css';

const phaseTitles: Record<ReelProcessingProgress['phase'], string> = {
  scanning: 'Analyzing HUD', recovering: 'Recovering damaged video', planning: 'Planning cuts', rendering: 'Rendering MP4', saving: 'Saving MP4',
};
const symbols: Record<HUDCue['kind'], typeof Target> = {
  elimination: Crosshair, assist: Users, death: Skull, teamWipe: Skull,
  cashoutComplete: DollarSign, cashoutSteal: Swords, stealStopped: Shield,
  revive: HeartPulse, revivePrompt: HeartPulse, laughter: Laugh, frustration: Frown, reaction: AudioLines,
};

export function processingTitle(job: Job) {
  return job.reelProgress ? phaseTitles[job.reelProgress.phase] :
    job.type === 'mediaImport' ? 'Importing recording' : job.type === 'coachingReview' ? 'Reviewing gameplay' :
    job.type === 'coachingExternal' ? 'Generating Codex review' : job.type === 'coachingVideo' ? 'Producing narrated video' : job.type === 'voiceScan' ? 'Finding voices' : job.renderReady ? 'Resuming export' : 'Preparing reel';
}

function markerGroups({range, markers}: ReelProcessingProgress) {
  if (!range || range.end <= range.start) return [];
  const groups = new Map<number, { position:number; events:ReelProgressMarker[] }>();
  for (const marker of markers ?? []) {
    const position = (marker.time - range.start) / (range.end - range.start);
    if (position < 0 || position > 1) continue;
    const slot = Math.round(position * 16);
    const group = groups.get(slot);
    if (group) group.events.push(marker);
    else groups.set(slot, {position, events: [marker]});
  }
  return Array.from(groups.values());
}

export function ReelProcessing({job, showPreview = false, showTitle = true}: {
  job: Job; showPreview?: boolean; showTitle?: boolean;
}) {
  const progress = job.reelProgress;
  const percentage = progress?.fraction === undefined ? undefined : Math.floor(progress.fraction * 100);
  const frameTime = progress?.previewTime;
  const frames = showPreview && frameTime !== undefined ? jobPreviewURL(job) : undefined;
  const groups = progress?.phase === 'scanning' ? markerGroups(progress) : [];

  return <div className="processing-meter">
    {frames && frameTime !== undefined && <figure className="processing-frame">
      <img src={frames} alt="Latest frame analyzed"/>
      <figcaption>{duration(frameTime)}</figcaption>
    </figure>}
    <div className="processing-detail">
      <div className="processing-label">
        {showTitle && <span>{processingTitle(job)}</span>}
        {percentage !== undefined && <strong>{percentage}%</strong>}
      </div>
      {(progress || job.type === 'mediaImport') && <div className={groups.length ? 'processing-track with-markers' : 'processing-track'}>
        <progress max={100} value={percentage} aria-label={processingTitle(job)}/>
        {groups.map(({position, events}) => {
          const event = events.find(({kind}) => kind === 'teamWipe' || kind.startsWith('cashout') || kind === 'stealStopped') ?? events[0];
          const Icon = symbols[event.kind];
          const label = events.map(item => `${cueNames[item.kind]} at ${duration(item.time)}`).join(', ');
          return <span key={events[0].id} className={`processing-marker ${event.kind}`} style={{left: `${position * 100}%`}}
            role="img" aria-label={label} title={label}><Icon size={12} aria-hidden="true"/></span>;
        })}
      </div>}
      {progress?.phase === 'scanning' && progress.range && <div className="processing-times">
        <span>{duration(progress.range.start)}</span><span>{duration(progress.range.end)}</span>
      </div>}
    </div>
  </div>;
}
