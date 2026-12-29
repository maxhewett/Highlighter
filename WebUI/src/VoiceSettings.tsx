import { useEffect, useRef, useState } from 'react';
import { Play, Square, Trash2 } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { Job, Recording, VoiceLibrary, VoiceSummary } from './api';

const voiceName = (voice: VoiceSummary) => voice.name ?? `Voice ${voice.number}`;
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
const talkTime = (seconds: number) => seconds < 90 ? `${Math.round(seconds)} sec` : `${Math.round(seconds / 60)} min`;

export function VoiceSettings({recordings, jobs, refresh}: {recordings: Recording[]; jobs: Job[]; refresh: () => Promise<void>}) {
  const [library, setLibrary] = useState<VoiceLibrary>();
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
      <h2 id="people-heading">Voices found{library.voices.length > 0 && ` · ${library.voices.length}`}</h2>
      {library.voices.length === 0 ? <p>No voices yet.</p> : <>
        <p>Play a few samples, then add a name. The game’s announcers get their own voices, and you can name those too.</p>
        <ul className="voice-list">{library.voices.map(voice => <VoiceRow key={voice.id + (voice.name ?? '')} voice={voice} busy={busy} playing={playing}
          others={library.voices.filter(other => other.id !== voice.id)} play={index => void play(voice, index)}
          rename={name => change(name ? `Saved as ${name}.` : 'Name removed.', () => request<VoiceLibrary>(`voices/${voice.id}`, 'PATCH', {name}))}
          combine={other => change(`Combined with ${voiceName(other)}.`,
            () => request<VoiceLibrary>(`voices/${voice.id}/combine`, 'POST', {into: other.id}))}
          remove={() => change(`${voiceName(voice)} was deleted.`, () => request<VoiceLibrary>(`voices/${voice.id}`, 'DELETE'))}/>)}</ul>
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
        voices={library.voices.filter(voice => voice.appearances.some(item => item.recordingID === recording.id))}
        disabled={busy || !library.enabled || active > 0} check={expectedVoices => void check({recordingID: recording.id, expectedVoices})}/>)}</ul>
    </section>}
  </>;
}

function VoiceRow({voice, others, busy, playing, play, rename, combine, remove}: {
  voice: VoiceSummary; others: VoiceSummary[]; busy: boolean; playing?: string; play: (index: number) => void;
  rename: (name: string) => Promise<boolean>; combine: (other: VoiceSummary) => Promise<boolean>; remove: () => Promise<boolean>;
}) {
  const [name, setName] = useState(voice.name ?? '');
  const label = voiceName(voice);
  const seconds = voice.appearances.reduce((total, item) => total + item.seconds, 0);
  return <li>
    <div><strong>{label}</strong>
      <small>{voice.appearances.length ? `${plural(voice.appearances.length, 'recording')} · ${talkTime(seconds)} of speech` : 'Not in any checked recording'}</small></div>
    <div className="voice-samples">{Array.from({length: voice.samples}, (_, index) => {
      const active = playing === `${voice.id}-${index}`;
      return <button type="button" key={index} className="secondary-button" aria-label={`${active ? 'Stop' : 'Play'} sample ${index + 1} of ${label}`}
        onClick={() => play(index)}>{active ? <Square size={14} aria-hidden="true"/> : <Play size={14} aria-hidden="true"/>} {index + 1}</button>;
    })}</div>
    <form onSubmit={event => { event.preventDefault(); void rename(name.trim()); }}>
      <input aria-label={`Name for ${label}`} placeholder="Name" maxLength={40} value={name} onChange={event => setName(event.target.value)}/>
      <button className="secondary-button" disabled={busy || name.trim() === (voice.name ?? '')}>Save</button>
    </form>
    <div className="voice-actions">
      {others.length > 0 && <select aria-label={`Combine ${label} with another voice`} value="" disabled={busy} onChange={event => {
        const other = others.find(item => item.id === event.target.value);
        if (other && confirm(`Combine ${label} with ${voiceName(other)}? They become one voice, and this cannot be undone.`)) void combine(other);
      }}><option value="">Same person as…</option>{others.map(other => <option key={other.id} value={other.id}>{voiceName(other)}</option>)}</select>}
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
