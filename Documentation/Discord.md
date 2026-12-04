# Discord notifications

## Incoming webhook

1. Create an incoming webhook in the Discord channel you want to use.
2. In Highlighter on the Mac or on an authenticated phone, open **More → Publishing**. Paste the webhook URL and select **Check webhook**. Highlighter reads the webhook's metadata without posting a message. Save the destination when it is correct.
3. Use **Post to Discord** from a finished highlight or daily reel. Individual posts include the detected eliminations, team wipes, and objective plays when available. A successful post includes the MP4 and can be opened from **Delivery history**.
4. To send a daily reel automatically, select **Post automatically** and set the local time, time zone, and recording date basis. Keep the Mac and Highlighter running. If Highlighter comes online later that day, it can still post. Use a session window such as `21:00–02:00` with a `09:00` post to include the evening and early morning in one reel.

If Discord limits an upload, Highlighter retries rate-limited posts after Discord's delay and can prepare a smaller MP4 for delivery. An uncertain result requires checking the channel before any duplicate attempt. Treat the webhook URL as a credential. Highlighter keeps it in its private local settings file and does not return it in the WebUI API.

## SwiftBot

[SwiftBot](https://swiftbot.dev/) can watch GitHub releases through **Patchy → GitHub Monitoring**. Configure a Discord channel, use `maxhewett/Highlighter` as the repository, and select release mode when the repository is accessible to Patchy. The current Patchy client does not authenticate to GitHub, so it cannot read Highlighter's private releases.

Gameplay posts are separate from release alerts. A future SwiftBot relay can read completed exports from Highlighter's versioned library and reel APIs. It should use the export's job UUID to avoid duplicate posts and use the Mac's loopback server for MP4 access. The existing SwiftBot event webhook expects paired SwiftMiner events and cannot act as a Highlighter receiver. See the [Highlighter API](API.md) for the available local routes.
