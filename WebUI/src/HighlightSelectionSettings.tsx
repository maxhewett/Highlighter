import { useEffect, useState } from 'react';
import { cueNames, request } from './api';
import type { HighlightEvent, HighlightSelection } from './api';

const eventTypes: HighlightEvent[] = [
  'elimination', 'assist', 'teamWipe', 'cashoutComplete', 'cashoutSteal', 'stealStopped', 'revive', 'laughter', 'frustration',
];

export function HighlightSelectionSettings() {
  const [draft, setDraft] = useState<{minimumEvents: string; windowSeconds: string; events: HighlightEvent[]; includeRoutineCashouts: boolean; voiceReactions: boolean; dialogueLeadIn: boolean}>();
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{message: string; error?: boolean}>();
  const apply = ({minimumEvents, windowSeconds, events, includeRoutineCashouts, voiceReactions, dialogueLeadIn}: HighlightSelection) => {
    if (!Array.isArray(events)) throw new Error('Highlight settings are missing the event list.');
    setDraft({minimumEvents: String(minimumEvents), windowSeconds: String(windowSeconds), events, includeRoutineCashouts: includeRoutineCashouts ?? false, voiceReactions: voiceReactions ?? true, dialogueLeadIn: dialogueLeadIn ?? true});
  };

  useEffect(() => {
    const abort = new AbortController();
    request<HighlightSelection>('settings/highlights', 'GET', undefined, abort.signal)
      .then(apply)
      .catch(reason => { if (!abort.signal.aborted) setFeedback({message: String(reason), error: true}); });
    return () => abort.abort();
  }, []);

  async function save(input: HighlightSelection) {
    setBusy(true);
    setFeedback(undefined);
    try {
      apply(await request<HighlightSelection>('settings/highlights', 'PUT', input));
      setFeedback({message: 'Saved for new builds and re-edits.'});
    } catch (reason) {
      setFeedback({message: String(reason), error: true});
    } finally {
      setBusy(false);
    }
  }

  return <section className="settings-panel" aria-labelledby="highlight-selection">
    <h2 id="highlight-selection">Highlight selection</h2>
    <p>Set the threshold for nearby eliminations and mixed combat plays. Same-life streaks can qualify across longer gaps. Assist bursts need at least three assists, and verified low-health eliminations and cashout defenses can qualify on their own.</p>
    {!draft && !feedback && <p role="status">Loading highlight settings…</p>}
    {draft && <form className="clip-destination-form highlight-selection-form" onSubmit={event => {
      event.preventDefault();
      void save({...draft, minimumEvents: Number(draft.minimumEvents), windowSeconds: Number(draft.windowSeconds)});
    }}>
      <div className="highlight-thresholds">
        <label>Minimum events<input type="number" min={1} max={8} step={1} required value={draft.minimumEvents}
          onChange={event => { setFeedback(undefined); setDraft({...draft, minimumEvents: event.target.value}); }}/></label>
        <label>Within (seconds)<input type="number" min={1} max={30} step="any" required value={draft.windowSeconds}
          onChange={event => { setFeedback(undefined); setDraft({...draft, windowSeconds: event.target.value}); }}/></label>
      </div>
      <fieldset><legend>Event types</legend>
        {eventTypes.map(kind => <label className="highlight-event-option" key={kind}><input type="checkbox"
          checked={draft.events.includes(kind)} onChange={event => {
            setFeedback(undefined);
            setDraft({...draft, events: event.target.checked ? [...draft.events, kind] : draft.events.filter(item => item !== kind)});
          }}/>{cueNames[kind]}</label>)}
      </fieldset>
      {draft.events.includes('laughter') && <p>Laughter is experimental. It listens to the first audio track, so voice chat has to be recorded there. A laugh extends the play before it, or makes its own clip with the lead-up. The game or a stream can also set it off.</p>}
      {draft.events.includes('frustration') && <p>Frustration is experimental and needs macOS 26 or later on the Mac that scans the recording. It transcribes the first audio track on that Mac and looks for complaints and regret. Swearing alone does not count, and the words are not saved.</p>}
      {draft.events.includes('cashoutComplete') && <label className="highlight-event-option">
        <input type="checkbox" checked={draft.includeRoutineCashouts} onChange={event => {
          setFeedback(undefined);
          setDraft({...draft, includeRoutineCashouts: event.target.checked});
        }}/>Include routine cashout payouts
      </label>}
      <label className="highlight-event-option">
        <input type="checkbox" checked={draft.voiceReactions} onChange={event => {
          setFeedback(undefined);
          setDraft({...draft, voiceReactions: event.target.checked});
        }}/>Voice reactions
      </label>
      <p>Look for laughter and raised voices in the recording’s audio. These moments can make a clip on their own. Game dialogue can also trigger a reaction.</p>
      {draft.voiceReactions && <>
        <label className="highlight-event-option">
          <input type="checkbox" checked={draft.dialogueLeadIn} onChange={event => {
            setFeedback(undefined);
            setDraft({...draft, dialogueLeadIn: event.target.checked});
          }}/>Include the conversation around laughter
        </label>
        <p>Uses installed English speech recognition on macOS 26 or later. Highlighter saves the timing and a general topic. The dialogue stays in the original audio.</p>
      </>}
      {!draft.voiceReactions && draft.events.length === 0 && <p>Select at least one event type.</p>}
      <div><button className="primary-button" type="submit" disabled={busy || (!draft.voiceReactions && draft.events.length === 0)}>Save highlight settings</button></div>
    </form>}
    {feedback && <p role={feedback.error ? 'alert' : 'status'} className={feedback.error ? 'media-error' : undefined}>{feedback.message}</p>}
  </section>;
}
