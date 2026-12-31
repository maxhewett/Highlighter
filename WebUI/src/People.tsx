import { useEffect, useRef, useState } from 'react';
import { Pause, Play } from 'lucide-react';
import type { Job, Recording, VoiceSummary } from './api';
import { Face, heardIn, plural, talkTime, useSamples, useVoices, VoiceNotice, VoicePanel } from './voices';
import type { Person, SaveAnswer } from './voices';

/** Everyone heard in the recordings. Tapping a voice plays it, and the choices open right underneath. */
export function People({recordings, jobs}: {recordings: Recording[]; jobs: Job[]}) {
  const checks = jobs.filter(job => job.type === 'voiceScan');
  const active = checks.filter(job => job.state === 'queued' || job.state === 'running').length;
  const voices = useVoices(`${active}-${checks.filter(job => job.state === 'completed').length}`);
  const {library, people} = voices;
  const {playing, play, stop} = useSamples(message => voices.setNotice({message, error: true}));
  const [open, setOpen] = useState<string>();
  const [showHidden, setShowHidden] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const answered = useRef<{voice?: string}>(undefined);
  useEffect(() => {
    if (!answered.current) return;
    const {voice} = answered.current;
    answered.current = undefined;
    // On to the next unknown voice, or back to the person that was changed.
    (voice && root.current?.querySelector<HTMLElement>(`[data-voices~="${voice}"]`) || root.current?.querySelector<HTMLElement>('.voice-tap'))?.focus({preventScroll: true});
  }, [library]);

  if (!library) return voices.failed ? <p className="media-error" role="alert">{voices.failed}</p> : <p role="status">Loading voices…</p>;
  const dates = new Map(recordings.map(recording => [recording.id, recording.recordedAt]));
  const detail = (voice: VoiceSummary) => {
    const last = dates.get(voice.appearances[0]?.recordingID);
    if (!last) return heardIn([voice]);
    return `${heardIn([voice])}, ${voice.appearances.length > 1 ? 'last ' : ''}on ${new Date(last).toLocaleDateString(undefined, {day: 'numeric', month: 'short'})}`;
  };
  const byTalk = (list: VoiceSummary[]) => list.sort((a, b) => talkTime(b) - talkTime(a) || a.number - b.number);
  const unnamed = byTalk(library.voices.filter(voice => !voice.ignored && !voice.name));
  // Someone heard once is rarely part of the group. With only a recording or two checked, that says nothing yet.
  const compare = library.voices.some(voice => voice.appearances.length > 1);
  const once = compare ? unnamed.filter(voice => voice.appearances.length < 2) : [];
  const unknown = unnamed.filter(voice => !once.includes(voice));
  const game = byTalk(library.voices.filter(voice => voice.ignored));
  const hidden = [game.length > 0 && plural(game.length, 'game announcer'), once.length > 0 && `${once.length} heard only once`].filter(Boolean).join(', ');

  function hear(voice: VoiceSummary) {
    if (playing === voice.id) stop(); else void play(voice);
  }
  const answer: SaveAnswer = (changed, input, renamed) => {
    stop();
    answered.current = {voice: people.some(person => person.voices.includes(changed[0])) ? changed[0].id : undefined};
    void voices.answer(changed, input, renamed).then(saved => { if (saved) setOpen(undefined); else answered.current = undefined; });
  };
  const row = (key: string, title: string, about: string, heard: VoiceSummary[], person?: Person) => {
    const talking = heard.some(voice => voice.id === playing);
    return <li key={key} onKeyDown={event => {
      if (event.key !== 'Escape' || open !== key) return;
      setOpen(undefined);
      event.currentTarget.querySelector<HTMLElement>('.voice-tap')?.focus();
    }}>
      <button type="button" className="voice-tap" data-voices={heard.map(voice => voice.id).join(' ')} data-talking={talking} aria-expanded={open === key}
        aria-label={`${talking ? 'Stop' : 'Play'} ${title}. ${about}`} onClick={() => { hear(heard.find(voice => voice.id === playing) ?? heard[0]); setOpen(key); }}>
        <Face avatar={person?.avatar} name={person?.name} game={heard[0].ignored}/>
        <span className="voice-title"><strong>{title}</strong><small>{talking ? 'Playing' : about}{person?.embarkID && ` · ${person.embarkID}`}</small></span>
        {talking ? <Pause size={20} aria-hidden="true"/> : <Play size={20} aria-hidden="true"/>}
      </button>
      {open === key && <VoicePanel directory={voices.directory} voices={heard} person={person} people={people} members={voices.directory?.members ?? []} busy={voices.busy} answer={answer}
        parts={heard.map(voice => ({voice, detail: detail(voice), playing: playing === voice.id, play: () => hear(voice)}))}/>}
    </li>;
  };

  return <div className="people" ref={root}>
    {!library.enabled && <p>{library.voices.length ? 'Voice recognition is off, so new recordings are not checked.' : 'Highlighter can recognize who is talking in your recordings.'} <a href="#settings?section=voices">
      {library.voices.length ? 'Turn it on in Settings' : 'Set it up in Settings'}</a></p>}
    {active > 0 && <p role="status">Checking {plural(active, 'recording')} for voices…</p>}
    {library.enabled && library.voices.length === 0 && active === 0 && <p>No voices yet. They show up here after a recording with voice chat is checked. <a href="#settings?section=voices">Voice settings</a></p>}
    {unknown.length > 0 && <section aria-labelledby="who-heading">
      <div className="people-heading"><h2 id="who-heading">Who’s this?</h2><p>Tap a voice to hear it.</p></div>
      <ul className="voice-rows">{unknown.map(voice => row(voice.id, 'Unknown voice', detail(voice), [voice]))}</ul>
    </section>}
    {people.length > 0 && <section aria-labelledby="group-heading">
      <div className="people-heading"><h2 id="group-heading">Your group</h2></div>
      <ul className="voice-rows">{people.map(person => row(`person-${person.key}`, person.name,
        [heardIn(person.voices), person.discord?.username && `@${person.discord.username}`].filter(Boolean).join(' · '), person.voices, person))}</ul>
    </section>}
    {hidden && <section>
      <button type="button" className="text-button" aria-expanded={showHidden} onClick={() => setShowHidden(!showHidden)}>{showHidden ? 'Hide' : 'Show'} {hidden}</button>
      {showHidden && <ul className="voice-rows">{[...game, ...once].map(voice => row(voice.id, voice.ignored ? 'Game announcer' : 'Unknown voice', detail(voice), [voice]))}</ul>}
    </section>}
    <VoiceNotice notice={voices.notice} busy={voices.busy} undo={() => { stop(); setOpen(undefined); answered.current = {}; void voices.undo(); }} dismiss={() => voices.setNotice(undefined)}/>
  </div>;
}
