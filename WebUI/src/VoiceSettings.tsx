import { useEffect, useMemo, useRef, useState } from 'react';
import { Play, Square, Trash2 } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { DiscordPlayerMember, Job, Recording, VoiceLibrary, VoicePeople, VoiceSummary } from './api';

interface PersonOption { label: string; member: DiscordPlayerMember }

const voiceName = (voice: VoiceSummary) => voice.name ?? `Voice ${voice.number}`;
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const talkTime = (seconds: number) => seconds < 90 ? `${Math.round(seconds)} sec` : `${Math.round(seconds / 60)} min`;

export function VoiceSettings({recordings, jobs, refresh}: {recordings: Recording[]; jobs: Job[]; refresh: () => Promise<void>}) {
  const [library, setLibrary] = useState<VoiceLibrary>();
  const [people, setPeople] = useState<VoicePeople>();
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{message: string; error?: boolean}>();
  const [playing, setPlaying] = useState<string>();
  const player = useRef<{audio: HTMLAudioElement; url: string}>(undefined);
  const checks = jobs.filter(job => job.type === 'voiceScan');
  const active = checks.filter(job => job.state === 'queued' || job.state === 'running').length;
  // A failure stops mattering once a later check of the same recording works.
  const failed = checks.filter((job, index) => job.state === 'failed' &&
    checks.findIndex(other => other.recordingID === job.recordingID) === index);
  const finished = checks.filter(job => job.state === 'completed').length;

  useEffect(() => {
    const abort = new AbortController();
    request<VoiceLibrary>('voices', 'GET', undefined, abort.signal).then(setLibrary)
      .catch(reason => { if (!abort.signal.aborted) setFeedback({message: String(reason), error: true}); });
    return () => abort.abort();
  }, [active, finished]);
  const enabled = library?.enabled;
  useEffect(() => {
    if (!enabled) { setPeople(undefined); return; }
    const abort = new AbortController();
    // Names can still be typed by hand, so a problem here is not worth an error.
    const load = () => void request<VoicePeople>('voices/people', 'GET', undefined, abort.signal).then(setPeople).catch(() => undefined);
    load();
    const timer = setInterval(load, 60_000);
    return () => { abort.abort(); clearInterval(timer); };
  }, [enabled]);
  const options = useMemo(() => {
    const members = people?.members ?? [];
    const count = new Map<string, number>();
    for (const member of members) count.set(member.displayName.toLowerCase(), (count.get(member.displayName.toLowerCase()) ?? 0) + 1);
    // Two members can use the same display name.
    return members.map((member): PersonOption => ({member,
      label: (count.get(member.displayName.toLowerCase()) ?? 0) > 1 ? `${member.displayName} (@${member.username ?? member.id})` : member.displayName}));
  }, [people]);
  useEffect(() => stop, []);

  function stop() {
    if (!player.current) return;
    player.current.audio.pause();
    URL.revokeObjectURL(player.current.url);
    player.current = undefined;
    setPlaying(undefined);
  }

  async function play(voice: VoiceSummary, index: number) {
    const key = `${voice.id}-${index}`;
    const same = playing === key;
    stop();
    if (same) return;
    setFeedback(undefined);
    setPlaying(key);
    try {
      const response = await fetch(`/api/v1/voices/${voice.id}/samples/${index}`);
      if (!response.ok) throw new Error(((await response.json().catch(() => ({}))) as {reason?: string}).reason ?? 'The sample could not be played.');
      const url = URL.createObjectURL(await response.blob());
      const audio = new Audio(url);
      player.current = {audio, url};
      audio.onended = stop;
      await audio.play();
    } catch (reason) {
      stop();
      setPlaying(undefined);
      setFeedback({message: String(reason), error: true});
    }
  }

  async function change(message: string, action: () => Promise<VoiceLibrary | void>) {
    setBusy(true);
    setFeedback(undefined);
    try {
      const updated = await action();
      if (updated) setLibrary(updated);
      setFeedback({message});
      return true;
    } catch (reason) {
      setFeedback({message: String(reason), error: true});
      return false;
    } finally {
      setBusy(false);
    }
  }

  async function check(input: {recordingID?: string; expectedVoices?: number}) {
    await change('Checking for voices. New voices appear here as each recording finishes.', async () => {
      await request('voices/scan', 'POST', input);
      await refresh();
    });
  }

  if (!library) return <section className="settings-panel"><h2>Voices</h2>
    {feedback ? <p className="media-error" role="alert">{feedback.message}</p> : <p role="status">Loading voices…</p>}</section>;
  const shown = library.voices.filter(voice => !voice.ignored), ignored = library.voices.filter(voice => voice.ignored);
  const merge = (voice: VoiceSummary, other: VoiceSummary) => change(`Merged into ${other.name ?? voice.name ?? voiceName(other)}.`,
    () => request<VoiceLibrary>(`voices/${voice.id}/combine`, 'POST', {into: other.id}));
  const row = (voice: VoiceSummary) => <VoiceRow key={voice.id + (voice.name ?? '')} voice={voice} busy={busy} playing={playing}
    others={library.voices.filter(other => other.id !== voice.id)} options={options} play={index => void play(voice, index)}
    save={(name, member) => change(name ? `Saved as ${name}.` : 'Name removed.',
      () => request<VoiceLibrary>(`voices/${voice.id}`, 'PATCH', member ? {discordUserID: member.id} : {name}))}
    ignore={value => change(value ? `${voiceName(voice)} is ignored. You can find it under Ignored.` : `${voiceName(voice)} is back in the list.`,
      () => request<VoiceLibrary>(`voices/${voice.id}`, 'PATCH', {ignored: value}))}
    merge={other => merge(voice, other)}
    remove={() => change(`${voiceName(voice)} was deleted.`, () => request<VoiceLibrary>(`voices/${voice.id}`, 'DELETE'))}/>;
  const checked = recordings.filter(recording => library.checkedRecordings.includes(recording.id))
    .sort((a, b) => Date.parse(b.recordedAt) - Date.parse(a.recordedAt));
  return <>
    <section className="settings-panel" aria-labelledby="voices-heading">
      <h2 id="voices-heading">Voices</h2>
      <p>Name the people you play with once, and Highlighter recognizes their voices in later recordings. It listens to the first audio track, so voice chat has to be recorded there. This is experimental and can mix people up.</p>
      <p>Audio and voiceprints stay on this Mac. A voiceprint can identify a person, so let your group know before you turn this on.</p>
      {library.detail && <p role="status">{library.detail}</p>}
      <label className="daily-check"><input type="checkbox" checked={library.enabled} disabled={busy || (!library.available && !library.enabled)}
        onChange={event => {
          const enabled = event.target.checked;
          void change(enabled ? 'New recordings will be checked for voices.' : 'Voice recognition is off. Saved voices are kept until you delete them.',
            () => request<VoiceLibrary>('settings/voices', 'PUT', {enabled}));
        }}/> Recognize voices in recordings</label>
      {!library.modelInstalled && library.available && <p>The first check downloads an 11 MB voice model from Hugging Face.</p>}
      {library.enabled && library.uncheckedRecordings > 0 && <p><button type="button" className="secondary-button" disabled={busy || active > 0}
        onClick={() => void check({})}>Check {plural(Math.min(library.uncheckedRecordings, 50), 'earlier recording')}</button></p>}
      {active > 0 && <p role="status">Checking {plural(active, 'recording')}…</p>}
      {failed.length > 0 && <p className="media-error">{plural(failed.length, 'recording')} could not be checked. <a href="#activity">See Activity</a></p>}
      {feedback && <p role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'media-error' : undefined}>{feedback.message}</p>}
      <p><small>Voice models by pyannote, WeSpeaker and BUT Speech@FIT, converted by Argmax. <a href="/licenses/SpeakerKit.txt">Credits and licenses</a></small></p>
    </section>
    <section className="settings-panel" aria-labelledby="people-heading">
      <h2 id="people-heading">Voices found{shown.length > 0 && ` · ${shown.length}`}</h2>
      {library.voices.length === 0 ? <p>No voices yet.</p> : <>
        <p>Play a few samples, then add a name. If one person shows up as two voices, merge them. Ignore voices you don’t want to see, such as the game’s announcers. Highlighter still recognizes an ignored voice, so it won’t come back as a new one.</p>
        {library.enabled && people && <p>{people.members.length > 0 ? 'Start typing to choose someone from Discord, or enter any name.' :
          people.source === 'swiftBot' ? 'Waiting for SwiftBot to send the people in your Discord server. In SwiftBot’s Highlighter settings, turn on reply sync and Include Discord names. Nobody appears until SwiftBot is up to date.' :
          people.source === 'parent' ? 'People from Discord come from the parent Highlighter, once it is up to date and paired with SwiftBot.' :
          <>To choose people from Discord, pair SwiftBot in <a href="#publishing">Publishing</a>.</>}</p>}
        <datalist id="voice-people">{options.map(option => <option key={option.member.id} value={option.label}>
          {option.member.username && `@${option.member.username}`}</option>)}</datalist>
        {shown.length > 0 ? <ul className="voice-list">{shown.map(row)}</ul> : <p>Every voice is ignored.</p>}
        {ignored.length > 0 && <details className="voice-ignored"><summary>Ignored · {ignored.length}</summary>
          <ul className="voice-list">{ignored.map(row)}</ul></details>}
        <button type="button" className="secondary-button" disabled={busy} onClick={() => {
          if (confirm('Delete every voice, name and voiceprint? This cannot be undone. Your recordings are not changed.'))
            void change('All voices were deleted.', () => request<VoiceLibrary>('voices', 'DELETE'));
        }}><Trash2 size={15} aria-hidden="true"/> Delete all voices</button>
      </>}
    </section>
    {checked.length > 0 && <section className="settings-panel voice-recordings" aria-labelledby="checked-heading">
      <h2 id="checked-heading">Checked recordings</h2>
      <p>If two people ended up as one voice, check that recording again with the number of voices you expect. Count the game’s announcers too.</p>
      <ul className="skipped-recordings">{checked.map(recording => <CheckedRecording key={recording.id} recording={recording}
        voices={shown.filter(voice => voice.appearances.some(item => item.recordingID === recording.id))}
        disabled={busy || !library.enabled || active > 0} check={expectedVoices => void check({recordingID: recording.id, expectedVoices})}/>)}</ul>
    </section>}
  </>;
}

function VoiceRow({voice, others, options, busy, playing, play, save, ignore, merge, remove}: {
  voice: VoiceSummary; others: VoiceSummary[]; options: PersonOption[]; busy: boolean; playing?: string; play: (index: number) => void;
  save: (name: string, member?: DiscordPlayerMember) => Promise<boolean>; ignore: (value: boolean) => Promise<boolean>;
  merge: (other: VoiceSummary) => Promise<boolean>; remove: () => Promise<boolean>;
}) {
  const [input, setInput] = useState(voice.name ?? '');
  const label = voiceName(voice);
  const typed = input.trim();
  const member = options.find(option => same(option.label, typed))?.member ?? (typed === voice.name ? voice.discord : undefined);
  const mergeable = others.filter(other => !other.ignored);

  function submit() {
    const name = member?.displayName ?? typed;
    // Two Discord members can use the same display name.
    const taken = others.find(other => member && other.discord ? other.discord.id === member.id : other.name && same(other.name, name));
    if (!taken) void save(name, member);
    else if (confirm(`Voice ${taken.number} is already ${taken.name ?? name}. Merge ${label} into it? This cannot be undone.`)) void merge(taken);
  }

  const seconds = voice.appearances.reduce((total, item) => total + item.seconds, 0);
  return <li>
    <div><strong>{label}</strong>
      <small>{voice.appearances.length ? `${plural(voice.appearances.length, 'recording')} · ${talkTime(seconds)} of speech` : 'Not in any checked recording'}{
        voice.discord && ` · ${voice.discord.username ? `@${voice.discord.username}` : 'from'} on Discord`}</small></div>
    <div className="voice-samples">{Array.from({length: voice.samples}, (_, index) => {
      const active = playing === `${voice.id}-${index}`;
      return <button type="button" key={index} className="secondary-button" aria-label={`${active ? 'Stop' : 'Play'} sample ${index + 1} of ${label}`}
        onClick={() => play(index)}>{active ? <Square size={14} aria-hidden="true"/> : <Play size={14} aria-hidden="true"/>} {index + 1}</button>;
    })}</div>
    {!voice.ignored && <form onSubmit={event => { event.preventDefault(); submit(); }}>
      <input aria-label={`Name for ${label}`} placeholder="Name" list="voice-people" autoComplete="off" maxLength={80} value={input}
        onChange={event => setInput(event.target.value)}/>
      <button className="secondary-button" disabled={busy || typed === (voice.name ?? '') && member?.id === voice.discord?.id}>Save</button>
    </form>}
    <div className="voice-actions">
      {!voice.ignored && mergeable.length > 0 && <select aria-label={`Merge ${label} with another voice`} value="" disabled={busy} onChange={event => {
        const other = mergeable.find(item => item.id === event.target.value);
        if (other && confirm(`Merge ${label} with ${voiceName(other)}? They become one voice, and this cannot be undone.`)) void merge(other);
      }}><option value="">Merge with…</option>{mergeable.map(other => <option key={other.id} value={other.id}>
        {other.name ? `${other.name} · Voice ${other.number}` : voiceName(other)}</option>)}</select>}
      <button type="button" className="secondary-button" disabled={busy} aria-label={`${voice.ignored ? 'Stop ignoring' : 'Ignore'} ${label}`}
        onClick={() => void ignore(!voice.ignored)}>{voice.ignored ? 'Stop ignoring' : 'Ignore'}</button>
      <button type="button" className="secondary-button" disabled={busy} aria-label={`Delete ${label}`} onClick={() => {
        if (confirm(`Delete ${label} and its voiceprint? This cannot be undone. A later recording can find the voice again as a new one.`)) void remove();
      }}><Trash2 size={15} aria-hidden="true"/></button>
    </div>
  </li>;
}

function CheckedRecording({recording, voices, disabled, check}: {
  recording: Recording; voices: VoiceSummary[]; disabled: boolean; check: (expectedVoices?: number) => void;
}) {
  const [expected, setExpected] = useState('');
  return <li>
    <div><a href={`#highlights?recording=${encodeURIComponent(recording.id)}`}>{recordingTitle(recording)}</a>
      <small>{voices.length ? voices.map(voiceName).join(', ') : 'No voices found'}</small></div>
    <form onSubmit={event => { event.preventDefault(); check(expected ? Number(expected) : undefined); }}>
      <label><span>Voices</span><input type="number" min={1} max={12} step={1} placeholder="Auto" value={expected}
        onChange={event => setExpected(event.target.value)}/></label>
      <button className="secondary-button" disabled={disabled}>Check again</button>
    </form>
  </li>;
}
