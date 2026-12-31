import { useEffect, useMemo, useRef, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { Megaphone, Pause, Play, X } from 'lucide-react';
import { request } from './api';
import type { DiscordPlayerMember, VoiceAnswer, VoiceLibrary, VoicePeople, VoiceSummary } from './api';
import './voices.css';

/** Everyone the owner has named. Several voices can be the same person. */
export interface Person { key: string; name: string; label: string; discord?: DiscordPlayerMember; embarkID?: string; avatar?: string; voices: VoiceSummary[] }
interface Notice { message: string; error?: boolean; undo?: boolean }
export type SaveAnswer = (voices: VoiceSummary[], answer: VoiceAnswer, person?: Person) => void;

export const reasonText = (reason: unknown) => reason instanceof Error ? reason.message : String(reason);
export const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const recordingCount = (voices: VoiceSummary[]) => new Set(voices.flatMap(voice => voice.appearances.map(item => item.recordingID))).size;
export const heardIn = (voices: VoiceSummary[]) => {
  const count = recordingCount(voices);
  return count ? `In ${plural(count, 'recording')}` : 'Not in a checked recording';
};
export const talkTime = (voice: VoiceSummary) => voice.appearances.reduce((total, item) => total + item.seconds, 0);

export function groupPeople(voices: VoiceSummary[], directory?: VoicePeople): Person[] {
  const groups = new Map<string, VoiceSummary[]>();
  for (const voice of voices) {
    if (!voice.name || voice.ignored) continue;
    const link = directory?.links?.find(item => voice.embarkID
      ? same(item.embarkID, voice.embarkID!) : item.member.id === voice.discord?.id);
    const key = voice.embarkID?.toLowerCase() ?? link?.embarkID.toLowerCase() ?? voice.discord?.id ?? voice.name.toLowerCase();
    groups.set(key, [...groups.get(key) ?? [], voice]);
  }
  const people = [...groups].map(([key, members]) => {
    // The voice heard most comes first. It is the one that plays for this person.
    const sorted = members.sort((a, b) => talkTime(b) - talkTime(a) || a.number - b.number);
    const link = directory?.links?.find(item => item.embarkID.toLowerCase() === key);
    const discord = sorted[0].discord ?? link?.member;
    const avatar = discord && directory?.avatars?.[discord.id];
    return {key, name: sorted[0].name!, discord, embarkID: sorted[0].embarkID ?? link?.embarkID, avatar, voices: sorted};
  });
  // Two Discord members can use the same display name.
  return people.map(person => ({...person, label: people.some(other => other !== person && same(other.name, person.name)) && person.discord
    ? `${person.name} (@${person.discord.username ?? person.discord.id})` : person.name}))
    .sort((a, b) => a.label.localeCompare(b.label));
}

/** The voice list with everything that changes it. `check` changes when a recording was checked for voices. */
export function useVoices(check: string, includePlayers = false) {
  const [library, setLibrary] = useState<VoiceLibrary>();
  const [directory, setDirectory] = useState<VoicePeople>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Notice>();
  const [failed, setFailed] = useState('');
  useEffect(() => {
    const abort = new AbortController();
    request<VoiceLibrary>('voices', 'GET', undefined, abort.signal).then(loaded => { setLibrary(loaded); setFailed(''); })
      .catch(reason => { if (!abort.signal.aborted) setFailed(reasonText(reason)); });
    return () => abort.abort();
  }, [check]);
  const enabled = library?.enabled;
  useEffect(() => {
    if (!enabled && !includePlayers) { setDirectory(undefined); return; }
    const abort = new AbortController();
    // Names can still be typed by hand, so a problem here is not worth an error.
    const load = () => void request<VoicePeople>('voices/people', 'GET', undefined, abort.signal).then(setDirectory).catch(() => undefined);
    load();
    const timer = setInterval(load, 60_000);
    return () => { abort.abort(); clearInterval(timer); };
  }, [enabled, includePlayers, library?.voices]);
  const people = useMemo(() => groupPeople(library?.voices ?? [], directory), [library, directory]);

  async function change(action: () => Promise<VoiceLibrary | void>, message: (updated?: VoiceLibrary) => string, undo = false) {
    setBusy(true);
    setNotice(undefined);
    try {
      const updated = await action() ?? undefined;
      if (updated) setLibrary(updated);
      setNotice({message: message(updated), undo: undo && updated?.canUndo});
      return true;
    } catch (reason) {
      setNotice({message: reasonText(reason), error: true});
      return false;
    } finally {
      setBusy(false);
    }
  }

  const answer = (voices: VoiceSummary[], input: VoiceAnswer, renamed?: Person) => change(
    () => request<VoiceLibrary>('voices', 'PATCH', {voiceIDs: voices.map(voice => voice.id), ...input}), updated => {
      if ('gameAnnouncer' in input) return 'Game announcer. Hidden from your list and clips.';
      if ('unknown' in input) return 'Moved back to “Who’s this?”';
      const name = updated?.voices.find(voice => voice.id === voices[0].id)?.name;
      return renamed ? `${renamed.name} is now ${name}.` : `That’s ${name}, in ${plural(recordingCount(voices), 'recording')}.`;
    }, true);
  const undo = () => change(() => request<VoiceLibrary>('voices/undo', 'POST'), () => 'Put back.');
  return {library, people, directory, busy, failed, notice, setNotice, change, answer, undo};
}

/** Plays every sample of one voice in a row, so there is only one button to press. */
export function useSamples(fail: (message: string) => void) {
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
    stop();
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

export function Face({name, game, small, avatar}: {name?: string; game?: boolean; small?: boolean; avatar?: string}) {
  return <span className={`voice-face${name || game ? '' : ' unknown'}${small ? ' small' : ''}`} aria-hidden="true">
    {avatar ? <img alt="" src={`data:image/png;base64,${avatar}`}/> : game ? <Megaphone size={20}/> : name ? Array.from(name.trim())[0]?.toUpperCase() : '?'}</span>;
}

interface AnswerProps { directory?: VoicePeople; people: Person[]; members: DiscordPlayerMember[]; busy: boolean; answer: SaveAnswer }

const Chip = ({name, suffix, busy, pick}: {name: string; suffix?: string; busy: boolean; pick: () => void}) =>
  <button type="button" className="voice-chip" disabled={busy} onClick={pick}><Face name={name} small/><span>{name}{suffix && <small> {suffix}</small>}</span></button>;

function NameForm({label, initial = '', focus = true, known, members, busy, save}: {
  label: string; initial?: string; focus?: boolean; known: Person[]; members: DiscordPlayerMember[]; busy: boolean; save: (answer: VoiceAnswer) => void;
}) {
  const [name, setName] = useState(initial);
  const query = name.trim().toLowerCase();
  const search = query && !same(name.trim(), initial);
  const taken = new Set(known.map(person => person.discord?.id));
  const people = search ? known.filter(person => person.label.toLowerCase().includes(query)).slice(0, 4) : [];
  const found = search ? members.filter(member => !taken.has(member.id) &&
    (member.displayName.toLowerCase().includes(query) || member.username?.includes(query))).slice(0, 6) : [];
  const submit = (event: FormEvent) => { event.preventDefault(); if (query) save({name: name.trim()}); };
  return <>
    <form className="voice-name-form" onSubmit={submit}>
      <label>{label}<input autoFocus={focus} maxLength={40} autoComplete="off" value={name} onFocus={event => event.target.select()}
        placeholder={members.length ? 'Type a name or search Discord' : 'Type a name'} onChange={event => setName(event.target.value)}/></label>
      <button className="primary-button" disabled={busy || !query || name.trim() === initial}>Save</button>
    </form>
    {people.length + found.length > 0 && <div className="voice-chips">
      {people.map(person => <Chip key={person.key} name={person.label} busy={busy} pick={() => save({sameAs: person.voices[0].id})}/>)}
      {found.map(member => <Chip key={member.id} name={member.displayName} suffix={member.username ? `@${member.username} on Discord` : 'on Discord'} busy={busy}
        pick={() => save({discordUserID: member.id})}/>)}
    </div>}
  </>;
}

/** The choices for who some voices are. `not` is the person they turned out not to be. */
function Ask({voices, not, people, members, busy, answer}: AnswerProps & {voices: VoiceSummary[]; not?: Person}) {
  const [typing, setTyping] = useState(false);
  const others = people.filter(person => person.key !== not?.key);
  const game = voices.every(voice => voice.ignored);
  // A long list would bury the few people who talk most. The rest can be found by typing.
  const often = new Set([...others].sort((a, b) => talkTime(b.voices[0]) - talkTime(a.voices[0])).slice(0, 6));
  const nobody = others.length === 0 && !not && !game;
  return <>
    {not && <p>Not {not.name}. Who is it?</p>}
    {typing || nobody ? <NameForm label={nobody ? 'Name' : 'Their name'} focus={typing} known={others} members={members} busy={busy} save={input => answer(voices, input)}/> :
      others.length > 0 && <div className="voice-chips">{others.filter(person => often.has(person)).map(person =>
        <Chip key={person.key} name={person.label} busy={busy} pick={() => answer(voices, {sameAs: person.voices[0].id})}/>)}</div>}
    <div className="voice-other">
      {!typing && !nobody && <button type="button" className="text-button" onClick={() => setTyping(true)}>Someone else</button>}
      {!game && <button type="button" className="text-button" disabled={busy} onClick={() => answer(voices, {gameAnnouncer: true})}>Game announcer</button>}
      {(not || game) && <button type="button" className="text-button" disabled={busy} onClick={() => answer(voices, {unknown: true})}>Not sure</button>}
    </div>
  </>;
}

/** Opens under a voice that was tapped. The same choices show in People and next to a clip. */
export function VoicePanel({voices, person, parts, ...props}: AnswerProps & {voices: VoiceSummary[]; person?: Person;
  parts: {voice: VoiceSummary; detail: string; playing: boolean; play: () => void}[]}) {
  const [wrong, setWrong] = useState<VoiceSummary[]>();
  const [renaming, setRenaming] = useState(false);
  let content: ReactNode;
  if (!person) content = <Ask voices={voices} {...props}/>;
  else if (wrong) content = <Ask voices={wrong} not={person} {...props}/>;
  else if (renaming) content = <NameForm label="Change name" initial={person.name} known={props.people.filter(other => other.key !== person.key)}
    members={props.members} busy={props.busy} save={input => props.answer(person.voices, input, person)}/>;
  else content = <>
    {parts.length > 1 && <><p>{parts.length} voices make up {person.name}</p><ul className="voice-parts">{parts.map(({voice, detail, playing, play}, index) => <li key={voice.id}>
      <button type="button" className="voice-part-play" data-talking={playing} aria-label={`${playing ? 'Stop' : 'Play'} voice ${index + 1}, ${detail}`} onClick={play}>
        {playing ? <Pause size={18} aria-hidden="true"/> : <Play size={18} aria-hidden="true"/>}</button>
      <span>{detail}</span>
      <button type="button" className="text-button" aria-label={`Voice ${index + 1} is not ${person.name}`} onClick={() => setWrong([voice])}>Not {person.name}?</button>
    </li>)}</ul></>}
    <div className="voice-other">
      {parts.length < 2 && <button type="button" className="text-button" onClick={() => setWrong(voices)}>Not {person.name}?</button>}
      <button type="button" className="text-button" onClick={() => setRenaming(true)}>Change name</button>
    </div>
  </>;
  return <div className="voice-panel">{content}
    {!wrong && !renaming && !!props.directory?.players?.length &&
      <LinkPlayer key={person?.key} person={person} directory={props.directory} busy={props.busy}
        save={input => props.answer(voices, input, person)}/>}
  </div>;
}

function LinkPlayer({person, directory, busy, save}: {
  person?: Person; directory: VoicePeople; busy: boolean; save: (input: VoiceAnswer) => void;
}) {
  const [player, setPlayer] = useState(person?.embarkID ?? '');
  const [member, setMember] = useState(person?.discord?.id ?? '');
  const linked = directory.links?.find(item => same(item.embarkID, player));
  const selected = linked?.member.id ?? member;
  const changed = player !== person?.embarkID || selected !== (person?.discord?.id ?? '');
  return <form className="voice-link" onSubmit={event => {
    event.preventDefault();
    if (player) save({embarkID:player, discordUserID:selected || undefined});
  }}>
    <label>Finals ID<select value={player} onChange={event => setPlayer(event.target.value)}>
      <option value="">Choose player</option>
      {directory.players.map(id => <option key={id} value={id}>{id}</option>)}
    </select></label>
    <label>Discord<select value={selected} disabled={!!linked} onChange={event => setMember(event.target.value)}>
      <option value="">No Discord account</option>
      {directory.members.map(item => <option key={item.id} value={item.id}
        disabled={directory.links?.some(link => link.member.id === item.id && !same(link.embarkID, player))}>
        {item.displayName}{item.username ? ` · @${item.username}` : ` · ${item.id}`}
      </option>)}
    </select></label>
    <button className="primary-button" disabled={busy || !player || !changed}>Link person</button>
  </form>;
}

/** Says what the last change did, with a way back. Errors stay until they are dismissed. */
export function VoiceNotice({notice, busy, undo, dismiss}: {notice?: Notice; busy: boolean; undo: () => void; dismiss: () => void}) {
  const box = useRef<HTMLDivElement>(null);
  const hide = useRef(dismiss);
  useEffect(() => { hide.current = dismiss; });
  useEffect(() => {
    if (!notice || notice.error) return;
    const timer = setInterval(() => {
      if (!box.current?.matches(':hover, :focus-within')) hide.current();
    }, notice.undo ? 10_000 : 4_000);
    return () => clearInterval(timer);
  }, [notice]);
  return <div className="voice-notice" ref={box} role={notice?.error ? 'alert' : 'status'}>{notice && <div>
    <span>{notice.message}</span>
    {notice.undo && <button type="button" className="voice-undo" disabled={busy} onClick={undo}>Undo</button>}
    {notice.error && <button type="button" className="voice-undo" aria-label="Dismiss" onClick={dismiss}><X size={18} aria-hidden="true"/></button>}
  </div>}</div>;
}
