import { useEffect, useState } from 'react';
import { ArrowDownToLine, BrainCircuit, Check, ChevronRight, CircleAlert, Film, Flag, LoaderCircle, Target } from 'lucide-react';
import { recordingTitle, request, thumbURL } from './api';
import type { Job, Recording, DetectedLoadout } from './api';
import { VideoPlayer } from './VideoPlayer';
import './coach.css';

type Chapter = {time:number; kind:'death'|'positive'|'objective'|'overview'; evidence:string[]; reviewedFrames:number[]; observation:string; recommendation:string; uncertainty:string};
type Review = {jobID:string; recordingID:string; analysisID:string; player:string; title:string; recordedAt:string; createdAt:string; duration:number; mode?:string; loadouts:DetectedLoadout[]; observedEliminations:number; observedAssists:number; observedDeathCards:number; chapters:Chapter[]; summary:string; strengths:string[]; priorities:string[]; practice:string[]; previousReviews:number; model:string; sampleRange?:{start:number;end:number}; previewAvailable?:boolean};
type ExternalReview = {jobID:string; reviewIDs:string[]; model?:string; createdAt:string; inputTokens:number; outputTokens:number; cachedInputTokens?:number; response:string; sampleAssessment?:{observation:string;recommendation:string;uncertainty:string}; previewAvailable?:boolean};
type Status = {available:boolean; reason?:string; analyzedRecordings:string[]; reviews:Review[]; externalReviews:ExternalReview[]};
type Estimate = {quoteID:string; expiresAt:string; model?:string; reviewIDs:string[]; estimatedInputTokens:number; estimatedOutputTokens:number; cliAvailable:boolean; usagePercent?:number; visualFrameCount?:number; sampleRange?:{start:number;end:number}};
const chapterLabels: Record<Chapter['kind'], string> = {death:'Death review',positive:'Combat review',objective:'Objective review',overview:'Game sense'};
function clock(seconds:number) { return `${Math.floor(seconds/60)}:${String(Math.floor(seconds%60)).padStart(2,'0')}`; }
function day(value:string) { const d = new Date(value); return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`; }
function link(review:Review, time:number) { return `#library?recording=${review.recordingID}&at=${Math.max(0, Math.floor(time-7))}`; }
function download(review:Review) {
  const lines = [`# ${review.title}`, `Player: ${review.player} · ${new Date(review.recordedAt).toLocaleString()}`, review.model, '', review.summary,
    `Detected HUD cues: ${review.observedEliminations} eliminations, ${review.observedAssists} assists, ${review.observedDeathCards} death-card groups.`,
    'Full saved HUD scan plus sampled still frames. Audio, continuous aim and exact causation are unverified.', '', '## Strengths', ...review.strengths.map(x=>`- ${x}`),
    '## Priorities', ...review.priorities.map(x=>`- ${x}`), '## Practice', ...review.practice.map(x=>`- ${x}`), '## Chapters',
    ...review.chapters.flatMap(c=>[`### ${clock(c.time)} — ${chapterLabels[c.kind]}`, `Source: ${location.origin}/${link(review,c.time)}`, c.observation, `Practice: ${c.recommendation}`, `Uncertainty: ${c.uncertainty}`, ...c.evidence.map(e=>`- ${e}`), `Sampled frames: ${c.reviewedFrames.map(clock).join(', ')}`, ''])];
  const url=URL.createObjectURL(new Blob([lines.join('\n')],{type:'text/markdown;charset=utf-8'}));
  const a=document.createElement('a'); a.href=url; a.download=`coaching-${day(review.recordedAt)}-${review.recordingID.slice(0,8)}.md`; a.click(); setTimeout(()=>URL.revokeObjectURL(url),1000);
}

export function Coach({recordings,jobs,canManage,refresh,linkedReviewID}: {recordings:Recording[]; jobs:Job[]; canManage:boolean; refresh:()=>Promise<void>; linkedReviewID?:string}) {
  const [status,setStatus]=useState<Status>();
  const [selected,setSelected]=useState<string[]>([]);
  const [reviewID,setReviewID]=useState(linkedReviewID??'');
  const [range,setRange]=useState({from:'',to:''});
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const [estimate,setEstimate]=useState<Estimate>();
  const [estimateBusy,setEstimateBusy]=useState(false);
  const [model,setModel]=useState('');
  const [clipStart,setClipStart]=useState('0');
  const [clipEnd,setClipEnd]=useState('12');
  const [notice,setNotice]=useState('');
  const coachJobs=jobs.filter(j=>j.type==='coachingReview'||j.type==='coachingExternal');
  useEffect(()=>{if(linkedReviewID)setReviewID(linkedReviewID)},[linkedReviewID]);
  const completedKey=coachJobs.filter(j=>j.state==='completed').map(j=>j.id).join(',');
  useEffect(()=>{
    if(!canManage)return;
    const abort=new AbortController();
    request<Status>('coach','GET',undefined,abort.signal).then(setStatus).catch(e=>{if(!abort.signal.aborted)setError(String(e));});
    return()=>abort.abort();
  },[canManage,completedKey,recordings.length,jobs.filter(j=>j.type==='highlightReel'&&j.state==='completed').length]);
  const available = recordings.filter(r=>status?.analyzedRecordings.includes(r.id)&&(!range.from||day(r.recordedAt)>=range.from)&&(!range.to||day(r.recordedAt)<=range.to));
  const review=status?.reviews.find(r=>r.jobID===reviewID)??status?.reviews[0];
  const comparison=status?.externalReviews?.find(r=>r.previewAvailable&&review&&r.reviewIDs.includes(review.jobID));
  const latestReviewByRecording = new Map<string,Review>();
  status?.reviews.forEach(r=>{if(!r.sampleRange&&!latestReviewByRecording.has(r.recordingID))latestReviewByRecording.set(r.recordingID,r);});
  const validSelection=selected.filter(id=>available.some(r=>r.id===id));
  const reviewSelection=validSelection.map(id=>latestReviewByRecording.get(id)?.jobID).filter((id):id is string=>!!id);
  const active=coachJobs.filter(j=>j.state==='queued'||j.state==='running');
  async function run(regenerate=false) {
    const recordingIDs=regenerate&&review?[review.recordingID]:validSelection;
    if(!recordingIDs.length)return;
    setBusy(true);setError('');setNotice('');setEstimate(undefined);
    try {const queued=await request<Job[]>('coach/reviews','POST',{recordingIDs,regenerate});setNotice(`${queued.length} ${queued.length===1?'review':'reviews'} requested. Follow progress below or in Activity.`);await refresh();}
    catch(e){setError(String(e));}finally{setBusy(false);}
  }
  async function reviewClip() {
    const start=Number(clipStart),end=Number(clipEnd);
    if(validSelection.length!==1||!Number.isFinite(start)||!Number.isFinite(end)||start<0||end-start<2||end-start>20){setError('Choose one recording and a 2–20 second clip.');return;}
    setBusy(true);setError('');setNotice('');
    try{await request<Job>('coach/samples','POST',{recordingID:validSelection[0],range:{start,end},frameTimes:[0.15,0.50,0.85].map(f=>start+(end-start)*f)});setNotice('Local clip review and preview queued.');await refresh();}catch(e){setError(String(e));}finally{setBusy(false);}
  }
  async function quote(visual=false) {
    const reviewIDs=visual&&review?[review.jobID]:reviewSelection.length?reviewSelection:review?[review.jobID]:[];
    if(!reviewIDs.length)return;
    setEstimateBusy(true);setError('');setEstimate(undefined);
    try{setEstimate(await request<Estimate>('coach/estimate','POST',{reviewIDs,model:model.trim()||undefined,visual}));}catch(e){setError(String(e));}finally{setEstimateBusy(false);}
  }
  async function respondToQuote(approve:boolean) {
    if(!estimate)return;
    setEstimateBusy(true);setError('');
    try {
      if(approve){await request<Job>(`coach/estimate/${estimate.quoteID}/approve`,'POST',{confirm:true});setNotice('Approved extended review queued.');await refresh();}
      else await request(`coach/estimate/${estimate.quoteID}`,'DELETE');
      setEstimate(undefined);
    }catch(e){setError(String(e));}finally{setEstimateBusy(false);}
  }
  if(!canManage)return <p className="media-error">Use a full-access Highlighter session to view and create coaching reviews.</p>;
  return <div className="coach-page">
    <header className="coach-hero"><div><div className="coach-eyebrow"><BrainCircuit size={19}/> On-device coaching</div><h2>Match reviews</h2><p>Review decisions, revisit the evidence and build a focused practice plan from your recorded matches.</p></div><span className={`coach-status ${status?.available?'ready':''}`}>{status?.available?<Check size={15}/>:<CircleAlert size={15}/>} {status?.available?'Apple Intelligence ready':status?'Model unavailable':'Checking model'}</span></header>
    {status?.reason&&<p className="media-error" role="status">{status.reason}</p>}
    {error&&<p className="media-error" role="alert">{error}</p>}
    {notice&&<p role="status">{notice}</p>}
    <div className="coach-layout">
      <aside className="coach-sidebar">
        <section className="coach-panel"><div className="coach-heading"><h3>New review</h3><span>{available.length} available</span></div>
          <div className="coach-dates"><label>From<input type="date" value={range.from} onChange={e=>{setRange({...range,from:e.target.value});setSelected([]);}}/></label><label>To<input type="date" value={range.to} onChange={e=>{setRange({...range,to:e.target.value});setSelected([]);}}/></label></div>
          <div className="coach-actions"><button className="text-button" type="button" onClick={()=>setSelected(available.slice(0,20).map(r=>r.id))}>Select all ({Math.min(20,available.length)})</button><button className="text-button" type="button" onClick={()=>setSelected([])}>Clear</button></div>
          <div className="coach-recordings">{available.map(r=><label key={r.id} className="coach-recording"><input type="checkbox" checked={selected.includes(r.id)} disabled={busy||(!selected.includes(r.id)&&selected.length>=20)} onChange={e=>setSelected(old=>e.target.checked?[...old,r.id]:old.filter(id=>id!==r.id))}/><img src={thumbURL(r.id)} alt="" loading="lazy"/><span><strong>{recordingTitle(r)}</strong><small>{new Date(r.recordedAt).toLocaleDateString()} · {latestReviewByRecording.has(r.id)?'Reviewed':r.metadata?clock(r.metadata.duration):'Ready'}</small></span></label>)}</div>
          {status&&!available.length&&<p>No recordings with completed full HUD scans in this range.</p>}
          <button className="primary-button coach-full" disabled={!validSelection.length||busy||!status?.available} onClick={()=>void run()}><BrainCircuit size={17}/> Review {validSelection.length||''} {validSelection.length===1?'recording':'recordings'}</button>
          <small className="coach-muted">Uses the local Mac. Each review samples key moments from the full HUD scan.</small>
          <details className="coach-clip-select"><summary>Compare a short clip</summary><p>Select one recording and a 2–20 second range. Highlighter saves three identical stills for comparison.</p><div className="coach-dates"><label>Start (seconds)<input type="number" min={0} step={0.1} value={clipStart} onChange={e=>setClipStart(e.target.value)}/></label><label>End (seconds)<input type="number" min={0} step={0.1} value={clipEnd} onChange={e=>setClipEnd(e.target.value)}/></label></div><button className="secondary-button coach-full" disabled={validSelection.length!==1||busy||!status?.available} onClick={()=>void reviewClip()}>Review clip locally</button></details>
        </section>
        {!!active.length&&<section className="coach-panel"><div className="coach-heading"><h3>In progress</h3><LoaderCircle className="spin" size={17}/></div>{active.map(j=><div className="coach-progress" key={j.id}><strong>{j.type==='coachingExternal'?'Extended review':recordings.find(r=>r.id===j.recordingID)?.title??'Recording'}</strong><small>{j.state==='queued'?'Queued':`${Math.round(j.progress*100)}%`}</small><progress max={1} value={j.progress}/></div>)}<a href="#activity">Open Activity <ChevronRight size={14}/></a></section>}
        <section className="coach-panel"><div className="coach-heading"><h3>Review history</h3><span>{status?.reviews.length??0}</span></div>{status?.reviews.map(r=><button key={r.jobID} type="button" className={`coach-history ${review?.jobID===r.jobID?'selected':''}`} onClick={()=>{setReviewID(r.jobID);setEstimate(undefined);}}><span><strong>{r.title}</strong><small>{new Date(r.recordedAt).toLocaleDateString()} · {r.sampleRange?`Clip ${clock(r.sampleRange.start)}–${clock(r.sampleRange.end)}`:r.player}</small></span><ChevronRight size={16}/></button>)}</section>
      </aside>
      <section className="coach-results" aria-label="Coaching reports">
        {review?<>
          <section className="coach-panel coach-summary"><div className="coach-heading"><div><div className="coach-eyebrow">Match breakdown · {new Date(review.recordedAt).toLocaleDateString()}</div><h3>{review.title}</h3><p>{review.player}{review.mode&&` · ${review.mode}`}{review.loadouts.length>0&&` · ${review.loadouts.map(l=>[l.build,l.weapon].filter(Boolean).join(' / ')).join(', ')}`}</p></div><button className="secondary-button" type="button" onClick={()=>download(review)}><ArrowDownToLine size={16}/> Report</button></div>
            <div className="coach-metrics">{[[review.observedEliminations,'Elimination cues'],[review.observedAssists,'Assist cues'],[review.observedDeathCards,'Death-card groups'],[review.chapters.reduce((n,c)=>n+c.reviewedFrames.length,0),'Frames reviewed']].map(([value,label])=><div key={label}><strong>{value}</strong><small>{label}</small></div>)}</div>
            <p className="coach-overview">{review.summary}</p><small className="coach-muted">AI assessment from sampled stills and HUD cues. Death-card groups can include spectator views. Continuous aim, communications and exact causes are unverified. {review.previousReviews>0&&`Compared with ${review.previousReviews} prior reviews.`}</small>
          </section>
          {review.previewAvailable&&<section className="coach-panel"><div className="coach-heading"><h3>Clip comparison</h3><span>Same source interval</span></div><div className={`coach-comparison ${comparison?'paired':''}`}><div><h4>Apple on-device</h4><VideoPlayer src={`/api/v1/coach/previews/${review.jobID}/video`} label="Apple on-device coaching preview"/></div>{comparison&&<div><h4>{comparison.model||'Codex'}</h4><VideoPlayer src={`/api/v1/coach/previews/${comparison.jobID}/video`} label="Codex coaching preview"/></div>}</div></section>}
          <section className="coach-practice-grid">{([{name:'Strengths',items:review.strengths,icon:Check,tone:'positive'},{name:'Priorities',items:review.priorities,icon:Target,tone:'priority'},{name:'Practice next',items:review.practice,icon:Flag,tone:'practice'}]).map(({name,items,icon:Icon,tone})=><div className={`coach-panel coach-practice ${tone}`} key={name}><h3><Icon size={19}/>{name}</h3>{items.length?<ol>{items.map((item,i)=><li key={i}>{item}</li>)}</ol>:<p>Insufficient evidence.</p>}</div>)}</section>
          <section className="coach-panel"><div className="coach-heading"><h3>Review the moments</h3><span>{review.chapters.length} chapters</span></div><div className="coach-chapters">{review.chapters.map(c=><article className={`coach-chapter ${c.kind}`} key={c.time}><a className="coach-chapter-time" href={link(review,c.time)}><Film size={19}/><strong>{clock(c.time)}</strong><span>Watch lead-in</span></a><div><div className="coach-eyebrow">{chapterLabels[c.kind]} · AI observation</div><h4>{c.observation}</h4><p>{c.recommendation}</p>{c.uncertainty&&<p className="coach-uncertainty"><CircleAlert size={14}/>{c.uncertainty}</p>}<details><summary>Observed HUD evidence and sampled frames</summary><ul>{c.evidence.map((e,i)=><li key={i}>{e}</li>)}</ul><small>Reviewed stills {c.reviewedFrames.map(clock).join(' · ')}</small></details></div></article>)}</div><button className="secondary-button" disabled={!status?.available||busy} onClick={()=>void run(true)}>Reanalyse this recording</button></section>
          <section className="coach-panel"><h3>Extended review</h3><p>Prepare an offline token estimate for a deeper Codex or Astra review using the selected local reports. Only text evidence is sent after approval. Gameplay footage and audio stay on the Mac.</p>
            <label className="coach-model">Codex model ID (optional)<input value={model} maxLength={80} disabled={estimateBusy||!!estimate} placeholder="Use Codex default" onChange={e=>setModel(e.target.value)}/></label>
            <button className="secondary-button" disabled={estimateBusy||!!estimate} onClick={()=>void quote(false)}>{estimateBusy?'Estimating…':`Estimate ${reviewSelection.length||1} ${reviewSelection.length===1||!reviewSelection.length?'review':'reviews'}`}</button>
            {review.sampleRange&&<button className="secondary-button" disabled={estimateBusy||!!estimate} onClick={()=>void quote(true)}>Estimate visual comparison</button>}
            {estimate&&<div className="coach-quote"><strong>Approx. {estimate.estimatedInputTokens.toLocaleString()} input + {estimate.estimatedOutputTokens.toLocaleString()} output tokens</strong><p>{estimate.reviewIDs.length} {estimate.reviewIDs.length===1?'review':'reviews'} · {estimate.model||'Codex default model'}</p><p>Calculated locally from the selected evidence and a conservative Codex session allowance. Actual usage may differ. Subscription percentage is unavailable.</p>{!!estimate.visualFrameCount&&<p>Approval sends {estimate.visualFrameCount} saved stills from {clock(estimate.sampleRange?.start??0)}–{clock(estimate.sampleRange?.end??0)} and their HUD evidence to Codex. No source video or audio is sent.</p>}{!estimate.cliAvailable&&<p>Codex CLI is unavailable on this Mac.</p>}<div className="coach-actions"><button className="primary-button" disabled={estimateBusy||!estimate.cliAvailable||new Date(estimate.expiresAt)<new Date()} onClick={()=>void respondToQuote(true)}>Approve extended review</button><button className="secondary-button" disabled={estimateBusy} onClick={()=>void respondToQuote(false)}>Decline</button></div></div>}
            {status?.externalReviews?.filter(r=>r.reviewIDs.includes(review.jobID)).map(r=><details className="coach-extended" key={r.jobID}><summary>Extended review · {new Date(r.createdAt).toLocaleDateString()} · {(r.inputTokens+r.outputTokens).toLocaleString()} actual tokens{r.cachedInputTokens!==undefined&&` (${r.cachedInputTokens.toLocaleString()} cached input)`}</summary>{r.previewAvailable&&r.jobID!==comparison?.jobID&&<VideoPlayer src={`/api/v1/coach/previews/${r.jobID}/video`} label="Codex coaching preview"/>}<div>{r.sampleAssessment?`${r.sampleAssessment.observation}\n\n${r.sampleAssessment.recommendation}\n\n${r.sampleAssessment.uncertainty}`:r.response}</div></details>)}
          </section>
        </>:<section className="coach-panel coach-empty"><Target size={36}/><h3>No coaching reviews yet</h3><p>Choose an analyzed recording to create your first coaching report. You can revisit each suggested chapter before planning a narrated breakdown.</p></section>}
      </section>
    </div>
  </div>;
}
