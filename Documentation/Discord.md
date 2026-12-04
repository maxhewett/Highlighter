# Discord notifications

## Incoming webhook

1. Create an incoming webhook in the Discord channel you want to use.
2. In Highlighter on the Mac or on an authenticated phone, open **More → Publishing**. Paste the webhook URL and select **Check webhook**. Highlighter reads the webhook's metadata without posting a message. Save the destination when it is correct.
3. Use **Post to Discord** from a finished highlight or daily reel. Individual posts include the detected eliminations, team wipes, and objective plays when available. A successful post includes the MP4 and can be opened from **Delivery history**.
4. To schedule daily reels, enable **Automatically build and post**, set the posting time and time zone, and save. Highlighter gathers analyzed clips for each session, builds the reel, and posts it. Keep the Mac and Highlighter running. A session window such as `21:00–02:00` with a `09:00` post includes the evening and early morning in one reel.
5. To post a session after its configured time on the first day, choose **Build and post latest session**. The button uses the saved settings and skips duplicate deliveries for that session. Publishing shows the session dates, waits for analysis, and displays build and upload progress. If saved-player filtering excludes the clips, turn off **Only include saved players**.

Choose the **Discord upload limit** supported by the destination channel. Highlighter sends the original MP4 when it fits. For larger reels it makes a separate H.264 copy sized to the upload budget. Delivery history identifies the copy and its size; the full-quality video stays in Highlighter. A shorter reel has more bitrate available per second when the channel limit is fixed. [Discord attachment limits](https://support.discord.com/hc/en-us/articles/25444343291031-File-Attachments-FAQ) · [Discord server upload limits](https://support.discord.com/hc/en-us/articles/360028038352-Server-Boosting-FAQ)

Highlighter retries a rate-limited upload after Discord's delay. An uncertain result requires checking the channel before another attempt. Highlighter stores the webhook privately on the Mac.

## SwiftBot

[SwiftBot](https://swiftbot.dev/) can watch GitHub releases through **Patchy → GitHub Monitoring**. Configure a Discord channel, use `maxhewett/Highlighter` as the repository, and select release mode when the repository is accessible to Patchy. The current Patchy client does not authenticate to GitHub, so it cannot read Highlighter's private releases.

Gameplay posts are separate from release alerts. A future SwiftBot relay can read completed exports from Highlighter's versioned library and reel APIs. It should use the export's job UUID to avoid duplicate posts and use the Mac's loopback server for MP4 access. The existing SwiftBot event webhook expects paired SwiftMiner events and cannot act as a Highlighter receiver. See the [Highlighter API](API.md) for the available local routes.
