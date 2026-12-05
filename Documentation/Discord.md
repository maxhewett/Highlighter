# Discord notifications

## Incoming webhook

1. Create an incoming webhook in the Discord channel you want to use.
2. From a full-access Highlighter session, open **More → Publishing**. Paste the webhook URL and select **Check webhook**. Highlighter reads the webhook's metadata without posting a message. Save the destination when it is correct.
3. Use **Post to Discord** from a finished highlight or daily reel. Individual posts include the detected eliminations, team wipes, and objective plays when available. A successful post includes the MP4 and can be opened from **Delivery history**.
4. To schedule daily reels, enable **Automatically build and post**, set the posting time and time zone, and save. Highlighter gathers analyzed clips for each session, builds the reel, and posts it. Keep the Mac and Highlighter running. A session window such as `21:00–02:00` with a `09:00` post includes the evening and early morning in one reel.
5. Choose **Build and post latest session** to post before the next scheduled run. The action uses the saved settings and reuses an existing delivery for that session. The latest session shows build and upload progress. If saved-player filtering excludes the clips, turn off **Only include saved players**.
6. When Discord rejects an upload, choose **Retry upload** from the latest session or Delivery history. An existing export is reused. Confirmed size failures from version 1.0.4 start at a smaller upload limit when the saved limit would allow the rejected attachment again. Delivery history shows the attempted size and links to completed reels even when Discord rejected the upload.

Enter the **Discord upload limit** for the destination channel, up to 1,000 MB. Highlighter sends the original MP4 when it fits. A webhook can reject an upload size accepted by a signed-in Discord user. Highlighter then retries at a smaller budget from the same exported reel, and uses the last successful fallback for future posts until the limit or destination changes. Delivery history identifies the copy and its size; the full-quality video stays in Highlighter. A shorter reel has more bitrate available per second when the channel limit is fixed. [Discord attachment limits](https://support.discord.com/hc/en-us/articles/25444343291031-File-Attachments-FAQ) · [Discord server upload limits](https://support.discord.com/hc/en-us/articles/360028038352-Server-Boosting-FAQ)

Highlighter retries a rate-limited upload after Discord's delay. An uncertain result requires checking the channel before another attempt. Highlighter stores the webhook privately on the Mac.

## SwiftBot

[SwiftBot](https://swiftbot.dev/) can watch GitHub releases through **Patchy → GitHub Monitoring**. Configure a Discord channel, use `maxhewett/Highlighter` as the repository, and select release mode when the repository is accessible to Patchy. The current Patchy client does not authenticate to GitHub, so it cannot read Highlighter's private releases.

Gameplay posts are separate from release alerts. A future SwiftBot relay can read completed exports from Highlighter's versioned library and reel APIs. It should use the export's job UUID to avoid duplicate posts and use the Mac's loopback server for MP4 access. The existing SwiftBot event webhook expects paired SwiftMiner events and cannot act as a Highlighter receiver. See the [Highlighter API](API.md) for the available local routes.
