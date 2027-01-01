// Mirrors SharedModels. Dates are ISO-8601 strings on the wire.
export type RecordingState = 'queued'|'processing'|'ready'|'failed';
export interface Metadata { duration:number; width:number; height:number; frameRate:number; codec:string; bitrate:number; audioTracks:number; playbackCompatible:boolean }
export interface DetectedLoadout { build: 'Light' | 'Medium' | 'Heavy'; weapon?:string }
export interface LoadoutSighting { time:number; player:string; perspective:HUDCue['perspective']; loadout:DetectedLoadout }
export interface Recording { id:string; title:string; filename:string; sourcePath:string; folderID:string; game:string; player:string; fingerprint:string; fileSize:number; importedAt:string; recordedAt:string; state:RecordingState; metadata?:Metadata; thumbnail:boolean; error?:string; favorite:boolean; detectedGameMode?:string; detectedEliminations?:number; usesCustomTitle?:boolean; linkedGameMode?:string; rankedPlayers?:RankedPlayerSnapshot[]; highlightProcessingSkipped?:boolean; loadoutSightings?:LoadoutSighting[] }
export type HighlightRemovalAction = 'delete' | 'skip' | 'reprocess';
export interface Job { id:string; recordingID?:string; type:'mediaImport'|'highlightReel'|'dailyMontage'|'coachingReview'|'coachingExternal'|'coachingVideo'|'voiceScan'; coachingReviewID?:string; coachingVideoRequested?:boolean; state:'queued'|'running'|'completed'|'failed'|'cancelled'; progress:number; createdAt:string; error?:string; retryCount:number; scanRange?:ScanRange; analysisSourceID?:string; reelOutcome?:'exported'|'noEligibleCues'; reelPosterTime?:number; reelTitle?:string; reelRemovedAt?:string; highlightCounts?:HighlightCounts; montageRequest?:DailyMontageRequest; reelProgress?:ReelProcessingProgress; renderReady?:boolean }
export interface HighlightCounts { eliminations:number; teamWipes:number; objectives:number; assists:number; killStreaks?:number }
export interface Folder { id:string; path:string; game:string; player:string; paused?:boolean; includeSubfolders?:boolean }
export type ReelFrameStyle = 'replayDesk' | 'sideline' | 'scorebar' | 'contactSheet';
export interface ClipExportSettings { destination:'subfolder'|'alongside'|'custom'; customPath?:string; presentation?:'framed'|'fullFrame'; frameStyle?:ReelFrameStyle }
export interface ServerStatus { version?:string; localOnly:boolean; phoneURL?:string; canManageSettings?:boolean; instanceRole?:InstanceRole }
export type InstanceRole = 'standalone' | 'parent' | 'child';
export interface InstanceChild { id:string; name:string; address:string }
export interface InstanceStatus { role:InstanceRole; children:InstanceChild[]; hasShareKey:boolean }
export interface SharedRecording { id:string; title:string; recordedAt:string; duration?:number; state:RecordingState; highlightState?:Job['state']; highlightOutcome?:Job['reelOutcome']; canRecheck:boolean; thumbnail?:boolean }
export interface ChildRecordingPage { child:InstanceChild; page?:{recordings:SharedRecording[]; next?:string}; detail?:string }
export interface SharedRecordingDetail { recording:SharedRecording; job?:TroubleshootingJob; highlightID?:string; logs:DiagnosticEntry[] }
export interface TroubleshootingJob {
  id:string; recordingID?:string; type:Job['type']; state:Job['state']; createdAt:string; startedAt?:string;
  completedAt?:string; progressUpdatedAt?:string; progress:number; phase?:ReelProcessingProgress['phase'];
  phaseFraction?:number; frameTime?:number; error?:string; retryCount:number; renderReady?:boolean;
}
export interface InstanceTroubleshooting {
  version:string; role:InstanceRole; capturedAt:string; workerJobID?:string; queuedJobs:number;
  recentJobs:TroubleshootingJob[]; folders:{id:string; state:string; lastScanAt?:string; waitingForStability:number; issueCount:number}[];
  logs:DiagnosticEntry[];
}
export interface TroubleshootingReport {
  schemaVersion:number; local:InstanceTroubleshooting;
  children:{id:string; name:string; status?:InstanceTroubleshooting; detail?:string}[];
}
export interface RecordingRecheckResult { queued:number; alreadyQueued:number; skipped:number; unavailable:number }
export type DiagnosticArea = 'processing' | 'folders' | 'publishing' | 'instances' | 'server';
export interface DiagnosticEntry {
 id:string; time:string; area:DiagnosticArea; reference?:string; level:'info'|'warning'|'error'; message:string;
}
export interface NetworkAccessOptions { enabled:boolean; port:number; address?:string; requireAuthentication:boolean; trustedAdministration?:boolean; proxyHostname?:string }
export interface NetworkAccessStatus { settings:NetworkAccessOptions; urls:string[]; httpsAvailable:boolean; problem?:string; applying?:boolean; passkeyURL?:string }
export interface ArenyzeSettings { keySource:'none'|'environment'|'settings'; canSaveKey:boolean; lookupAvailable:boolean }
export interface FinalsPlayerKeysSettings { canSaveKey:boolean; players:{embarkID:string; configured:boolean; savedPlayer:boolean}[] }
export interface VoicePeople {
  source?:'swiftBot'|'parent'; members:DiscordPlayerMember[]; players:string[];
  links:DiscordPlayerLinks['links']; avatars:Record<string,string>;
}
export interface RecordingVoice { voiceID:string; segments:ScanRange[] }
/** Who some voices are. Exactly one of these is sent. */
export type VoiceAnswer = {embarkID:string; discordUserID?:string} | {name:string} | {discordUserID:string} | {sameAs:string} | {gameAnnouncer:true} | {unknown:true};
export interface VoiceSummary { id:string; number:number; name?:string; embarkID?:string; discord?:DiscordPlayerMember; ignored:boolean; appearances:{recordingID:string; seconds:number}[]; samples:number }
export interface VoiceLibrary {
 enabled:boolean; available:boolean; detail?:string; modelInstalled:boolean; voices:VoiceSummary[];
 checkedRecordings:string[]; uncheckedRecordings:number; canUndo:boolean;
}
export interface FinalsContextSettings { automatic:boolean }
export interface PlayScopeSettings { dashboardURL?:string; automatic?:boolean }
export interface PlayScopeConnection { finalsConnected:boolean; embarkID?:string; syncing:boolean; syncFailed:boolean }
export interface PlayScopeRound {
 id:string; url:string; startedAt:string; endedAt:string; pc:string; map?:string; mode?:string; roundNumber?:number;
 averageFPS?:number; lowFPS?:number; pcLatencyMS?:number; lostPackets?:number; embarkID?:string; finalsMatchID?:string;
}
export interface RecordingMatchSpan {
 id:string; mode?:string; embarkID:string; playScopePC?:string; matchRank?:ReelMatchRank; rankedScoreDelta?:number; range:ScanRange; rounds:{id:string; startedAt:string; endedAt:string}[];
}
export type FinalsContextState = 'needsPlayer'|'needsKey'|'profileOnly'|'ambiguousMatch'|'matched'|'unavailable';
export interface FinalsRoster { players:string[]; clubURL?:string; lookupIDs:string[] }
export interface DiscordPlayerMember { id:string; displayName:string; username?:string }
export interface DiscordPlayerLinks {
  paired:boolean; players:string[]; members:DiscordPlayerMember[];
  links:{embarkID:string; member:DiscordPlayerMember}[];
  automatic?:{embarkID:string; member:DiscordPlayerMember};
}
export type MatchSource = 'manual' | 'arenyze' | 'finalsID';
export interface RankedPlayerLookup { embarkID:string; score?:number; league?:string; clubTag?:string; source?:MatchSource; clubRoster?:boolean }
export interface FolderScanStatus {
 folder:Folder; state:'waiting'|'watching'|'paused'|'offline'|'partial'; lastScanAt?:string;
 waitingForStability:number; issues:string[];
}
export interface FolderProcessingSettings { stabilitySeconds:number; scanIntervalSeconds:number; automaticHighlights:boolean }
export interface FolderMonitor {
 folders:FolderScanStatus[]; stabilitySeconds:number; scanIntervalSeconds:number; automaticHighlights:boolean;
}
export interface Library { recordings:Recording[]; jobs:Job[]; folders:Folder[]; scanErrors:string[] }
export interface ScanRange { start:number; end:number }
export interface HUDCue {
 id:string; kind:'elimination'|'assist'|'death'|'teamWipe'|'cashoutComplete'|'cashoutSteal'|'stealStopped'|'revive'|'revivePrompt'|'laughter'|'frustration'|'reaction';
 firstSeen:number; lastSeen:number; evidence:string; ocrConfidence:number; samples:number;
 perspective:'firstPerson'|'spectator'|'unknown'; deathOverlay:boolean; player?:string; cashGain?:number;
 cashGainObservedAt?:number; roundSecondsRemaining?:number;
}
export type HighlightEvent = Exclude<HUDCue['kind'], 'death' | 'revivePrompt' | 'reaction'>;
export interface HighlightSelection { minimumEvents:number; windowSeconds:number; events:HighlightEvent[]; includeRoutineCashouts?:boolean; voiceReactions?:boolean; dialogueLeadIn?:boolean }
export interface DialogueContext { start:number; end:number; reactionTime:number; topic:'voiceEffect'|'banter'|'conversation'|'response' }
export interface ReelProgressMarker { id:string; kind:HUDCue['kind']; time:number }
export interface RecordingTimeline { range:ScanRange; markers:ReelProgressMarker[] }
export interface ReelActivityCue { time:number; kind:HUDCue['kind'] }
export interface ReelProcessingProgress {
 phase:'scanning'|'recovering'|'planning'|'rendering'|'saving'; fraction?:number; range?:ScanRange;
 markers?:ReelProgressMarker[]; previewTime?:number;
}
export const jobPreviewURL = (job:Job) => job.state === 'running' && job.reelProgress?.previewTime !== undefined
  ? `/api/v1/jobs/${job.id}/preview?frame=${job.retryCount}-${job.reelProgress.previewTime}` : undefined;
export interface RankedPlayerSnapshot { hudName:string; embarkID:string; score:number; league?:string; capturedAt?:string; source?:MatchSource; clubRoster?:boolean }
export interface ReelIdentity { headline:string; mode:string; date:string }
export interface ReelPlayStats { firstAction:number; eliminations:number; assists?:number; teamWipes:number; teamCashGain?:number; roundSecondsRemaining?:number }
export interface ReelMatchRank { matchID?:string; embarkID:string; scoreAtStart?:number; delta?:number; leagueAtStart?:string }
export const signedRankScore = (score: number) => `${score > 0 ? '+' : ''}${score.toLocaleString('en-NZ')} RS`;
export type ReelCaption = Pick<HUDCue, 'kind' | 'perspective' | 'player' | 'cashGain'> & {
 timestamp:number; rankedPlayer?:RankedPlayerSnapshot; play?:ReelPlayStats; story?:{title:string};
 loadout?:DetectedLoadout;
 matchRank?:ReelMatchRank; lowHealth?:{current:number; maximum:number};
 rankedElimination?:{opponent:string; playerScore:number; opponentScore:number};
 cashoutSequence?:{projectionStart:number; contest:ScanRange; teamStealCall?:number};
};
export const cueNames: Record<HUDCue['kind'], string> = {
 elimination:'Elimination', assist:'Assist', death:'Death card', teamWipe:'Team wipe',
 cashoutComplete:'Cashout complete', cashoutSteal:'Cashout stolen', stealStopped:'Steal stopped',
 revive:'Revive', revivePrompt:'Revive prompt', laughter:'Laughter', frustration:'Frustration', reaction:'Voice reaction',
};
export type ReelEndReason = 'activityGap'|'deathCard'|'perspectiveChange'|'editorLimit'|'scanEnd'|'quietAudio';
export interface ReelStreak { eliminations:number[]; fastForwards:ScanRange[]; killNumbers?:number[]; lifeStart?:number }
export function editedDuration(start:number, end:number, streak?:ReelStreak) {
 return end - start - (streak?.fastForwards.reduce((saved, gap) => saved + Math.max(0, Math.min(end, gap.end) - Math.max(start, gap.start)) / 2, 0) ?? 0);
}
export interface ReelReport {
 jobID:string; recordingID:string; sourceFingerprint:string; detector:string; detectorVersion:number; range:ScanRange;
 decodedFrames:number; sampledFrames:number; scanSeconds:number; cues:HUDCue[];
 voiceReactions?:{id:string; time:number; kind:'laughter'|'raisedVoice'; strength:number; waveform:number[]}[];
 dialogueContexts?: DialogueContext[];
 segments:{start:number; end:number; cues:string[]; caption?:ReelCaption; endReason?:ReelEndReason; streak?:ReelStreak; activity?:ReelActivityCue[]}[];
 artifact?:{duration:number; width:number; height:number; videoCodec:string; audioTracks:number; fileSize:number; savedPath?:string};
 posterTime?:number; identity?:ReelIdentity; graphicsVersion?:number; finalsContext?:FinalsContextState;
}
export async function request<T>(path:string, method='GET', body?:unknown, signal?:AbortSignal):Promise<T> {
 const response=await fetch('/api/v1/'+path,{method, signal,
   ...(body === undefined ? {} : {headers:{'Content-Type':'application/json'}, body:JSON.stringify(body)})});
 if (response.status === 401 && window.location.protocol === 'https:') window.location.replace('/');
 if (!response.ok) {
   const raw = await response.text();
   let reason: string | undefined;
   try { reason = (JSON.parse(raw) as {reason?:string}).reason; } catch { /* A proxy may return plain text. */ }
   const message = /^\s*(?:<!doctype html|<html\b)/i.test(raw) ? '' : raw.slice(0, 400);
   throw new Error(reason ?? (message || `Request failed (${response.status})`));
 }
 return response.status === 204 ? undefined as T : response.json() as Promise<T>;
}
export const mediaURL=(id:string)=>`/api/v1/recordings/${id}/stream`;
export const thumbURL=(id:string)=>`/api/v1/recordings/${id}/thumbnail`;
export const reelPosterURL = (id:string) => `/api/v1/reels/${id}/poster`;
export function featuredReels(jobs: Job[]) {
 const reels = new Map<string, Job>();
 for (const job of jobs) {
   if (!job.recordingID || job.reelOutcome !== 'exported' || job.state !== 'completed' || job.reelRemovedAt) continue;
   const current = reels.get(job.recordingID);
   if (!current || (current.scanRange && !job.scanRange)) reels.set(job.recordingID, job);
 }
 return reels;
}
export const calibrationURL = (recording: string, time: number) =>
  `#calibration?${new URLSearchParams({recording, time: String(time)})}`;

export interface HUDRegion { id:string; x:number; y:number; width:number; height:number }
export interface HUDProfile {
 id:string; version:number; game:'the-finals'; gameVersion:string; calibrated:boolean;
 languages:string[]; regions:HUDRegion[]; rules:unknown[];
}
export interface HUDProfiles { reference:HUDProfile; drafts:HUDProfile[] }
export interface HUDImage { jpeg:string; width:number; height:number }
export type HUDLine = Omit<HUDRegion, 'id'> & {text:string; confidence:number};
export interface HUDInspection { time:number; frame:HUDImage; crop?:HUDImage; lines:HUDLine[] }
export const gameMode = (recording: Recording) => recording.linkedGameMode ?? recording.detectedGameMode;
export const loadoutLabel = (value: DetectedLoadout) => [value.build, value.weapon].filter(Boolean).join(' · ');
export function recordingLoadouts(recording: Recording) {
  const values = (recording.loadoutSightings ?? []).filter(item => item.perspective === 'firstPerson').map(item => item.loadout);
  const armed = new Set(values.filter(item => item.weapon).map(item => item.build));
  const distinct = new Map(values.filter(item => item.weapon || !armed.has(item.build)).map(item => [loadoutLabel(item), item]));
  return Array.from(distinct.values()).sort((a, b) => loadoutLabel(a).localeCompare(loadoutLabel(b)));
}
export function customRecordingTitle(recording: Recording) {
 return recording.usesCustomTitle || recording.title !== recording.filename.replace(/\.[^.]+$/, '') ? recording.title : undefined;
}
export function recordingTitle(recording: Recording) {
 const date = new Date(recording.recordedAt).toLocaleDateString('en-NZ', {day:'numeric', month:'short', year:'numeric'});
 const mode = gameMode(recording) ?? (recording.game === 'the-finals' ? 'THE FINALS' : 'Recording');
 const kills = recording.detectedEliminations;
 return customRecordingTitle(recording) ?? [mode, date, kills === undefined ? undefined : `${kills} detected ${kills === 1 ? 'kill' : 'kills'}`]
   .filter(Boolean).join(' · ');
}
export const gameModeEvidence = (recording: Recording) => recording.linkedGameMode
  ? 'Mode from the linked match' : recording.detectedGameMode === 'Point Break'
    ? 'Point Break inferred from the team role on the HUD'
    : recording.detectedGameMode ? 'Cashout mode family inferred from the HUD' : undefined;
export const duration=(s:number)=>`${Math.floor(s/60)}:${String(Math.floor(s%60)).padStart(2,'0')}`;
export const bytes=(b:number)=>b>=1e9?`${(b/1e9).toFixed(1)} GB`:`${(b/1e6).toFixed(1)} MB`;

export const reelURL = (id: string, download = false) => `/api/v1/reels/${id}/video${download ? "?download=true" : ""}`;

export type ReelCadence = 'daily' | 'weekly' | 'monthly' | 'rankedSeason';
export interface DailyMontageRequest {
 bestOf?: {days?: number; build?: DetectedLoadout['build']; weapon?: string};
 day: string;
 throughDay?: string;
 fromTime?: string;
 throughTime?: string;
 timeZone: string;
 dateBasis: 'recorded' | 'imported';
 transition: 'cut' | 'crossfade' | 'slide' | 'stinger';
 transitionSeconds: number;
 title?: string;
 maxSeconds: number;
 cueOverlays?: boolean;
 players?: string[];
 includeChildren?: boolean;
 cadence?: ReelCadence;
}
export interface MontageComment {
 time:number; author?:string; text?:string; reactions?:{symbol:string; count:number}[]; automatic?:boolean;
}
export interface MontagePlayerCard {
  name:string; embarkID?:string; rank?:RankedPlayerSnapshot; matchRank?:ReelMatchRank; loadout?:DetectedLoadout;
  discord?:{displayName:string; username?:string; avatarPNG?:string};
}
export interface MontageReport {
 jobID: string;
 plan: {
   request: DailyMontageRequest;
   childSummaries?: {instanceID:string; name:string; availableHighlights:number; eligiblePlays:number}[];
   clips: {recordingID: string; recordingTitle: string; start: number; end: number; caption?: ReelCaption; streak?: ReelStreak;
    activity?:ReelActivityCue[]; child?:{instanceID:string; name:string}; childRecording?:{instanceID:string; name:string}; alternateAngle?:boolean;
    cameraCut?:boolean; comments?:MontageComment[];
    playerCard?:MontagePlayerCard}[];
 };
 artifact: NonNullable<ReelReport['artifact']>;
}
export const montageURL = (id: string, download = false) => `/api/v1/montages/${id}/video${download ? '?download=true' : ''}`;

export interface RankedReelSeason { name: string; startDay: string; endDay: string }
export interface DiscordSchedule {
 enabled:boolean; time:string; timeZone:string; dateBasis:'recorded'|'imported';
 maxSeconds:number; players:string[]; clubURL?:string; sessionStart?:string; sessionEnd?:string;
 savedPlayersOnly?:boolean;
 uploadLimitMB?:number;
 includeCoverImage?:boolean;
 cadences?:ReelCadence[];
 rankedSeason?:RankedReelSeason;
}
export interface DiscordDelivery {
 kind?:'individual'|'daily'|'coaching'; title?:string; cadence?:ReelCadence;
 id:string; reelID:string; day:string; scheduled:boolean; requestedManually?:boolean; state:'queued'|'sending'|'posted'|'failed'|'uncertain';
 createdAt:string; detail?:string; retryAfter?:string; postedAt?:string; messageURL?:string; messageID?:string;
 feedback?:{checkedAt:string; reactions:{name:string; customID?:string; count:number}[]};
 attachmentBytes?:number; attachmentCompressed?:boolean; fallbackLimitMB?:number;
}
export interface DiscordSessionWindow { day:string; start:string; end:string }
export interface DiscordStatus {
 schedule:DiscordSchedule; configured:boolean; nextPost?:string; waiting?:string; deliveries:DiscordDelivery[];
 latestPost?:DiscordDelivery;
 latestSession?:DiscordSessionWindow; nextSession?:DiscordSessionWindow;
 builds?:{reelID:string; state:Job['state']; progress:number}[];
 problem?:string; lastCheckedAt?:string; preparingDelivery?:string; effectiveUploadLimitMB?:number; managedByParent?:boolean;
 periods?: {cadence:ReelCadence; latest?:DiscordSessionWindow; next?:string; waiting?:string}[];
}
export interface DiscordWebhookConnection { name?:string; channelURL?:string }
