import { useState } from 'react';
import { Trash2, Users } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { Job, Recording, VoiceLibrary, VoiceSummary } from './api';
import { plural, useVoices, VoiceNotice } from './voices';

const voiceName = (voice: VoiceSummary) => voice.ignored ? 'a game announcer' : voice.name ?? 'an unknown voice';

/** Turning voices on and off, checking recordings and deleting. Names are set in Library → People. */
export function VoiceSettings({recordings, jobs, refresh}: {recordings: Recording[]; jobs: Job[]; refresh: () => Promise<void>}) {
  const checks = jobs.filter(job => job.type === 'voiceScan');
  const active = checks.filter(job => job.state === 'queued' || job.state === 'running').length;
  // A failure stops mattering once a later check of the same recording works.
  const failed = checks.filter((job, index) => job.state === 'failed' &&
    checks.findIndex(other => other.recordingID === job.recordingID) === index);
  const voices = useVoices(`${active}-${checks.filter(job => job.state === 'completed').length}`);
  const {library, people, directory, busy, change} = voices;
  const [recordingID, setRecordingID] = useState('');
  const [expected, setExpected] = useState('');
  const [personKey, setPersonKey] = useState('');

  if (!library) return <section className="settings-panel"><h2>Voices</h2>
    {voices.failed ? <p className="media-error" role="alert">{voices.failed}</p> : <p role="status">Loading voices…</p>}</section>;
  const checked = recordings.filter(recording => library.checkedRecordings.includes(recording.id))
    .sort((a, b) => Date.parse(b.recordedAt) - Date.parse(a.recordedAt));
  const heard = library.voices.filter(voice => voice.appearances.some(item => item.recordingID === recordingID));
  const person = people.find(item => item.key === personKey);

  const check = (input: {recordingID?: string; expectedVoices?: number}) => change(async () => {
    await request('voices/scan', 'POST', input);
    await refresh();
  }, () => 'Checking. Voices show up in Library → People when it’s done.');
  function remove() {
    if (!confirm(person ? `Delete ${person.label}’s voice? This cannot be undone. A later recording can find it again as an unknown voice.` :
      'Delete every voice and name? This cannot be undone. Your recordings are not changed.')) return;
    void change(async () => {
      if (!person) return request<VoiceLibrary>('voices', 'DELETE');
      let updated: VoiceLibrary | undefined;
      for (const voice of person.voices) updated = await request<VoiceLibrary>(`voices/${voice.id}`, 'DELETE');
      return updated;
    }, () => person ? `${person.label}’s voice was deleted.` : 'All voices were deleted.').then(done => { if (done) setPersonKey(''); });
  }

  return <>
    <section className="settings-panel" aria-labelledby="voices-heading">
      <h2 id="voices-heading">Voices</h2>
      <label className="daily-check"><input type="checkbox" checked={library.enabled} disabled={busy || (!library.available && !library.enabled)}
        onChange={event => {
          const enabled = event.target.checked;
          void change(() => request<VoiceLibrary>('settings/voices', 'PUT', {enabled}),
            () => enabled ? 'New recordings will be checked for voices.' : 'Voice recognition is off. Your voices are kept.');
        }}/> Recognize voices in recordings</label>
      {library.detail && <p role="status">{library.detail}</p>}
      {!library.enabled && <p>Name your group once, and Highlighter recognizes them in later recordings. It’s experimental and can mix people up. Everything stays on this Mac, but a voiceprint can identify a person, so tell your group first.
        {library.available && !library.modelInstalled && ' The first check downloads an 11 MB voice model from Hugging Face.'}</p>}
      {active > 0 && <p role="status">Checking {plural(active, 'recording')}…</p>}
      {failed.length > 0 && <p className="media-error">{plural(failed.length, 'recording')} could not be checked. <a href="#activity">See Activity</a></p>}
      <div className="voice-setup">
        {(library.enabled || library.voices.length > 0) && <a className="secondary-button" href="#library?view=people"><Users size={15} aria-hidden="true"/> Name your group</a>}
        {library.enabled && active === 0 && library.uncheckedRecordings > 0 && <button type="button" className="secondary-button" disabled={busy} onClick={() => void check({})}>
          Check {plural(Math.min(library.uncheckedRecordings, 50), 'earlier recording')}</button>}
      </div>
    </section>
    {library.enabled && checked.length > 0 && <section className="settings-panel" aria-labelledby="recheck-heading">
      <h2 id="recheck-heading">Two people sound like one?</h2>
      <p>Check a recording again and say how many voices are in it. Count the game’s announcers too.</p>
      <form className="voice-recheck" onSubmit={event => { event.preventDefault(); void check({recordingID, expectedVoices: expected ? Number(expected) : undefined}); }}>
        <select aria-label="Recording" value={recordingID} onChange={event => setRecordingID(event.target.value)}>
          <option value="">Choose a recording</option>{checked.map(recording => <option key={recording.id} value={recording.id}>
            {recordingTitle(recording)}</option>)}</select>
        <input aria-label="Number of voices" type="number" min={1} max={12} step={1} placeholder="Voices" value={expected} onChange={event => setExpected(event.target.value)}/>
        <button className="secondary-button" disabled={busy || active > 0 || !recordingID}>Check again</button>
      </form>
      {recordingID && <p>{heard.length ? `Found so far: ${heard.map(voiceName).join(', ')}` : 'No voices found so far.'}</p>}
    </section>}
    {library.enabled && directory?.members.length === 0 && <section className="settings-panel" aria-labelledby="discord-heading">
      <h2 id="discord-heading">Names from Discord</h2>
      <p>{directory.source === 'swiftBot' ? 'Waiting for SwiftBot to send your server’s members. In SwiftBot’s Highlighter settings, turn on reply sync and Include Discord names and avatars. SwiftBot also has to be up to date.' :
        directory.source === 'parent' ? 'These come from the parent Highlighter, once it is up to date and paired with SwiftBot.' :
        <>Pair SwiftBot in <a href="#publishing">Publishing</a> to pick people from your Discord server.</>}</p></section>}
    <section className="settings-panel" aria-labelledby="about-heading">
      <h2 id="about-heading">About voices</h2>
      <p>Highlighter listens to the first audio track, so voice chat has to be recorded there. It can mix people up. Audio and voiceprints stay on this Mac.</p>
      <p><small>Voice models by pyannote, WeSpeaker and BUT Speech@FIT, converted by Argmax. <a href="/licenses/SpeakerKit.txt">Credits and licenses</a></small></p>
      {library.voices.length > 0 && <form onSubmit={event => { event.preventDefault(); remove(); }}>
        <select aria-label="Voices to delete" value={person ? personKey : ''} onChange={event => setPersonKey(event.target.value)}>
          <option value="">Every voice</option>{people.map(item => <option key={item.key} value={item.key}>{item.label}</option>)}</select>
        <button className="secondary-button" disabled={busy}><Trash2 size={15} aria-hidden="true"/> Delete</button>
      </form>}
    </section>
    <VoiceNotice notice={voices.notice} busy={busy} undo={() => void voices.undo()} dismiss={() => voices.setNotice(undefined)}/>
  </>;
}
