import { useCallback, useEffect, useState } from 'react';
import { ArrowUpRight, Clock3, KeyRound, Link2, MessageCircle, MessageSquareText, Reply, RotateCcw, Unplug } from 'lucide-react';
import { request } from './api';
import './swiftbot-replies.css';

export type DiscordReply = {
  id: string;
  postID: string;
  relation?: 'direct' | 'nearby';
  text: string;
  author?: string;
  username?: string;
  userID?: string;
  avatarHash?: string;
  reactions: {symbol:string; count:number}[];
};

export type ReplyReview = {
  reply: DiscordReply;
  day: string;
  reelID: string;
  title?: string;
  sourceURL: string;
  suggestedClip?: number;
  evidence?: 'sourceHighlight' | 'matchingDetails' | 'similarDescription';
};

type ReplyInbox = {channelURL?: string; checkedAt?: string; unreadableReplies?: boolean; replies: ReplyReview[]; controlsEnabled?: boolean};
const origin = 'publishing/discord/swiftbot';
const shortDate = new Intl.DateTimeFormat(undefined, {month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit'});

export function useReplyInbox(active: boolean, reelID?: string) {
  const [inbox, setInbox] = useState<ReplyInbox>();
  const [problem, setProblem] = useState('');
  const path = reelID ? origin + '?' + new URLSearchParams({reelID}) : origin;
  const refresh = useCallback(async (signal?: AbortSignal) => {
    try {
      const result = await request<ReplyInbox>(path, 'GET', undefined, signal);
      if (!signal?.aborted) {
        setInbox(result);
        setProblem('');
      }
    } catch (error) {
      if (!signal?.aborted) setProblem(String(error));
    }
  }, [path]);
  useEffect(() => {
    if (!active) return;
    const abort = new AbortController();
    void refresh(abort.signal);
    const poll = window.setInterval(() => void refresh(abort.signal), 30_000);
    return () => { abort.abort(); window.clearInterval(poll); };
  }, [active, refresh]);
  return {inbox, problem, refresh};
}

function discordAvatar(reply: DiscordReply) {
  if (!reply.userID || !reply.avatarHash || !/^\d{16,22}$/.test(reply.userID) ||
      !/^(a_)?[a-f\d]{32}$/.test(reply.avatarHash)) return undefined;
  return `https://cdn.discordapp.com/avatars/${reply.userID}/${reply.avatarHash}.png?size=64`;
}

function discordDate(id: string) {
  if (!/^\d{16,22}$/.test(id)) return undefined;
  const time = new Date(Number((BigInt(id) >> 22n) + 1_420_070_400_000n));
  return Number.isFinite(time.getTime()) ? time : undefined;
}

export function DiscordMessage({entry, action}: {entry: ReplyReview; action?: {label:string; select:() => void}}) {
  const {reply} = entry;
  const [failedAvatar, setFailedAvatar] = useState<string>();
  const image = discordAvatar(reply);
  const date = discordDate(reply.id);
  const sourceHint = reply.relation === 'nearby' ? 'Posted shortly after' : 'Direct reply';
  const credited = reply.author || reply.username;
  return <article className="discord-message">
    <div className="discord-message-avatar" aria-hidden="true">
      {image && image !== failedAvatar
        ? <img src={image} referrerPolicy="no-referrer" alt="" width={42} height={42} onError={() => setFailedAvatar(image)}/>
        : credited ? Array.from(credited)[0]?.toUpperCase() : <MessageCircle size={19}/>}
    </div>
    <div className="discord-message-body">
      <div className="discord-message-byline">
        <strong>{reply.author || reply.username || 'Discord member'}</strong>
        {reply.username && reply.username !== reply.author && <span>@{reply.username}</span>}
        {date && <time dateTime={date.toISOString()}>{shortDate.format(date)}</time>}
      </div>
      <div className="discord-message-context">
        {reply.relation === 'nearby' ? <Clock3 size={13}/> : <Reply size={13}/>}
        <span>{sourceHint}{entry.title ? ' · ' + entry.title : ''}</span>
      </div>
      <p>{reply.text}</p>
      {reply.reactions.length > 0 && <ul className="discord-message-reactions" aria-label="Reactions">
        {reply.reactions.map(item => <li key={item.symbol}>{item.symbol} <b>{item.count}</b></li>)}
      </ul>}
      <div className="discord-message-actions">
        {action && <button type="button" className="secondary-button" onClick={action.select}>{action.label}</button>}
        <a className="text-button" href={entry.sourceURL} target="_blank" rel="noreferrer">View in Discord <ArrowUpRight size={13}/></a>
      </div>
    </div>
  </article>;
}

export function SwiftBotReplyPanel({configured, latestPostID}: {configured: boolean; latestPostID?: string}) {
  const {inbox, problem, refresh} = useReplyInbox(configured);
  const [key, setKey] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const paired = Boolean(inbox?.channelURL);
  const latest = (inbox?.replies ?? []).filter(entry => entry.reply.postID === latestPostID);
  const earlier = (inbox?.replies ?? []).filter(entry => entry.reply.postID !== latestPostID);

  async function pairing(remove = false) {
    setBusy(true);
    setNotice('');
    try {
      if (remove) {
        await request(origin + '/pair', 'DELETE');
        setKey('');
        setNotice('SwiftBot reply sync disconnected.');
      } else {
        const pairing = await request<{key: string}>(origin + '/pair', 'POST');
        setKey(pairing.key);
      }
      await refresh();
    } catch (error) { setNotice(String(error)); }
    finally { setBusy(false); }
  }
  async function setControls(enabled: boolean) {
    setBusy(true);
    setNotice('');
    try {
      await request(origin + '/controls', 'PUT', {enabled});
      await refresh();
    } catch (error) { setNotice(String(error)); }
    finally { setBusy(false); }
  }
  if (!configured) return null;
  return <section className="publishing-card swiftbot-inbox" aria-labelledby="swiftbot-replies-heading">
    <div className="swiftbot-heading">
      <div><h3 id="swiftbot-replies-heading"><MessageSquareText size={20}/> SwiftBot replies</h3>
        {paired ? <><p>{inbox?.checkedAt ? `Synced ${shortDate.format(new Date(inbox.checkedAt))}` : 'Waiting for SwiftBot’s first sync'}</p>
          <p className="publishing-help">Weekly reels automatically include matched replies.</p></>
          : <p>Pair the Discord channel to review replies alongside your highlights.</p>}
      </div>
      {paired && <button className="text-button" type="button" onClick={() => void refresh()}><RotateCcw size={15}/> Refresh inbox</button>}
    </div>
    {problem && <p className="media-error" role="status">{problem}</p>}
    {inbox?.unreadableReplies && <p className="publishing-help">Some messages had no readable text. Check SwiftBot’s Message Content intent.</p>}
    {latest.length > 0 && <div className="swiftbot-message-list" aria-label="Messages around the latest post">
      {latest.map(entry => <DiscordMessage key={entry.reply.id} entry={entry}/>)}
    </div>}
    {paired && latest.length === 0 && <p className="publishing-help">Messages around the latest post will appear here as SwiftBot finds them.</p>}
    {earlier.length > 0 && <details className="swiftbot-pairing">
      <summary>Earlier messages <span>{earlier.length}</span></summary>
      <div className="swiftbot-message-list">
        {earlier.map(entry => <DiscordMessage key={entry.reply.id} entry={entry}/>)}
      </div>
    </details>}
    <details className="swiftbot-pairing" open={key ? true : undefined}>
      <summary><KeyRound size={15}/> {paired ? 'Manage pairing' : 'Pair SwiftBot'}</summary>
      <p>In SwiftBot, open Integrations → Highlighter, choose this webhook’s channel, and turn on Reply Sync.</p>
      {paired && <label className="swiftbot-command-toggle">
        <input type="checkbox" checked={inbox?.controlsEnabled === true} disabled={busy}
          onChange={event => void setControls(event.target.checked)}/>
        Let Discord administrators scan folders and build the latest session reel with SwiftBot
      </label>}
      <div className="publishing-actions">
        <button className="secondary-button" type="button" onClick={() => void pairing()} disabled={busy}>
          <Link2 size={15}/> {paired ? 'Replace pairing key' : 'Generate pairing key'}
        </button>
        {paired && <button className="text-button" type="button" onClick={() => void pairing(true)} disabled={busy}>
          <Unplug size={15}/> Disconnect</button>}
      </div>
      {key && <label className="swiftbot-key">Copy this key into SwiftBot
        <input value={key} readOnly autoComplete="off" spellCheck={false} onFocus={event => event.currentTarget.select()}/>
      </label>}
      {notice && <p role="status">{notice}</p>}
    </details>
  </section>;
}
