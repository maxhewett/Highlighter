# SwiftBot commentary for weekly reels

Proposal for Highlighter and SwiftBot. The first milestone is a weekly reel with reviewed comments and reaction counts.

## Channel and permissions

The Highlighter administrator pairs one SwiftBot and chooses one guild and channel. Enable the channel with a clear description of where approved quotes may appear. Use the existing Discord post destination for the finished reel. Keep importing comments and publishing reels as separate actions.

Start with a message action such as **Add to Highlighter** and replies to a Highlighter post or clip thread. A Discord message action can provide the selected message without blanket channel-content access. Offer opt-in channel history later. That needs channel visibility, Read Message History, and access to Message Content. Keep the bot token on SwiftBot. [Discord application commands](https://docs.discord.com/developers/interactions/application-commands#message-commands) · [Discord messages](https://docs.discord.com/developers/resources/message#get-channel-messages) · [Discord privileged intents](https://support-dev.discord.com/hc/en-us/articles/6207308062871-What-are-Privileged-Intents)

SwiftBot already has a paginated history client in `DiscordMessageRESTClient.fetchRecentMessages` and handlers for `MESSAGE_CREATE` and `MESSAGE_REACTION_ADD` in `GatewayEventDispatcher`. Use the current reaction totals from Discord when collecting selected messages. That accounts for reactions that were removed or added while SwiftBot was offline. Live updates can follow if they prove useful.

## Proposed sync contract

Use a versioned, read-only feed on SwiftBot for the Highlighter pairing. Support loopback when both apps are on the same Mac, or paired HTTPS across Macs. Limit the pairing secret to the selected channel. Fetch a bounded page using a date range and opaque cursor. Return the source channel ID, message ID, reply or thread parent, created and edited times, text, display name if enabled, deletion state and the top reaction counts. Send only aggregate reaction counts. Give the client a clear retry and revocation path.

Highlighter keys imported records by Discord message ID and updates them in place. Keep the source message link in the desktop review view. Drop bot messages, strip mentions and links from displayed text, and cap quote length. A removed or edited source updates or withdraws the pending quote. Retain only the selected text in a finished edit plan so retries can reproduce the approved export. Removing an item from a future edit cannot recall an already uploaded MP4.

## Matching a message to a play

1. Prefer explicit evidence. Accept a Highlighter clip, a clip timestamp, a reply to a known reel post or an explicit match link. Map it to a play only when the reference identifies one.
2. For unlinked comments, shortlist by recording or match time, player names, mode, map and detected events. A remark posted after a session may describe any play in that session. Require evidence beyond posting time.
3. Use Apple's on-device sentence embeddings when supported to rank that shortlist against short descriptions drawn from recorded cues. Keep the embedding on one actor. Score the source text as written and fall back to exact terms when the device or language lacks a model. [Apple Natural Language](https://developer.apple.com/documentation/naturallanguage/finding-similarities-between-pieces-of-text)
4. Show the suggested clip, the source and the evidence in a weekly review. Let the operator approve, reassign or omit each match. Keep ambiguous suggestions out of the reel. Never attribute a quote to a specific player based on a display-name similarity.

## Playback

Arena can render an approved timed comment from the edit plan in its right column. It converts source times after trimming and fast-forward, shows one short message at a time, and can include up to three emoji and reaction counts. The column has no comment placeholder on ordinary footage. A future SwiftBot feed can populate these timed items and carry a single feed across synchronized camera cuts. Import, review and browser playback of the feed are future milestones.

Keep comments off on ordinary exports until approved in the weekly review. Make author credit optional. Preserve Discord source links in the web review while keeping the MP4 readable without app access. Publish through the existing webhook path and use the reel ID to avoid duplicate posts.

## First milestones

- Export one approved quote through a SwiftBot message action and manually attach it to a play.
- Preview a weekly reel with a synchronized feed, including quote edits and reaction removals.
- Add local matching suggestions after collecting a few reviewed weeks. Evaluate against ambiguous phrases and multiple perspectives of the same event.
- Include reviewed commentary in scheduled weekly builds after the approval and revision workflow is in place.
