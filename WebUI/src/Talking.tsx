import { useEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';
import { editedDuration, request, signedRankScore } from './api';
import { PlayerRankMark } from './LoadoutStrip';
import type { Recording, RecordingMatchSpan, RecordingVoice, ReelStreak, ScanRange, VoiceSummary } from './api';
import { Face, useVoices, VoiceNotice, VoicePanel } from './voices';
import type { Person, SaveAnswer } from './voices';

/** A play in the edited highlight: its range in the recording and where it starts in the edit. */
type Clip = ScanRange & { at: number; streak?: ReelStreak; recordingID?: string };
interface Talker { key: string; person?: Person; voices: VoiceSummary[]; lines: ScanRange[] }

const clock = (seconds: number) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;

/** When someone talks in the video being shown. Short pauses do not split a line. */
function spokenLines(segments: ScanRange[], clips?: Clip[]) {
  const ranges = clips ? clips.flatMap(clip => segments.flatMap(segment => {
    const start = Math.max(segment.start, clip.start), end = Math.min(segment.end, clip.end);
    // The tail of a sentence cut off by the clip's edge is not a line.
    return end > start && end - start >= Math.min(0.5, segment.end - segment.start) ? [{start: clip.at + editedDuration(clip.start, start, clip.streak), end: clip.at + editedDuration(clip.start, end, clip.streak)}] : [];
  })) : segments;
  const lines: ScanRange[] = [];
  for (const range of [...ranges].sort((a, b) => a.start - b.start)) {
    const last = lines.at(-1);
    if (last && range.start - last.end < 0.8) last.end = Math.max(last.end, range.end);
    else lines.push({...range});
  }
  return lines;
}

/** Who talks in a clip. It cannot say who laughed. `clips` is missing while the original recording plays. */
export function Talking({recordingID, recording, check, clips, video, jump}: {
  recordingID?: string; recording?: Recording; check: string; clips?: Clip[]; video: RefObject<HTMLVideoElement | null>; jump: (second: number) => void;
}) {
  const voices = useVoices(check, !!recording);
  const [matches, setMatches] = useState<RecordingMatchSpan[]>([]);
  useEffect(() => {
    setMatches([]);
    if (!recording || recording.game !== 'the-finals') return;
    const controller = new AbortController();
    void request<RecordingMatchSpan[]>(`recordings/${recording.id}/match/timeline`, 'POST', {}, controller.signal)
      .then(setMatches).catch(() => undefined);
    return () => controller.abort();
  }, [recording?.id, recording?.game]);
  const {library, people} = voices;
  const [heard, setHeard] = useState<(RecordingVoice & {recordingID: string})[]>([]);
  const [problem, setProblem] = useState(false);
  const [open, setOpen] = useState<string>();
  const [time, setTime] = useState(0);
  const [paused, setPaused] = useState(true);
  const root = useRef<HTMLElement>(null);
  const line = useRef<ScanRange>(undefined);
  const answered = useRef<string>(undefined);
  const original = !clips;
  const known = Boolean(library?.voices.length);
  const ids = (recordingID ? [recordingID] : [...new Set(clips?.map(clip => clip.recordingID))])
    .filter(id => id && library?.checkedRecordings.includes(id)).join(',');

  useEffect(() => {
    if (!known || !ids) { setHeard([]); return; }
    const abort = new AbortController();
    Promise.all(ids.split(',').map(async id => {
      const found = await request<RecordingVoice[]>(`voices/recordings/${id}`, 'GET', undefined, abort.signal);
      return found.map(voice => ({...voice, recordingID: id}));
    })).then(found => { if (!abort.signal.aborted) { setHeard(found.flat()); setProblem(false); } })
      .catch(() => { if (!abort.signal.aborted) setProblem(true); });
    return () => abort.abort();
  }, [ids, check, known]);
  useEffect(() => {
    const player = video.current;
    if (!player || (!heard.length && !recording)) return;
    line.current = undefined;
    const sync = () => {
      // A tapped voice plays its own line and then stops.
      if (line.current && player.currentTime >= line.current.end) player.pause();
      setTime(player.currentTime);
    };
    const pause = () => { line.current = undefined; setPaused(true); };
    const play = () => setPaused(false);
    // Moving somewhere else in the video plays on from there as usual.
    const seeking = () => { if (line.current && Math.abs(player.currentTime - line.current.start) > 0.5) line.current = undefined; };
    sync();
    setPaused(player.paused);
    player.addEventListener('timeupdate', sync);
    player.addEventListener('pause', pause);
    player.addEventListener('play', play);
    player.addEventListener('seeking', seeking);
    return () => {
      player.removeEventListener('timeupdate', sync);
      player.removeEventListener('pause', pause);
      player.removeEventListener('play', play);
      player.removeEventListener('seeking', seeking);
    };
  }, [video, original, heard]);
  useEffect(() => {
    if (!answered.current) return;
    const id = answered.current;
    answered.current = undefined;
    (root.current?.querySelector<HTMLElement>(`[data-voices~="${id}"]`) ?? root.current?.querySelector<HTMLElement>('.voice-tap'))?.focus({preventScroll: true});
  }, [library]);
  useEffect(() => {
    if (open) root.current?.querySelector('.voice-panel')?.scrollIntoView({
      block: 'nearest', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth',
    });
  }, [open]);

  if (problem) return <p className="compatibility" role="status">Who is talking could not be loaded.</p>;
  if (!library) return null;
  const segments = new Map<string, ScanRange[]>();
  for (const item of heard) {
    const localClips = recordingID ? clips : clips?.filter(clip => clip.recordingID === item.recordingID);
    segments.set(item.voiceID, [...(segments.get(item.voiceID) ?? []), ...spokenLines(item.segments, localClips)]);
  }
  const talker = (key: string, group: VoiceSummary[], person?: Person): Talker[] => {
    const here = group.filter(voice => segments.has(voice.id));
    const lines = spokenLines(here.flatMap(voice => segments.get(voice.id)!));
    // A scrap of speech at the edge of a clip is not worth a name.
    return lines.reduce((total, item) => total + item.end - item.start, 0) < 1 ? [] : [{key, person, voices: here, lines}];
  };
  const talkers = [...people.flatMap(person => talker(`person-${person.key}`, person.voices, person)),
    ...library.voices.filter(voice => !voice.name && !voice.ignored).flatMap(voice => talker(voice.id, [voice]))]
    .sort((a, b) => a.lines[0].start - b.lines[0].start);
  const active = matches.filter(match => time >= match.range.start && time < match.range.end);
  const match = active.length === 1 ? active[0] : undefined;
  const player = match?.embarkID ?? recording?.player;
  const links = voices.directory?.links?.filter(link => player && (player.includes('#')
    ? link.embarkID.toLowerCase() === player.toLowerCase()
    : link.embarkID.split('#')[0].toLowerCase() === player.toLowerCase())) ?? [];
  const link = links.length === 1 ? links[0] : undefined;
  const rank = match?.matchRank;
  const delta = rank?.delta ?? match?.rankedScoreDelta;
  const showPlayer = !!player && (!!link || !!match);
  if (!talkers.length && !voices.notice && !showPlayer) return null;

  const speaking = (lines: ScanRange[]) => lines.some(item => time >= item.start && time < item.end);
  /** Plays the next line, starting again after the last one. Tapping someone who is playing stops the video. */
  function hear(lines: ScanRange[]) {
    const player = video.current;
    if (!player) return;
    if (!player.paused && line.current && speaking(lines)) { player.pause(); return; }
    const next = lines.find(item => item.start > player.currentTime - 0.05) ?? lines[0];
    jump(next.start);
    line.current = next;
    void player.play().catch(() => undefined);
  }
  const answer: SaveAnswer = (changed, input, renamed) => {
    answered.current = changed[0].id;
    void voices.answer(changed, input, renamed).then(saved => { if (saved) setOpen(undefined); else answered.current = undefined; });
  };

  return <section className="talking" ref={root} aria-label="Players and voices">
    {showPlayer && <div className="recording-player">
      <Face name={player} avatar={link && voices.directory?.avatars?.[link.member.id]} small/>
      <strong>{player?.split('#')[0]}</strong>
      {match?.mode && <small>{match.mode}</small>}
      {rank?.scoreAtStart !== undefined && <>
        <PlayerRankMark league={rank.leagueAtStart} score={rank.scoreAtStart}/>
        <span>{rank.scoreAtStart.toLocaleString('en-NZ')} RS at start</span>
      </>}
      {delta !== undefined && <strong data-change={Math.sign(delta)}>{signedRankScore(delta)}</strong>}
    </div>}
    {talkers.length > 0 && <><h3 id="talking-heading">Talking</h3>
    <ul>{talkers.flatMap(({key, person, voices: here, lines}) => {
      const now = speaking(lines), playing = now && !paused;
      const close = (event: {key: string}) => {
        if (event.key !== 'Escape' || open !== key) return;
        setOpen(undefined);
        root.current?.querySelector<HTMLElement>(`[data-voices~="${here[0].id}"]`)?.focus();
      };
      const items = [<li key={key} onKeyDown={close}>
        <button type="button" className="voice-tap" data-voices={here.map(voice => voice.id).join(' ')} data-talking={now} aria-expanded={open === key}
          aria-label={`${playing ? 'Stop' : 'Play'} ${person?.name ?? 'unknown voice'}. Talks at ${clock(lines[0].start)}`} onClick={() => { hear(lines); setOpen(key); }}>
          <Face avatar={person?.avatar} name={person?.name}/>
          <span className="voice-title"><strong>{person?.name ?? 'Who’s this?'}</strong><small>Talks at {clock(lines[0].start)}{person?.embarkID && ` · ${person.embarkID}`}</small></span>
        </button>
      </li>];
      if (open === key) items.push(<li key={`${key}-panel`} className="talking-panel" onKeyDown={close}>
        <VoicePanel directory={voices.directory} voices={here} person={person} people={people} members={voices.directory?.members ?? []} busy={voices.busy} answer={answer}
          parts={here.map(voice => {
            const own = spokenLines(segments.get(voice.id)!);
            return {voice, detail: own.length ? `Talks at ${clock(own[0].start)}` : 'Not in this clip', playing: speaking(own) && !paused, play: () => { if (own.length) hear(own); }};
          })}/>
      </li>);
      return items;
    })}</ul></>}
    <VoiceNotice notice={voices.notice} busy={voices.busy} undo={() => { setOpen(undefined); void voices.undo(); }} dismiss={() => voices.setNotice(undefined)}/>
  </section>;
}
