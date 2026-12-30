import { useEffect, useRef, useState } from 'react';
import { ArrowDownToLine, Check, ChevronRight, CircleAlert, Cpu, Film, Flag, LoaderCircle, Target, Sparkles, Send } from 'lucide-react';
import { CoachIcon } from './CoachIcon';
import { recordingTitle, request, thumbURL } from './api';
import type { Job, Recording, DetectedLoadout } from './api';
import { VideoPlayer } from './VideoPlayer';
import './coach.css';

type Chapter = {time:number; kind:'death'|'positive'|'objective'|'overview'; evidence:string[]; reviewedFrames:number[]; observation:string; recommendation:string; uncertainty:string};
type Review = {jobID:string; recordingID:string; analysisID:string; player:string; title:string; recordedAt:string; createdAt:string; duration:number; mode?:string; loadouts:DetectedLoadout[]; observedEliminations:number; observedAssists:number; observedDeathCards:number; chapters:Chapter[]; summary:string; strengths:string[]; priorities:string[]; practice:string[]; previousReviews:number; model:string; sampleRange?:{start:number;end:number}; previewAvailable?:boolean; evidenceMode?:'visualSamples'|'hudText'};
type ExternalReview = {jobID:string; reviewIDs:string[]; model?:string; createdAt:string; inputTokens:number; outputTokens:number; cachedInputTokens?:number; response:string; sampleAssessment?:{observation:string;recommendation:string;uncertainty:string}; previewAvailable?:boolean};
type MatchNote = {recordingID:string; text:string; updatedAt:string};
type CoachingVideo = {jobID:string; reviewID:string; recordingID:string; title:string; voice:string; model:string; artifact:{duration:number; width:number; height:number}; chapterStarts:number[]; chapters:{title:string; sourceRange:{start:number;end:number}; narration:string}[]};
export type CoachingStatus = {available:boolean; reason?:string; analyzedRecordings:string[]; reviews:Review[]; externalReviews:ExternalReview[]; externalAvailable?:boolean; videos?:CoachingVideo[]; notes?:MatchNote[]};
type Estimate = {quoteID:string; expiresAt:string; model?:string; reviewIDs:string[]; estimatedInputTokens:number; estimatedOutputTokens:number; cliAvailable:boolean; usagePercent?:number; visualFrameCount?:number; sampleRange?:{start:number;end:number}; recordingID?:string; notesIncluded?:number; renderVideo?:boolean};
const chapterLabels: Record<Chapter['kind'], string> = {death:'Death review',positive:'Combat review',objective:'Objective review',overview:'Game sense'};
function clock(seconds:number) { return `${Math.floor(seconds/60)}:${String(Math.floor(seconds%60)).padStart(2,'0')}`; }
function day(value:string) { const d = new Date(value); return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`; }
function link(review:Review, time:number) { return `#library?recording=${review.recordingID}&at=${Math.max(0, Math.floor(time-7))}`; }
function download(review:Review) {
  const lines = [`# ${review.title}`, `Player: ${review.player} · ${new Date(review.recordedAt).toLocaleString()}`, review.model, '', review.summary,
    `Detected HUD cues: ${review.observedEliminations} eliminations, ${review.observedAssists} assists, ${review.observedDeathCards} death-card groups.`,
    review.evidenceMode==='hudText'?'Saved HUD evidence only; visual actions and audio are unverified.':'Full saved HUD scan plus sampled still frames. Audio, continuous aim and exact causation are unverified.', '', '## Strengths', ...review.strengths.map(x=>`- ${x}`),
    '## Priorities', ...review.priorities.map(x=>`- ${x}`), '## Practice', ...review.practice.map(x=>`- ${x}`), '## Chapters',
    ...review.chapters.flatMap(c=>[`### ${clock(c.time)} — ${chapterLabels[c.kind]}`, `Source: ${location.origin}/${link(review,c.time)}`, c.observation, `Practice: ${c.recommendation}`, `Uncertainty: ${c.uncertainty}`, ...c.evidence.map(e=>`- ${e}`), `Sampled frames: ${c.reviewedFrames.map(clock).join(', ')}`, ''])];
  const url=URL.createObjectURL(new Blob([lines.join('\n')],{type:'text/markdown;charset=utf-8'}));
  const a=document.createElement('a'); a.href=url; a.download=`coaching-${day(review.recordedAt)}-${review.recordingID.slice(0,8)}.md`; a.click(); setTimeout(()=>URL.revokeObjectURL(url),1000);
}

export function Coach({recordings,jobs,canManage,refresh,linkedReviewID}: {recordings:Recording[]; jobs:Job[]; canManage:boolean; refresh:()=>Promise<void>; linkedReviewID?:string}) {
  const [status,setStatus]=useState<CoachingStatus>();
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
  const [engine,setEngine]=useState<'apple'|'codex'>(()=>localStorage.getItem('coach-engine')==='codex'?'codex':'apple');
  const [produceVideo,setProduceVideo]=useState(()=>localStorage.getItem('coach-output')!=='review');
  const [note,setNote]=useState('');
  const [noteBusy,setNoteBusy]=useState(false);
  const [confirmPostID,setConfirmPostID]=useState('');
  const videoRef=useRef<HTMLVideoElement>(null);
  const quoteRef=useRef<HTMLDivElement>(null);
  const coachJobs=jobs.filter(j=>['coachingReview','coachingExternal','coachingVideo'].includes(j.type));
  useEffect(()=>{if(linkedReviewID)setReviewID(linkedReviewID)},[linkedReviewID]);
  const completedKey=coachJobs.filter(j=>j.state==='completed').map(j=>j.id).join(',');
  useEffect(()=>{
    if(!canManage)return;
    const abort=new AbortController();
    request<CoachingStatus>('coach','GET',undefined,abort.signal).then(setStatus).catch(e=>{if(!abort.signal.aborted)setError(String(e));});
    return()=>abort.abort();
  },[canManage,completedKey,recordings.length,jobs.filter(j=>j.type==='highlightReel'&&j.state==='completed').length]);
  const available = recordings.filter(r=>status?.analyzedRecordings.includes(r.id)&&(!range.from||day(r.recordedAt)>=range.from)&&(!range.to||day(r.recordedAt)<=range.to));
  const review=status?.reviews.find(r=>r.jobID===reviewID)??status?.reviews[0];
  const comparison=status?.externalReviews?.find(r=>r.previewAvailable&&review&&r.reviewIDs.includes(review.jobID));
  const latestReviewByRecording = new Map<string,Review>();
  status?.reviews.forEach(r=>{if(!r.sampleRange&&!latestReviewByRecording.has(r.recordingID))latestReviewByRecording.set(r.recordingID,r);});
  const validSelection=selected.filter(id=>available.some(r=>r.id===id));
  const reviewSelection=validSelection.map(id=>status?.reviews.find(r=>r.recordingID===id&&r.evidenceMode!=='hudText'&&!r.sampleRange)?.jobID).filter((id):id is string=>!!id);
  const active=coachJobs.filter(j=>j.state==='queued'||j.state==='running');
  const recentFailures=coachJobs.filter(job=>{
    if(job.state!=='failed')return false;
    const target=job.coachingReviewID??job.recordingID??job.id;
    const latest=coachJobs.find(other=>other.type===job.type&&(other.coachingReviewID??other.recordingID??other.id)===target);
    return latest?.id===job.id;
  }).slice(0,3);
  const video=status?.videos?.find(v=>v.reviewID===review?.jobID);
  const videoJob=coachJobs.find(j=>j.type==='coachingVideo'&&j.coachingReviewID===review?.jobID);
  const savedNote=status?.notes?.find(n=>n.recordingID===review?.recordingID);
  useEffect(()=>{setNote(savedNote?.text??'')},[review?.recordingID,savedNote?.updatedAt]);
  useEffect(()=>{if(estimate)quoteRef.current?.scrollIntoView({block:'nearest',behavior:'smooth'})},[estimate?.quoteID]);
  function chooseEngine(value:'apple'|'codex') {
    setEngine(value);localStorage.setItem('coach-engine',value);setEstimate(undefined);
    if(value==='codex')setSelected(old=>old.slice(0,1));
  }
  function chooseOutput(value:boolean) {setProduceVideo(value);localStorage.setItem('coach-output',value?'video':'review');setEstimate(undefined);}
  async function run(regenerate=false) {
    const recordingIDs=regenerate&&review?[review.recordingID]:validSelection;
    if(!recordingIDs.length)return;
    setBusy(true);setError('');setNotice('');setEstimate(undefined);
    try {
      if(engine==='codex'){
        if(recordingIDs.length!==1)throw Error('Choose one recording for a Codex coaching review.');
        setEstimate(await request<Estimate>('coach/recording-estimate','POST',{recordingID:recordingIDs[0],model:model.trim()||undefined,renderVideo:produceVideo}));
      }else{
        const queued=await request<Job[]>('coach/reviews','POST',{recordingIDs,regenerate,renderVideo:produceVideo});
        setNotice(produceVideo?'Review and narrated video requested. Follow the analysis and video jobs in Activity.':`${queued.length} ${queued.length===1?'review':'reviews'} requested.`);await refresh();
      }
    }
    catch(e){setError(String(e));}finally{setBusy(false);}
  }
  async function reviewClip() {
    const start=Number(clipStart),end=Number(clipEnd);
    if(validSelection.length!==1||!Number.isFinite(start)||!Number.isFinite(end)||start<0||end-start<2||end-start>20){setError('Choose one recording and a 2–20 second clip.');return;}
    setBusy(true);setError('');setNotice('');
    try{await request<Job>('coach/samples','POST',{recordingID:validSelection[0],range:{start,end},frameTimes:[0.15,0.50,0.85].map(f=>start+(end-start)*f)});setNotice('Local clip review and preview queued.');await refresh();}catch(e){setError(String(e));}finally{setBusy(false);}
  }
  async function quote(visual=false) {
    const reviewIDs=visual&&review?[review.jobID]:reviewSelection.length?reviewSelection:review&&review.evidenceMode!=='hudText'?[review.jobID]:[];
    if(!reviewIDs.length)return;
    setEstimateBusy(true);setError('');setEstimate(undefined);
    try{setEstimate(await request<Estimate>('coach/estimate','POST',{reviewIDs,model:model.trim()||undefined,visual}));}catch(e){setError(String(e));}finally{setEstimateBusy(false);}
  }
  async function respondToQuote(approve:boolean) {
    if(!estimate)return;
    setEstimateBusy(true);setError('');
    try {
      if(approve){await request<Job>(`coach/estimate/${estimate.quoteID}/approve`,'POST',{confirm:true});setNotice(estimate.renderVideo?'Approved Codex review queued. The narrated video follows locally.':'Approved Codex review queued.');await refresh();}
      else await request(`coach/estimate/${estimate.quoteID}`,'DELETE');
      setEstimate(undefined);
    }catch(e){setError(String(e));}finally{setEstimateBusy(false);}
  }
  async function renderVideo(regenerate=false) {
    if(!review)return;
    setBusy(true);setError('');setNotice('');
    try{await request<Job>('coach/videos','POST',{reviewID:review.jobID,confirm:true,regenerate});setNotice('Narrated coaching video queued.');await refresh();}catch(e){setError(String(e));}finally{setBusy(false);}
  }
  async function saveNote() {
    if(!review)return;
    setNoteBusy(true);setError('');
    try{const saved=await request<MatchNote>(`coach/notes/${review.recordingID}`,'PUT',{text:note});setStatus(old=>old?{...old,notes:[...(old.notes??[]).filter(n=>n.recordingID!==saved.recordingID),saved]}:old);setNotice('Match notes saved.');}catch(e){setError(String(e));}finally{setNoteBusy(false);}
  }
  async function postVideo(id:string) {
    setBusy(true);setError('');
    try{await request(`coach/videos/${id}/post`,'POST',{confirm:true});setNotice('Discord video delivery queued. Check Publishing for progress.');setConfirmPostID('');await refresh();}catch(e){setError(String(e));}finally{setBusy(false);}
  }
  if(!canManage)return <p className="media-error">Use a full-access Highlighter session to view and create coaching reviews.</p>;
  return <div className="coach-page">
    <header className="coach-hero"><div><div className="coach-eyebrow"><CoachIcon size={19}/> Highlighter coaching</div><h2>Review room</h2><p>Review decisions, watch narrated breakdowns and track your practice priorities across matches.</p></div><span className={`coach-status ${status?.available||status?.externalAvailable?'ready':''}`}>{status?.available||status?.externalAvailable?<Check size={15}/>:<CircleAlert size={15}/>} {status?.available&&status?.externalAvailable?'Apple & Codex ready':status?.available?'Apple ready':status?.externalAvailable?'Codex ready':status?'Models unavailable':'Checking models'}</span></header>
    {error&&<p className="media-error" role="alert">{error}</p>}
    {notice&&<p role="status">{notice}</p>}
    <div className="coach-layout">
      <aside className="coach-sidebar">
        <section className="coach-panel"><div className="coach-heading"><h3>New review</h3><span>{available.length} available</span></div>
          <div className="coach-choice-label">Analysis engine</div>
          <div className="coach-choices" role="group" aria-label="Analysis engine"><button type="button" className={engine==='apple'?'selected':''} aria-pressed={engine==='apple'} onClick={()=>chooseEngine('apple')}><Cpu size={17}/><span>Apple<small>Local visual review</small></span></button><button type="button" className={engine==='codex'?'selected':''} aria-pressed={engine==='codex'} onClick={()=>chooseEngine('codex')}><Sparkles size={17}/><span>Codex<small>Approved text review</small></span></button></div>
          {engine==='apple'&&status?.reason&&<small className="coach-muted">{status.reason}</small>}
          {engine==='codex'&&<label className="coach-model">Model (optional)<input value={model} maxLength={80} disabled={busy||estimateBusy} placeholder="Use Codex default" onChange={e=>setModel(e.target.value)}/></label>}
          <div className="coach-choice-label">Output</div>
          <div className="coach-choices" role="group" aria-label="Coaching output"><button type="button" className={produceVideo?'selected':''} aria-pressed={produceVideo} onClick={()=>chooseOutput(true)}><Film size={17}/><span>Review + video<small>Local narration</small></span></button><button type="button" className={!produceVideo?'selected':''} aria-pressed={!produceVideo} onClick={()=>chooseOutput(false)}><Flag size={17}/><span>Review only<small>Written report</small></span></button></div>
          <div className="coach-dates"><label>From<input type="date" value={range.from} onChange={e=>{setRange({...range,from:e.target.value});setSelected([]);}}/></label><label>To<input type="date" value={range.to} onChange={e=>{setRange({...range,to:e.target.value});setSelected([]);}}/></label></div>
          <div className="coach-actions">{engine==='apple'?<button className="text-button" type="button" onClick={()=>setSelected(available.slice(0,20).map(r=>r.id))}>Select all ({Math.min(20,available.length)})</button>:<small className="coach-muted">Choose one recording</small>}<button className="text-button" type="button" onClick={()=>setSelected([])}>Clear</button></div>
          <div className="coach-recordings">{available.map(r=><label key={r.id} className="coach-recording"><input type={engine==='codex'?'radio':'checkbox'} name={engine==='codex'?'codex-recording':undefined} checked={selected.includes(r.id)} disabled={busy||estimateBusy||(!selected.includes(r.id)&&selected.length>=20)} onChange={e=>setSelected(old=>e.target.checked?(engine==='codex'?[r.id]:[...old,r.id]):old.filter(id=>id!==r.id))}/><img src={thumbURL(r.id)} alt="" loading="lazy"/><span><strong>{recordingTitle(r)}</strong><small>{new Date(r.recordedAt).toLocaleDateString()} · {latestReviewByRecording.has(r.id)?'Reviewed':r.metadata?clock(r.metadata.duration):'Ready'}</small></span></label>)}</div>
          {status&&!available.length&&<p>No recordings with completed full HUD scans in this range.</p>}
          <button className="primary-button coach-full" disabled={!validSelection.length||busy||estimateBusy||!!estimate||(engine==='apple'?!status?.available:!status?.externalAvailable)} onClick={()=>void run()}>{engine==='codex'?<Sparkles size={17}/>:produceVideo?<Film size={17}/>:<CoachIcon size={17}/>} {engine==='codex'?'Estimate Codex usage':produceVideo?'Review & build video':'Start review'}</button>
          <small className="coach-muted">{engine==='codex'?'Codex uses approved first-person HUD text and saved coaching context.':'Apple reviews verified first-person gameplay locally from HUD cues and stills.'} {produceVideo&&'A local narrated MP4 is produced after the review. The Kokoro voice pack may download once.'}</small>
          {estimate&&<div ref={quoteRef} className="coach-quote"><strong>Approx. {estimate.estimatedInputTokens.toLocaleString()} input + {estimate.estimatedOutputTokens.toLocaleString()} output tokens</strong><p>{estimate.model||'Codex default model'} · {estimate.renderVideo?'Review + video':'Review'}</p><p>{estimate.visualFrameCount?`Approval sends ${estimate.visualFrameCount} disclosed stills and HUD evidence.`:estimate.recordingID?`Approval sends saved HUD text${estimate.notesIncluded?` and ${estimate.notesIncluded} saved match notes`:''}, plus applicable review priorities.`:'Approval sends selected saved review text.'} Source video and audio remain local.</p><small>Actual token usage may differ. Subscription percentage is unavailable.</small>{!estimate.cliAvailable&&<p>Codex CLI is unavailable on this Mac.</p>}<div className="coach-actions"><button className="primary-button" disabled={estimateBusy||!estimate.cliAvailable||new Date(estimate.expiresAt)<new Date()} onClick={()=>void respondToQuote(true)}>Approve & start</button><button className="secondary-button" disabled={estimateBusy} onClick={()=>void respondToQuote(false)}>Decline</button></div></div>}
          <details className="coach-clip-select"><summary>Compare a short clip</summary><p>Select one recording and a 2–20 second range. Highlighter saves three identical stills for comparison.</p><div className="coach-dates"><label>Start (seconds)<input type="number" min={0} step={0.1} value={clipStart} onChange={e=>setClipStart(e.target.value)}/></label><label>End (seconds)<input type="number" min={0} step={0.1} value={clipEnd} onChange={e=>setClipEnd(e.target.value)}/></label></div><button className="secondary-button coach-full" disabled={validSelection.length!==1||busy||!status?.available} onClick={()=>void reviewClip()}>Review clip locally</button></details>
        </section>
        {!!active.length&&<section className="coach-panel"><div className="coach-heading"><h3>In progress</h3><LoaderCircle className="spin" size={17}/></div>{active.map(j=><div className="coach-progress" key={j.id}><strong>{j.type==='coachingVideo'?'Narrated video':j.type==='coachingExternal'?'Codex review':recordings.find(r=>r.id===j.recordingID)?.title??'Recording'}</strong><small>{j.state==='queued'?'Queued':`${Math.round(j.progress*100)}%`}</small><progress max={1} value={j.progress}/></div>)}<a href="#activity">Open Activity <ChevronRight size={14}/></a></section>}
        {!!recentFailures.length&&<section className="coach-panel"><div className="coach-heading"><h3>Needs attention</h3><CircleAlert size={17}/></div>{recentFailures.map(j=><div className="coach-progress" key={j.id}><strong>{recordings.find(r=>r.id===j.recordingID)?.title??(j.type==='coachingVideo'?'Narrated video':'Coaching review')}</strong><small>Unfinished</small><p className="coach-failure-message">{j.error||'See Activity for details.'}</p></div>)}<a href="#activity">Open Activity <ChevronRight size={14}/></a></section>}
        <section className="coach-panel"><div className="coach-heading"><h3>Review history</h3><span>{status?.reviews.length??0}</span></div>{status?.reviews.map(r=><button key={r.jobID} type="button" className={`coach-history ${review?.jobID===r.jobID?'selected':''}`} onClick={()=>{setReviewID(r.jobID);}}><span><strong>{r.title}</strong><small>{r.evidenceMode==='hudText'?'Codex':'Apple'} · {new Date(r.recordedAt).toLocaleDateString()} · {r.sampleRange?`Clip ${clock(r.sampleRange.start)}–${clock(r.sampleRange.end)}`:r.player}{status?.videos?.some(v=>v.reviewID===r.jobID)?' · Video':''}</small></span><ChevronRight size={16}/></button>)}</section>
      </aside>
      <section className="coach-results" aria-label="Coaching reports">
        {review?<>
          <section className="coach-panel coach-video-panel"><div className="coach-heading"><div><div className="coach-eyebrow"><Film size={14}/> Coaching video</div><h3>{video?'Ready to watch':videoJob&&['queued','running'].includes(videoJob.state)?'Producing narration':'Narrated breakdown'}</h3></div>{video&&<span>{clock(video.artifact.duration)} · {video.voice}</span>}</div>
            {video?<><VideoPlayer key={video.jobID} src={`/api/v1/coach/videos/${video.jobID}/video`} label={video.title} videoRef={videoRef} playStarts={video.chapterStarts}/><div className="coach-video-actions"><a className="secondary-button" href={`/api/v1/coach/videos/${video.jobID}/video`} download={`${video.title}.mp4`}><ArrowDownToLine size={16}/> MP4</a>{confirmPostID===video.jobID?<><button className="primary-button" disabled={busy} onClick={()=>void postVideo(video.jobID)}>Confirm Discord post</button><button className="secondary-button" onClick={()=>setConfirmPostID('')}>Cancel</button></>:<button className="primary-button" disabled={busy} onClick={()=>setConfirmPostID(video.jobID)}><Send size={16}/> Post video</button>}<button className="secondary-button" disabled={busy} onClick={()=>void renderVideo(true)}>Rebuild</button></div><details className="coach-extended"><summary>Chapters & narration</summary><div className="coach-video-chapters">{video.chapters.map((chapter,i)=><button type="button" key={i} onClick={()=>{if(videoRef.current){videoRef.current.currentTime=video.chapterStarts[i];void videoRef.current.play().catch(()=>{})}}}><strong>{clock(video.chapterStarts[i])} · {chapter.title}</strong><small>{chapter.narration}</small></button>)}</div></details></>:<><p>{videoJob?.state==='failed'?videoJob.error:videoJob&&['queued','running'].includes(videoJob.state)?'Highlighter is building a local voice-over and editing the reviewed gameplay.':'Turn this report into a narrated 1080p coaching video with source gameplay, decision pauses and practice takeaways.'}</p>{videoJob&&['queued','running'].includes(videoJob.state)?<progress max={1} value={videoJob.progress}/>:<button className="primary-button" disabled={busy} onClick={()=>void renderVideo()}><Film size={17}/> Build narrated video</button>}{videoJob?.state==='failed'&&<a className="secondary-button" href="#activity">Open Activity</a>}</>}
          </section>
          <section className="coach-panel coach-summary"><div className="coach-heading"><div><div className="coach-eyebrow">Match breakdown · {new Date(review.recordedAt).toLocaleDateString()}</div><h3>{review.title}</h3><p>{review.player}{review.mode&&` · ${review.mode}`}{review.loadouts.length>0&&` · ${review.loadouts.map(l=>[l.build,l.weapon].filter(Boolean).join(' / ')).join(', ')}`}</p></div><button className="secondary-button" type="button" onClick={()=>download(review)}><ArrowDownToLine size={16}/> Report</button></div>
            <div className="coach-metrics">{[[review.observedEliminations,'Elimination cues'],[review.observedAssists,'Assist cues'],[review.observedDeathCards,'Death-card groups'],review.evidenceMode==='hudText'?[review.chapters.length,'Evidence windows']:[review.chapters.reduce((n,c)=>n+c.reviewedFrames.length,0),'Frames reviewed']].map(([value,label])=><div key={label}><strong>{value}</strong><small>{label}</small></div>)}</div>
            <p className="coach-overview">{review.summary}</p><small className="coach-muted">{review.model} · {review.evidenceMode==='hudText'?'Saved HUD evidence. Visual decisions and audio are unverified.':'Sampled stills and HUD cues. Continuous aim, communications and exact causes are unverified.'} {review.previousReviews>0&&`Compared with ${review.previousReviews} prior reviews.`}</small>
          </section>
          <section className="coach-panel"><div className="coach-heading"><div><div className="coach-eyebrow">Coaching journal</div><h3>Match notes</h3></div><span>{review.previousReviews} prior {review.previousReviews===1?'review':'reviews'} used</span></div><p className="coach-muted">Add decisions, team context, goals or corrections. Future reviews of this identified player use saved notes and prior priorities as coaching context.</p><textarea className="coach-note" aria-label="Match notes" value={note} onChange={e=>setNote(e.target.value)} maxLength={4000} rows={4} placeholder="What happened in this match? What are you working on?"/><button className="secondary-button" disabled={noteBusy||note===(savedNote?.text??'')} onClick={()=>void saveNote()}>{noteBusy?'Saving…':'Save notes'}</button></section>
          {review.previewAvailable&&<section className="coach-panel"><div className="coach-heading"><h3>Clip comparison</h3><span>Same source interval</span></div><div className={`coach-comparison ${comparison?'paired':''}`}><div><h4>Apple on-device</h4><VideoPlayer src={`/api/v1/coach/previews/${review.jobID}/video`} label="Apple on-device coaching preview"/></div>{comparison&&<div><h4>{comparison.model||'Codex'}</h4><VideoPlayer src={`/api/v1/coach/previews/${comparison.jobID}/video`} label="Codex coaching preview"/></div>}</div></section>}
          <section className="coach-practice-grid">{([{name:'Strengths',items:review.strengths,icon:Check,tone:'positive'},{name:'Priorities',items:review.priorities,icon:Target,tone:'priority'},{name:'Practice next',items:review.practice,icon:Flag,tone:'practice'}]).map(({name,items,icon:Icon,tone})=><div className={`coach-panel coach-practice ${tone}`} key={name}><h3><Icon size={19}/>{name}</h3>{items.length?<ol>{items.map((item,i)=><li key={i}>{item}</li>)}</ol>:<p>Insufficient evidence.</p>}</div>)}</section>
          <section className="coach-panel"><div className="coach-heading"><h3>Review the moments</h3><span>{review.chapters.length} chapters</span></div><div className="coach-chapters">{review.chapters.map(c=><article className={`coach-chapter ${c.kind}`} key={c.time}><a className="coach-chapter-time" href={link(review,c.time)}><Film size={19}/><strong>{clock(c.time)}</strong><span>Watch lead-in</span></a><div><div className="coach-eyebrow">{chapterLabels[c.kind]} · AI observation</div><h4>{c.observation}</h4><p>{c.recommendation}</p>{c.uncertainty&&<p className="coach-uncertainty"><CircleAlert size={14}/>{c.uncertainty}</p>}<details><summary>{c.reviewedFrames.length ? "Observed HUD evidence and sampled frames" : "Observed HUD evidence"}</summary><ul>{c.evidence.map((e,i)=><li key={i}>{e}</li>)}</ul>{c.reviewedFrames.length>0&&<small>Reviewed stills {c.reviewedFrames.map(clock).join(' · ')}</small>}</details></div></article>)}</div><button className="secondary-button" disabled={busy||!!estimate||(engine==='apple'?!status?.available:!status?.externalAvailable)} onClick={()=>void run(true)}>Reanalyse this recording</button></section>
          {review.evidenceMode!=='hudText'&&<section className="coach-panel"><h3>Compare or extend</h3><p>Use Codex to revisit the selected Apple reports or compare the saved three-still clip. An offline usage estimate appears in New review before approval.</p>
            <button className="secondary-button" disabled={estimateBusy||!!estimate||!status?.externalAvailable} onClick={()=>void quote(false)}>{estimateBusy?'Estimating…':`Estimate ${reviewSelection.length||1} ${reviewSelection.length===1||!reviewSelection.length?'review':'reviews'}`}</button>
            {review.sampleRange&&<button className="secondary-button" disabled={estimateBusy||!!estimate} onClick={()=>void quote(true)}>Estimate visual comparison</button>}
            {status?.externalReviews?.filter(r=>r.reviewIDs.includes(review.jobID)).map(r=><details className="coach-extended" key={r.jobID}><summary>Extended review · {new Date(r.createdAt).toLocaleDateString()} · {(r.inputTokens+r.outputTokens).toLocaleString()} actual tokens{r.cachedInputTokens!==undefined&&` (${r.cachedInputTokens.toLocaleString()} cached input)`}</summary>{r.previewAvailable&&r.jobID!==comparison?.jobID&&<VideoPlayer src={`/api/v1/coach/previews/${r.jobID}/video`} label="Codex coaching preview"/>}<div>{r.sampleAssessment?`${r.sampleAssessment.observation}\n\n${r.sampleAssessment.recommendation}\n\n${r.sampleAssessment.uncertainty}`:r.response}</div></details>)}
          </section>}
        </>:<section className="coach-panel coach-empty"><Target size={36}/><h3>No coaching reviews yet</h3><p>Choose an analyzed recording, an engine and your output. Your report and narrated video appear here when ready.</p></section>}
      </section>
    </div>
  </div>;
}
