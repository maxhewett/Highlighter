import { useEffect, useRef, useState } from 'react';
import type { FormEvent, PointerEvent } from 'react';
import { ChevronLeft, ChevronRight, Download, LocateFixed, Plus, ScanText, Upload } from 'lucide-react';
import { recordingTitle, request } from './api';
import type { HUDImage, HUDInspection, HUDProfile, HUDProfiles, HUDRegion, Recording } from './api';
import './calibration.css';

const emptyProfile = (): HUDProfile => ({
  id: `finals-hud-${crypto.randomUUID().slice(0, 8)}`,
  version: 1, game: 'the-finals', gameVersion: '', calibrated: false, languages: ['en-US'], regions: [], rules: [],
});
const clamp = (value: number, min: number, max: number) => Math.max(min, Math.min(max, value));
const rounded = (value: number) => Number(value.toFixed(4));
const imageURL = (image: HUDImage) => `data:image/jpeg;base64,${image.jpeg}`;
const message = (reason: unknown) => reason instanceof Error ? reason.message : String(reason);
const fields = ['x', 'y', 'width', 'height'] as const;
type Point = {x: number; y: number};
type Bounds = Omit<HUDRegion, 'id'>;
type Drag = {id: number; start: Point; region?: HUDRegion; mode: 'draw' | 'move' | 'resize'};
function styleFor(box: Bounds) {
  return {left: `${box.x * 100}%`, top: `${box.y * 100}%`, width: `${box.width * 100}%`, height: `${box.height * 100}%`};
}
function pointAt(event: PointerEvent<HTMLDivElement>): Point {
  const box = event.currentTarget.getBoundingClientRect();
  return {x: rounded(clamp((event.clientX - box.left) / box.width, 0, 1)),
    y: rounded(clamp((event.clientY - box.top) / box.height, 0, 1))};
}
function dragBounds(drag: Drag, point: Point): Bounds {
  const {region, start} = drag;
  if (!region) return {x: Math.min(start.x, point.x), y: Math.min(start.y, point.y),
    width: rounded(Math.abs(point.x - start.x)), height: rounded(Math.abs(point.y - start.y))};
  const dx = point.x - start.x, dy = point.y - start.y;
  if (drag.mode === 'move') return {...region, x: clamp(rounded(region.x + dx), 0, 1 - region.width),
    y: clamp(rounded(region.y + dy), 0, 1 - region.height)};
  return {...region, width: clamp(rounded(region.width + dx), Math.min(.005, region.width), 1 - region.x),
    height: clamp(rounded(region.height + dy), Math.min(.005, region.height), 1 - region.y)};
}

export function Calibration({ recordings, location }: {recordings: Recording[]; location: string}) {
  const params = new URLSearchParams(location.split('?')[1]);
  const ready = recordings.filter(recording => recording.state === 'ready' && (recording.metadata?.duration ?? 0) > 0);
  const [recordingID, setRecordingID] = useState(params.get('recording') ?? '');
  const startTime = Number(params.get('time')) || 0;
  const recording = ready.find(item => item.id === recordingID) ?? ready[0];

  return <div className="hud-calibration">
    {recording ? <FrameBench recording={recording} startTime={startTime} recordings={ready}
      onSource={setRecordingID}/>
      : <div className="empty"><ScanText size={30}/><h3>No recordings ready for calibration</h3>
          <p>Import a recording from a watched folder to inspect its HUD.</p>
          <a className="secondary-button" href="#folders">Watch folders</a></div>}
  </div>;
}

function FrameBench({ recording, startTime, recordings, onSource }: {
  recording: Recording; startTime: number; recordings: Recording[]; onSource: (id: string) => void;
}) {
  const metadata = recording.metadata!;
  const frameStep = metadata.frameRate > 0 ? 1 / metadata.frameRate : 1 / 30;
  const maxTime = Math.max(0, metadata.duration - frameStep);
  const [time, setTime] = useState(() => clamp(startTime, 0, maxTime));
  const [timeText, setTimeText] = useState(() => time.toFixed(3));
  const [profiles, setProfiles] = useState<HUDProfiles>();
  const [profile, setProfile] = useState(emptyProfile);
  const [selected, setSelected] = useState('');
  const [profileStatus, setProfileStatus] = useState('');
  const [profileError, setProfileError] = useState('');
  const [profileBusy, setProfileBusy] = useState(false);
  const [reloadProfiles, setReloadProfiles] = useState(0);
  const [frame, setFrame] = useState<{key: string; result: HUDInspection}>();
  const [frameError, setFrameError] = useState('');
  const [retryFrame, setRetryFrame] = useState(0);
  const [read, setRead] = useState<{key: string; result: HUDInspection}>();
  const [readError, setReadError] = useState('');
  const [reading, setReading] = useState(false);
  const [luminance, setLuminance] = useState(false);
  const [threshold, setThreshold] = useState(0);
  const [drawing, setDrawing] = useState(false);
  const [outline, setOutline] = useState<Bounds>();
  const [regionError, setRegionError] = useState('');
  const drag = useRef<Drag | null>(null);
  const requests = useRef<Promise<unknown>>(Promise.resolve());
  const fileInput = useRef<HTMLInputElement>(null);
  const region = profile.regions.find(item => item.id === selected);
  const frameKey = JSON.stringify([recording.id, time]);
  const readKey = JSON.stringify([frameKey, region, profile.languages, luminance]);
  const result = read?.key === readKey ? read.result : undefined;
  const lines = result?.lines.filter(line => line.confidence >= threshold) ?? [];
  const inspectPath = `calibration/recordings/${recording.id}/inspect`;
  const frameReady = frame?.key === frameKey;

  useEffect(() => {
    const abort = new AbortController();
    request<HUDProfiles>('calibration/profiles', 'GET', undefined, abort.signal).then(setProfiles)
      .catch(error => { if (!abort.signal.aborted) setProfileError(message(error)); });
    return () => abort.abort();
  }, [reloadProfiles]);

  useEffect(() => {
    let current = true;
    const timer = window.setTimeout(() => {
      requests.current = requests.current.then(async () => {
        if (!current) return;
        try {
          const result = await request<HUDInspection>(inspectPath, 'POST', {time});
          if (current) setFrame({key: frameKey, result});
        } catch (error) {
          if (current) setFrameError(message(error));
        }
      });
    }, 110);
    return () => { current = false; window.clearTimeout(timer); };
  }, [time, inspectPath, retryFrame, frameKey]);

  function seek(next: number) {
    if (!Number.isFinite(next)) { setTimeText(time.toFixed(3)); return; }
    const target = clamp(next, 0, maxTime);
    setTimeText(target.toFixed(3));
    if (target === time) return;
    setFrameError('');
    setReadError('');
    setTime(target);
  }

  function load(next: HUDProfile) {
    setProfile(next); setSelected(next.regions[0]?.id ?? ''); setDrawing(false);
    setProfileStatus(''); setProfileError(''); setRegionError(''); setReadError('');
  }

  function updateRegion(next: HUDRegion, oldID = next.id) {
    setProfile(value => ({...value, regions: value.regions.map(item => item.id === oldID ? next : item)}));
    setSelected(next.id); setRegionError(''); setReadError(''); setProfileStatus('');
  }

  function addRegion(bounds: Bounds) {
    let number = profile.regions.length + 1;
    while (profile.regions.some(item => item.id === `region-${number}`)) number++;
    const next = {id: `region-${number}`, ...bounds};
    setProfile(value => ({...value, regions: [...value.regions, next]}));
    setSelected(next.id); setDrawing(false); setRegionError(''); setProfileStatus('');
  }

  function startDrag(event: PointerEvent<HTMLDivElement>) {
    if (!frameReady || event.button !== 0) return;
    const start = pointAt(event);
    const target = (event.target as HTMLElement).closest<HTMLElement>('[data-hud-region]');
    const hit = profile.regions.find(item => item.id === target?.dataset.hudRegion);
    if (drawing) {
      drag.current = {id: event.pointerId, start, mode: 'draw'};
    } else if (hit) {
      setSelected(hit.id);
      drag.current = {id: event.pointerId, start, region: hit,
        mode: (event.target as HTMLElement).hasAttribute('data-resize') ? 'resize' : 'move'};
    } else return;
    event.currentTarget.setPointerCapture(event.pointerId);
    setOutline(dragBounds(drag.current, start));
  }

  function finishDrag(event: PointerEvent<HTMLDivElement>) {
    const active = drag.current;
    if (active?.id !== event.pointerId) return;
    const bounds = dragBounds(active, pointAt(event));
    drag.current = null; setOutline(undefined);
    if (active.region) updateRegion({...bounds, id: active.region.id});
    else if (bounds.width >= .005 && bounds.height >= .005) addRegion(bounds);
  }

  function applyRegion(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!region) return;
    const data = new FormData(event.currentTarget);
    const id = String(data.get('regionName')).trim();
    const [x, y, width, height] = fields.map(field => Number(data.get(field)) / 100);
    if (!id || profile.regions.some(item => item.id === id && item !== region)) {
      setRegionError('Use a unique name for this region.');
    } else if (x + width > 1 + 1e-9 || y + height > 1 + 1e-9) {
      setRegionError('The region must fit inside the frame.');
    } else {
      updateRegion({id, x, y, width, height}, region.id);
    }
  }

  function readCrop() {
    if (!region || !frameReady || reading) return;
    setReading(true); setReadError(''); setRead(undefined);
    const input = {time, region, languages: profile.languages, luminance};
    requests.current = requests.current.then(async () => {
      try {
        const result = await request<HUDInspection>(inspectPath, 'POST', input);
        setRead({key: readKey, result});
      } catch (error) {
        setReadError(message(error));
      } finally {
        setReading(false);
      }
    });
  }

  async function profileAction(action: 'save' | 'export' | 'import', file?: File) {
    setProfileBusy(true); setProfileStatus(''); setProfileError('');
    try {
      if (file && file.size > 16 * 1024) throw new Error('Use a profile JSON file under 16 KB.');
      const payload = file ? JSON.parse(await file.text()) as unknown : profile;
      const response = await request<HUDProfile>(`calibration/profiles${action === 'save' ? '' : '/validate'}`, 'POST', payload);
      if (action === 'import') {
        load(response); setProfileStatus('Draft imported. Save it to keep it on this server.');
      } else if (action === 'save') {
        setProfiles(current => current && {...current, drafts: [...current.drafts.filter(item => item.id !== response.id), response]
          .sort((a, b) => a.id.localeCompare(b.id))});
        setProfileStatus('Draft saved on this Mac.');
      } else {
        const url = URL.createObjectURL(new Blob([JSON.stringify(response, null, 2) + '\n'], {type: 'application/json'}));
        const link = document.createElement('a'); link.href = url; link.download = response.id + '.json'; link.click();
        window.setTimeout(() => URL.revokeObjectURL(url), 1000);
      }
    } catch (error) {
      setProfileError(message(error));
    } finally {
      setProfileBusy(false);
    }
  }

  return <>
    <section className="hud-panel hud-frame-panel">
      <div className="hud-panel-heading">
        <label className="hud-source">Recording<select value={recording.id}
          onChange={event => {
            onSource(event.target.value);
            seek(0); setFrame(undefined); setFrameError(''); setReadError(''); setDrawing(false);
          }}>
          {recordings.map(item => <option key={item.id} value={item.id}>{recordingTitle(item)}</option>)}
        </select></label>
        <button className="secondary-button" type="button" aria-pressed={drawing}
          disabled={!frameReady || profile.regions.length >= 32} onClick={() => setDrawing(value => !value)}>
          <Plus size={16}/> {drawing ? 'Cancel drawing' : 'Draw region'}
        </button>
      </div>
      {frame ? <div className="hud-frame" data-drawing={drawing} aria-busy={!frameReady}
        onPointerDown={startDrag} onPointerUp={finishDrag}
        onPointerMove={event => { if (drag.current?.id === event.pointerId) setOutline(dragBounds(drag.current, pointAt(event))); }}
        onPointerCancel={() => { drag.current = null; setOutline(undefined); }}>
        <img src={imageURL(frame.result.frame)} width={frame.result.frame.width} height={frame.result.frame.height}
          alt={`Original frame at ${frame.result.time.toFixed(3)} seconds`} draggable={false}/>
        {profile.regions.map(item => <div className="hud-region" key={item.id} data-hud-region={item.id}
          data-selected={item.id === selected} style={styleFor(item)} title={item.id}>
          {item.id === selected && <span className="hud-resize" data-resize="true" aria-hidden="true"/>}
        </div>)}
        {outline && <div className="hud-region hud-outline" style={styleFor(outline)}/>}
      </div> : <div className="hud-frame hud-frame-empty"><LocateFixed size={27}/>{frameError ? 'Frame unavailable' : 'Opening frame…'}</div>}
      <div className="hud-transport">
        <button className="icon-button" type="button" aria-label="Previous frame" onClick={() => seek(time - frameStep)}>
          <ChevronLeft size={19}/></button>
        <button className="icon-button" type="button" aria-label="Next frame" onClick={() => seek(time + frameStep)}>
          <ChevronRight size={19}/></button>
        <input aria-label="Scrub recording" type="range" min={0} max={maxTime} step="any" value={time}
          onChange={event => seek(event.target.valueAsNumber)}/>
        <form onSubmit={event => { event.preventDefault(); seek(Number(timeText)); }}>
          <input aria-label="Time in seconds" type="number" min={0} max={metadata.duration} step="any" value={timeText}
            onChange={event => setTimeText(event.target.value)}
            onBlur={() => { if (timeText !== time.toFixed(3)) seek(Number(timeText)); }}/><span>s</span>
        </form>
      </div>
      {frameError ? <div className="error" role="alert">{frameError}
        <button type="button" onClick={() => { setFrameError(''); setRetryFrame(value => value + 1); }}>Retry frame</button></div>
        : <p className="hud-note" role="status">{drawing ? 'Drag a box around the HUD text you want to read.'
          : frameReady && frame ? `Decoded frame at ${frame.result.time.toFixed(3)} s` : 'Loading frame…'}</p>}
    </section>

    <div className="hud-tools">
      <section className="hud-panel">
        <h2>Regions</h2>
        <label>Selected region<select value={selected} onChange={event => {setSelected(event.target.value); setRegionError(''); setReadError('');}}>
          <option value="">Choose a region</option>{profile.regions.map(item => <option key={item.id} value={item.id}>{item.id}</option>)}
        </select></label>
        {region ? <form key={JSON.stringify(region)} onSubmit={applyRegion}>
          <label>Region name<input name="regionName" defaultValue={region.id} required maxLength={64}/></label>
          <div className="hud-coordinates">{fields.map(field => <label key={field}>{field === 'x' || field === 'y' ? field.toUpperCase() : field[0].toUpperCase() + field.slice(1)} %
            <input name={field} type="number" min={field === 'x' || field === 'y' ? 0 : .01} max={100} step="any"
              required defaultValue={Number((region[field] * 100).toFixed(6))}/>
          </label>)}</div>
          <div className="hud-actions">
            <button className="secondary-button" type="submit">Apply bounds</button>
            <button className="text-button" type="button" onClick={() => {
              setProfile(value => ({...value, regions: value.regions.filter(item => item.id !== region.id)}));
              setSelected(''); setRegionError(''); setProfileStatus('');
            }}>Remove region</button>
          </div>
        </form> : <p className="hud-note">Draw a region on the frame or load the sample HUD regions.</p>}
        {regionError && <p className="error" role="alert">{regionError}</p>}
        {profile.regions.length < 32 && <button className="text-button" type="button"
          onClick={() => addRegion({x: .4, y: .4, width: .2, height: .2})}>Add region by coordinates</button>}
      </section>

      <section className="hud-panel hud-ocr">
        <h2>OCR inspection</h2>
        <div className="hud-actions">
          <button className="primary-button" type="button" disabled={!region || !frameReady || reading}
            onClick={readCrop}><ScanText size={16}/> {reading ? 'Reading crop…' : 'Read crop'}</button>
          <label className="hud-check"><input type="checkbox" checked={luminance}
            onChange={event => {setLuminance(event.target.checked); setReadError('');}}/> Luminance</label>
        </div>
        {readError && <p className="error" role="alert">{readError}</p>}
        {result?.crop ? <>
          <div className="hud-crop">
            <img src={imageURL(result.crop)} width={result.crop.width} height={result.crop.height} alt="Selected HUD crop"/>
            {lines.map((line, index) => <span key={index} className="hud-ocr-box" style={styleFor(line)} title={line.text}/>)}
          </div>
          <label className="hud-threshold">Minimum confidence <output>{Math.round(threshold * 100)}%</output>
            <input aria-label="Minimum confidence" type="range" min={0} max={1} step={.05} value={threshold}
              onChange={event => setThreshold(event.target.valueAsNumber)}/></label>
          {lines.length ? <ul className="hud-lines">{lines.map((line, index) => <li key={index}>
            <span>{line.text}</span><strong>{Math.round(line.confidence * 100)}%</strong>
          </li>)}</ul> : <p className="hud-note">{result.lines.length
            ? 'No text meets this confidence threshold.' : 'Vision found no text in this crop.'}</p>}
        </> : <p className="hud-note">Read a selected region to see its crop, recognized text, and confidence.</p>}
      </section>
    </div>

    <section className="hud-panel hud-profiles">
      <div className="hud-panel-heading"><div><h2>HUD profiles</h2>
        <p className="hud-note">Draft profiles are for single-frame inspection.</p></div>
        <div className="hud-actions">
          <button className="secondary-button" type="button" disabled={profileBusy} onClick={() => load(emptyProfile())}>New draft</button>
          <button className="secondary-button" type="button" disabled={!profiles || profileBusy}
            onClick={() => { if (profiles) load({...profiles.reference, id: emptyProfile().id}); }}>Load sample regions</button>
        </div>
      </div>
      <div className="hud-profile-fields">
        <label>Saved drafts<select value="" disabled={!profiles?.drafts.length || profileBusy} onChange={event => {
          const saved = profiles?.drafts.find(item => item.id === event.target.value); if (saved) load(saved);
        }}><option value="">Open a draft</option>
          {profiles?.drafts.map(item => <option key={item.id} value={item.id}>{item.id}</option>)}
        </select></label>
        <label>Profile ID<input value={profile.id} maxLength={64} onChange={event => {
          setProfile({...profile, id: event.target.value}); setProfileStatus('');
        }}/></label>
        <label>Game version<input value={profile.gameVersion} maxLength={120} onChange={event => {
          setProfile({...profile, gameVersion: event.target.value}); setProfileStatus('');
        }}/></label>
        <label>OCR languages<input defaultValue={profile.languages.join(', ')} key={JSON.stringify(profile.languages)}
          onBlur={event => setProfile(value => ({...value, languages: event.target.value.split(',').map(item => item.trim()).filter(Boolean)}))}/></label>
      </div>
      <div className="hud-actions">
        <button className="primary-button" type="button" disabled={profileBusy} onClick={() => void profileAction('save')}>Save draft</button>
        <button className="secondary-button" type="button" disabled={profileBusy} onClick={() => fileInput.current?.click()}><Upload size={15}/> Import JSON</button>
        <button className="secondary-button" type="button" disabled={profileBusy} onClick={() => void profileAction('export')}><Download size={15}/> Export JSON</button>
        <input type="file" accept=".json,application/json" ref={fileInput} hidden
          onChange={event => { const file = event.target.files?.[0]; event.target.value = ''; if (file) void profileAction('import', file); }}/>
      </div>
      {profileError && <div className="error" role="alert">{profileError}
        {!profiles && <button type="button" onClick={() => {setProfileError(''); setReloadProfiles(value => value + 1);}}>Retry profiles</button>}
      </div>}
      {profileStatus && <p className="hud-note" role="status">{profileStatus}</p>}
    </section>
  </>;
}
