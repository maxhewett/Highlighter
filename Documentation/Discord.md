# Discord notifications

## Incoming webhook

1. Create an incoming webhook in the Discord channel you want to use.
2. From a full-access Highlighter session, open **More → Publishing**. Paste the webhook URL and select **Check webhook**. Highlighter reads the webhook's metadata without posting a message. Save the destination when it is correct.
3. Use **Post to Discord** from any finished highlight or reel. The post includes the session date and an MP4. Publishing can opt in to a separate cover image. **Delivery history** links to the message when Discord returns its channel ID.
4. Enable **Automatically build and post**, choose Daily, Weekly, Monthly, or Ranked season, then save the posting time and time zone. Daily can use a session such as `21:00–02:00`. Weekly posts on Monday and monthly posts on the first. Ranked season takes a name and inclusive dates and uses only footage with a confirmed Ranked mode. Keep the Mac and Highlighter running.
5. Use **Build and post** beside a completed period for a one-off run. Highlighter reuses the same delivery if the period is already queued or posted. To build privately, select the period in **Reels → New reel**. Open any saved reel and choose **Rebuild reel** to make a fresh copy with the current editor and existing analyses. Post that copy from its playback page when ready.
6. When Discord rejects an upload, choose **Retry upload** from the latest session or Delivery history. An existing export is reused. Confirmed size failures from version 1.0.4 start at a smaller upload limit when the saved limit would allow the rejected attachment again. Delivery history shows the attempted size and links to completed reels even when Discord rejected the upload.

Enter the **Discord upload limit** for the destination channel, up to 1,000 MB. Highlighter sends the original MP4 when it fits. A webhook can reject an upload size accepted by a signed-in Discord user. Highlighter then retries at a smaller budget from the same exported reel, and uses the last successful fallback for future posts until the limit or destination changes. Delivery history identifies the copy and its size; the full-quality video stays in Highlighter. A shorter reel has more bitrate available per second when the channel limit is fixed. [Discord attachment limits](https://support.discord.com/hc/en-us/articles/25444343291031-File-Attachments-FAQ) · [Discord server upload limits](https://support.discord.com/hc/en-us/articles/360028038352-Server-Boosting-FAQ)

Discord generates the attached MP4’s preview. Enable **Attach a separate cover image** in Publishing to add a JPEG alongside the video. Highlighter samples covers during gameplay for the WebUI and uses the same selection for optional Discord images. If a cover is unavailable or exceeds the upload budget, the post contains the MP4 and date. [Discord file uploads](https://docs.discord.com/developers/reference#uploading-files) · [Discord webhook embeds](https://docs.discord.com/developers/resources/webhook#execute-webhook)

Highlighter retries a rate-limited upload after Discord's delay. An uncertain result requires checking the channel before another attempt. Highlighter stores the webhook privately on the Mac.

## SwiftBot

[SwiftBot](https://swiftbot.dev/) can watch GitHub releases through **Patchy → GitHub Monitoring**. Configure a Discord channel, use `maxhewett/Highlighter` as the repository, and select release mode.

Gameplay posts are separate from SwiftBot alerts. **Publishing → Latest Discord post** checks aggregated reactions on the latest MP4 announcement created by Highlighter’s configured webhook. Use **Replies in Discord** to open its conversation. Reactions can be exported from that panel for use in an Arena edit.

In **Publishing → SwiftBot replies**, generate a pairing key. In SwiftBot, open **Integrations → Highlighter**, select the channel used by the webhook, turn on **Sync Discord replies**, and paste the key. Use `http://127.0.0.1:8797` on the same Mac or Highlighter’s HTTPS address across Macs. SwiftBot can also suggest normal messages sent within three minutes of a post. Identity credit is separate and can include a Discord username and avatar. It also lets SwiftBot send the server’s member names while voice recognition is on, so voices can be tagged with Discord members.

Weekly reels include matched Discord replies automatically during rendering. The normal publishing schedule posts the result when its build completes. **Details → Discord commentary** shows which messages were included. [SwiftBot matching and coverage](SwiftBot-Reel-Comments.md)
