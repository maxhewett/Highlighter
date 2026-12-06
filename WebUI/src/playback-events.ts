import { editedDuration } from './api';
import type { ReelActivityCue, ReelProgressMarker, ReelStreak, ScanRange } from './api';

export type PlaybackMarker = ReelProgressMarker & { clipStart?: number };
type Clip = ScanRange & { activity?: ReelActivityCue[]; streak?: ReelStreak };

export function playbackTimeline(clips: Clip[], opening = 0, transition = 0) {
  const lengths = clips.map(clip => editedDuration(clip.start, clip.end, clip.streak));
  const overlap = (index: number) => index > 0 && index < clips.length
    ? Math.min(transition, lengths[index - 1] / 3, lengths[index] / 3) : 0;
  const starts: number[] = [];
  const markers: PlaybackMarker[] = [];
  let end = opening;
  clips.forEach((clip, index) => {
    const start = end - overlap(index);
    starts.push(start);
    end = start + lengths[index];
    for (const [cueIndex, cue] of (clip.activity ?? []).entries()) {
      if (cue.time < clip.start || cue.time >= clip.end) continue;
      const time = start + editedDuration(clip.start, cue.time, clip.streak);
      if (time < start + overlap(index) || time >= end - overlap(index + 1)) continue;
      markers.push({id: `${index}-${cueIndex}`, time, kind: cue.kind, clipStart: start});
    }
  });
  return {starts, markers};
}
