import { useEffect, useMemo, useRef, useState } from 'react';
import { Play, Square, Trash2, X } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { DiscordPlayerMember, Job, Recording, VoiceLibrary, VoicePeople, VoiceSummary } from './api';

interface PersonOption { label: string; member: DiscordPlayerMember }
interface Feedback { message: string; error?: boolean; undo?: VoiceSummary }

const voiceName = (voice: VoiceSummary) => voice.name ?? `Voice ${voice.number}`;
const reasonText = (reason: unknown) => reason instanceof Error ? reason.message : String(reason);
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const talkTime = (voice: VoiceSummary) => voice.appearances.reduce((total, item) => total + item.seconds, 0);
const heardIn = (voice: VoiceSummary) => voice.appearances.length ? `In ${plural(voice.appearances.length, 'recording')}` : 'Not in a checked recording';

export function VoiceSettings({recordings, jobs, refresh}: {recordings: Recording[]; jobs: Job[]; refresh: () => Promise<void>}) {
  const [library, setLibrary] = useState<VoiceLibrary>();
  const [people, setPeople] = useState<VoicePeople>();
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<Feedback>();
  const [currentID, setCurrentID] = useState<string>();
  const [skipped, setSkipped] = useState<string[]>([]);
  const {playing, play, stop} = useSamples(message => setFeedback({message, error: true}));
  const checks = jobs.filter(job => job.type === 'voiceScan');
  const active = checks.filter(job => job.state === 'queued' || job.state === 'running').length;
  // A failure stops mattering once a later check of the same recording works.
  const failed = checks.filter((job, index) => job.state === 'failed' &&
    checks.findIndex(other => other.recordingID === job.recordingID) === index);
  const finished = checks.filter(job => job.state === 'completed').length;

  useEffect(() => {
    const abort = new AbortController();
    request<VoiceLibrary>('voices', 'GET', undefined, abort.signal).then(setLibrary)
      .catch(reason => { if (!abort.signal.aborted) setFeedback({message: reasonText(reason), error: true}); });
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

  const visible = (library?.voices ?? []).filter(voice => !voice.ignored).sort((a, b) => talkTime(b) - talkTime(a));
  // In a fixed order, so the names stay in place from one voice to the next.
  const named = visible.filter(voice => voice.name).sort((a, b) => a.name!.localeCompare(b.name!) || a.number - b.number);
  const unnamed = visible.filter(voice => !voice.name);
  const waiting = unnamed.filter(voice => !skipped.includes(voice.id));
  // A check that finishes in the background must not swap the voice someone is naming.
  const current = waiting.find(voice => voice.id === currentID) ?? waiting[0];
  useEffect(() => setCurrentID(current?.id), [current?.id]);

  async function change(result: Feedback, action: () => Promise<VoiceLibrary | void>) {
    setBusy(true);
    setFeedback(undefined);
    try {
      const updated = await action();
      if (updated) setLibrary(updated);
      setFeedback(result);
      return true;
    } catch (reason) {
      setFeedback({message: reasonText(reason), error: true});
      return false;
    } finally {
      setBusy(false);
    }
  }

  const merge = (voice: VoiceSummary, other: VoiceSummary) => {
    stop();
    return change({message: voice.name ? `${voice.name} is now part of ${voiceName(other)}.` : `Voice ${voice.number} is ${voiceName(other)}.`, undo: voice},
      () => request<VoiceLibrary>(`voices/${voice.id}/combine`, 'POST', {into: other.id}));
  };

  /** A name that is already in use means the two voices are one person. */
  function assign(voice: VoiceSummary, input: string) {
    const typed = input.trim();
    const member = options.find(option => same(option.label, typed))?.member ?? (typed === voice.name ? voice.discord : undefined);
    const name = member?.displayName ?? typed;
    if (!name) return Promise.resolve(false);
    // Two Discord members can use the same display name.
    const known = library!.voices.find(other => other.id !== voice.id && (member && other.discord ? other.discord.id === member.id : other.name && same(other.name, name)));
    if (known) return merge(voice, known);
    stop();
    return change({message: voice.name ? `${voice.name} is now ${name}.` : `Voice ${voice.number} is ${name}.`, undo: voice},
      () => request<VoiceLibrary>(`voices/${voice.id}`, 'PATCH', member ? {discordUserID: member.id} : {name}));
  }

  function ignore(voice: VoiceSummary, ignored: boolean) {
    stop();
    return change({message: ignored ? `${voiceName(voice)} is ignored.` : `${voiceName(voice)} is back.`, undo: voice},
      () => request<VoiceLibrary>(`voices/${voice.id}`, 'PATCH', {ignored}));
  }

  function remove(voice: VoiceSummary) {
    if (!confirm(`Delete ${voiceName(voice)}? This cannot be undone. A later recording can find the voice again as a new one.`)) return;
    stop();
    void change({message: `${voiceName(voice)} was deleted.`}, () => request<VoiceLibrary>(`voices/${voice.id}`, 'DELETE'));
  }

  async function undo(voice: VoiceSummary) {
    stop();
    if (await change({message: 'Undone.'}, () => request<VoiceLibrary>('voices/undo', 'POST'))) {
      setSkipped(ids => ids.filter(id => id !== voice.id));
      setCurrentID(voice.id);
    }
  }

  const check = (input: {recordingID?: string; expectedVoices?: number}) => change({message: 'Checking. Voices appear here when it’s done.'}, async () => {
    await request('voices/scan', 'POST', input);
    await refresh();
  });

  if (!library) return <section className="settings-panel"><h2>Voices</h2>
    {feedback ? <p className="media-error" role="alert">{feedback.message}</p> : <p role="status">Loading voices…</p>}</section>;
  return <>
    <datalist id="voice-people">{options.map(option => <option key={option.member.id} value={option.label}>
      {option.member.username && `@${option.member.username}`}</option>)}</datalist>
    <section className="settings-panel" aria-labelledby="voices-heading">
      <h2 id="voices-heading">Voices</h2>
      <label className="daily-check"><input type="checkbox" checked={library.enabled} disabled={busy || (!library.available && !library.enabled)}
        onChange={event => {
          const enabled = event.target.checked;
          void change({message: enabled ? 'New recordings will be checked for voices.' : 'Voice recognition is off. Your voices are kept.'},
            () => request<VoiceLibrary>('settings/voices', 'PUT', {enabled}));
        }}/> Recognize voices in recordings</label>
      {library.detail && <p role="status">{library.detail}</p>}
      {!library.enabled && <p>Name your group once, and Highlighter recognizes them in later recordings. It’s experimental and can mix people up. Everything stays on this Mac, but a voiceprint can identify a person, so tell your group first.
        {library.available && !library.modelInstalled && ' The first check downloads an 11 MB voice model from Hugging Face.'}</p>}
      {active > 0 ? <p role="status">Checking {plural(active, 'recording')}…</p> : library.enabled && library.uncheckedRecordings > 0 &&
        <p><button type="button" className="secondary-button" disabled={busy} onClick={() => void check({})}>
          Check {plural(Math.min(library.uncheckedRecordings, 50), 'earlier recording')}</button></p>}
      {failed.length > 0 && <p className="media-error">{plural(failed.length, 'recording')} could not be checked. <a href="#activity">See Activity</a></p>}
      {library.enabled && library.voices.length === 0 && active === 0 && <p>No voices yet.</p>}
    </section>
    {current && <WhoIsThis voice={current} left={waiting.length} named={named} fromDiscord={options.length > 0} busy={busy} playing={playing === current.id}
      play={() => void play(current)} assign={name => assign(current, name)} pick={other => void merge(current, other)} ignore={() => void ignore(current, true)}
      skip={() => { stop(); setFeedback(undefined); setSkipped(ids => [...ids, current.id]); }}/>}
    {!current && unnamed.length > 0 && <section className="settings-panel voice-done">
      <p>{plural(unnamed.length, 'voice')} skipped.</p>
      <button type="button" className="secondary-button" onClick={() => setSkipped([])}>Go through {unnamed.length === 1 ? 'it' : 'them'} again</button>
    </section>}
    {named.length > 0 && <section className="settings-panel" aria-labelledby="people-heading">
      <h2 id="people-heading">People</h2>
      <ul className="voice-list">{named.map(voice => <Person key={voice.id} voice={voice} others={named.filter(other => other.id !== voice.id)}
        busy={busy} playing={playing === voice.id} play={() => void play(voice)} rename={name => assign(voice, name)} merge={other => merge(voice, other)}
        ignore={() => void ignore(voice, true)} remove={() => remove(voice)}/>)}</ul>
    </section>}
    <MoreOptions library={library} recordings={recordings} people={people} busy={busy} checking={active > 0} playing={playing} play={voice => void play(voice)}
      restore={voice => void ignore(voice, false)} check={input => void check(input)} removeAll={() => {
        if (!confirm('Delete every voice and name? This cannot be undone. Your recordings are not changed.')) return;
        stop();
        void change({message: 'All voices were deleted.'}, () => request<VoiceLibrary>('voices', 'DELETE'));
      }}/>
    {feedback && <div className="voice-feedback" data-error={feedback.error || undefined}>
      <span role={feedback.error ? 'alert' : 'status'}>{feedback.message}</span>
      {feedback.undo && library.canUndo && <button type="button" className="secondary-button" disabled={busy} onClick={() => void undo(feedback.undo!)}>Undo</button>}
      <button type="button" className="icon-button" aria-label="Dismiss" onClick={() => setFeedback(undefined)}><X size={16} aria-hidden="true"/></button>
    </div>}
  </>;
}

/** Plays every sample of one voice in a row, so there is only one button to press. */
function useSamples(fail: (message: string) => void) {
  const [playing, setPlaying] = useState<string>();
  const player = useRef<{audio: HTMLAudioElement; url?: string}>(undefined);

  function stop() {
    const old = player.current;
    player.current = undefined;
    setPlaying(undefined);
    old?.audio.pause();
    if (old?.url) URL.revokeObjectURL(old.url);
  }
  useEffect(() => stop, []);

  async function play(voice: VoiceSummary) {
    const again = playing === voice.id;
    stop();
    if (again) return;
    const own: {audio: HTMLAudioElement; url?: string} = {audio: new Audio()};
    player.current = own;
    setPlaying(voice.id);
    try {
      for (let index = 0; index < voice.samples; index++) {
        const response = await fetch(`/api/v1/voices/${voice.id}/samples/${index}`);
        if (!response.ok) throw new Error(((await response.json().catch(() => ({}))) as {reason?: string}).reason ?? 'The sample could not be played.');
        const sample = await response.blob();
        if (player.current !== own) return;
        if (own.url) URL.revokeObjectURL(own.url);
        own.url = own.audio.src = URL.createObjectURL(sample);
        const ended = new Promise(resolve => { own.audio.onended = resolve; });
        await own.audio.play();
        await ended;
        if (player.current !== own) return;
      }
      stop();
    } catch (reason) {
      // Stopping while a sample loads also ends up here.
      if (player.current !== own) return;
      stop();
      fail(reasonText(reason));
    }
  }
  return {playing, play, stop};
}

function PlayButton({label, playing, disabled, play}: {label: string; playing: boolean; disabled: boolean; play: () => void}) {
  return <button type="button" className="secondary-button voice-play" disabled={disabled} aria-label={`${playing ? 'Stop' : 'Play'} ${label}`} onClick={play}>
    {playing ? <Square size={15} aria-hidden="true"/> : <Play size={15} aria-hidden="true"/>}</button>;
}

function WhoIsThis({voice, left, named, fromDiscord, busy, playing, play, assign, pick, ignore, skip}: {
  voice: VoiceSummary; left: number; named: VoiceSummary[]; fromDiscord: boolean; busy: boolean; playing: boolean; play: () => void;
  assign: (name: string) => Promise<boolean>; pick: (other: VoiceSummary) => void; ignore: () => void; skip: () => void;
}) {
  const [name, setName] = useState('');
  const playButton = useRef<HTMLButtonElement>(null);
  const shown = useRef(voice.id);
  useEffect(() => {
    if (shown.current === voice.id) return;
    shown.current = voice.id;
    setName('');
    // The next voice starts at its play button, so a repeated key press cannot answer for it.
    playButton.current?.focus({preventScroll: true});
  }, [voice.id]);
  return <section className="settings-panel voice-question" aria-labelledby="who-heading">
    <div className="voice-question-heading"><h2 id="who-heading">Who is this?</h2><small>{left === 1 ? 'Last one' : `${left} to go`}</small></div>
    <div className="voice-listen">
      <button ref={playButton} type="button" className="primary-button" disabled={voice.samples === 0} onClick={play}>
        {playing ? <Square size={16} aria-hidden="true"/> : <Play size={16} aria-hidden="true"/>} {playing ? 'Stop' : 'Play voice'}</button>
      <small>Voice {voice.number} · {heardIn(voice)}</small>
    </div>
    {named.length > 0 && <div className="voice-names" role="group" aria-labelledby="who-names"><small id="who-names">Already named? Tap their name.</small>{named.map(other =>
      <button type="button" key={other.id} className="secondary-button" disabled={busy} onClick={() => pick(other)}>
        {named.some(item => item !== other && same(item.name!, other.name!)) ? `${other.name} (${other.discord?.username ? `@${other.discord.username}` : `Voice ${other.number}`})` : other.name}</button>)}</div>}
    <form onSubmit={event => { event.preventDefault(); void assign(name); }}>
      <input aria-label="Name" placeholder={`${named.length ? 'Someone else' : 'Name'}${fromDiscord ? ', or search Discord' : ''}`} list="voice-people" autoComplete="off" maxLength={80}
        value={name} onChange={event => setName(event.target.value)}/>
      <button className="secondary-button" disabled={busy || !name.trim()}>Save</button>
    </form>
    <div className="voice-other-answers">
      <button type="button" className="text-button" disabled={busy} onClick={ignore}>Ignore this voice</button>
      <button type="button" className="text-button" disabled={busy} onClick={skip}>Not sure, skip</button>
    </div>
  </section>;
}

function Person({voice, others, busy, playing, play, rename, merge, ignore, remove}: {
  voice: VoiceSummary; others: VoiceSummary[]; busy: boolean; playing: boolean; play: () => void;
  rename: (name: string) => Promise<boolean>; merge: (other: VoiceSummary) => Promise<boolean>; ignore: () => void; remove: () => void;
}) {
  const [editing, setEditing] = useState(false);
  const [name, setName] = useState('');
  const label = voiceName(voice);
  return <li>
    <PlayButton label={label} playing={playing} disabled={voice.samples === 0} play={play}/>
    <div><strong>{label}</strong><small>{heardIn(voice)}{voice.discord?.username && ` · @${voice.discord.username}`}</small></div>
    <button type="button" className="text-button" aria-expanded={editing} aria-label={`${editing ? 'Close' : 'Edit'} ${label}`}
      onClick={() => { setName(label); setEditing(!editing); }}>{editing ? 'Close' : 'Edit'}</button>
    {editing && <div className="voice-edit">
      <form onSubmit={event => { event.preventDefault(); void rename(name).then(saved => { if (saved) setEditing(false); }); }}>
        <input aria-label={`New name for ${label}`} list="voice-people" autoComplete="off" maxLength={80} value={name} onChange={event => setName(event.target.value)}/>
        <button className="secondary-button" disabled={busy || !name.trim() || name.trim() === voice.name}>Rename</button>
      </form>
      <div>
        {others.length > 0 && <select aria-label={`Merge ${label} with someone`} value="" disabled={busy} onChange={event => {
          const other = others.find(item => item.id === event.target.value);
          if (other) void merge(other);
        }}><option value="">Merge with…</option>{others.map(other => <option key={other.id} value={other.id}>
          {others.some(item => item !== other && same(item.name!, other.name!)) ? `${other.name} · Voice ${other.number}` : other.name}</option>)}</select>}
        <button type="button" className="secondary-button" disabled={busy} onClick={ignore}>Ignore</button>
        <button type="button" className="secondary-button" disabled={busy} onClick={remove}>Delete</button>
      </div>
    </div>}
  </li>;
}

function MoreOptions({library, recordings, people, busy, checking, playing, play, restore, check, removeAll}: {
  library: VoiceLibrary; recordings: Recording[]; people?: VoicePeople; busy: boolean; checking: boolean; playing?: string; play: (voice: VoiceSummary) => void;
  restore: (voice: VoiceSummary) => void; check: (input: {recordingID: string; expectedVoices?: number}) => void; removeAll: () => void;
}) {
  const [recordingID, setRecordingID] = useState('');
  const [expected, setExpected] = useState('');
  const ignored = library.voices.filter(voice => voice.ignored);
  const checked = recordings.filter(recording => library.checkedRecordings.includes(recording.id))
    .sort((a, b) => Date.parse(b.recordedAt) - Date.parse(a.recordedAt));
  const heard = library.voices.filter(voice => voice.appearances.some(item => item.recordingID === recordingID));
  return <details className="settings-panel voice-more"><summary>More options{ignored.length > 0 && ` · ${ignored.length} ignored`}</summary>
    {ignored.length > 0 && <section><h3>Ignored voices</h3>
      <ul className="voice-list">{ignored.map(voice => <li key={voice.id}>
        <PlayButton label={voiceName(voice)} playing={playing === voice.id} disabled={voice.samples === 0} play={() => play(voice)}/>
        <div><strong>{voiceName(voice)}</strong><small>{heardIn(voice)}</small></div>
        <button type="button" className="text-button" disabled={busy} aria-label={`Stop ignoring ${voiceName(voice)}`} onClick={() => restore(voice)}>Stop ignoring</button>
      </li>)}</ul></section>}
    {library.enabled && checked.length > 0 && <section><h3>Two people sound like one?</h3>
      <p>Check a recording again and say how many voices are in it. Count the game’s announcers too.</p>
      <form className="voice-recheck" onSubmit={event => { event.preventDefault(); check({recordingID, expectedVoices: expected ? Number(expected) : undefined}); }}>
        <select aria-label="Recording" value={recordingID} onChange={event => setRecordingID(event.target.value)}>
          <option value="">Choose a recording</option>{checked.map(recording => <option key={recording.id} value={recording.id}>
            {recordingTitle(recording)}</option>)}</select>
        <input aria-label="Number of voices" type="number" min={1} max={12} step={1} placeholder="Voices" value={expected} onChange={event => setExpected(event.target.value)}/>
        <button className="secondary-button" disabled={busy || checking || !recordingID}>Check again</button>
      </form>
      {recordingID && <p>{heard.length ? `Found so far: ${heard.map(voiceName).join(', ')}` : 'No voices found so far.'}</p>}</section>}
    {library.enabled && people && people.members.length === 0 && <section><h3>Names from Discord</h3>
      <p>{people.source === 'swiftBot' ? 'Waiting for SwiftBot to send your server’s members. In SwiftBot’s Highlighter settings, turn on reply sync and Include Discord names and avatars. SwiftBot also has to be up to date.' :
        people.source === 'parent' ? 'These come from the parent Highlighter, once it is up to date and paired with SwiftBot.' :
        <>Pair SwiftBot in <a href="#publishing">Publishing</a> to pick people from your Discord server.</>}</p></section>}
    <section><h3>About voices</h3>
      <p>Highlighter listens to the first audio track, so voice chat has to be recorded there. It can mix people up. Audio and voiceprints stay on this Mac.</p>
      <p><small>Voice models by pyannote, WeSpeaker and BUT Speech@FIT, converted by Argmax. <a href="/licenses/SpeakerKit.txt">Credits and licenses</a></small></p>
      {library.voices.length > 0 && <button type="button" className="secondary-button" disabled={busy} onClick={removeAll}><Trash2 size={15} aria-hidden="true"/> Delete all voices</button>}
    </section>
  </details>;
}
