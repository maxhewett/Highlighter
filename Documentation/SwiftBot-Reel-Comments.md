# SwiftBot commentary for weekly reels

## Pair a channel

In **Publishing → SwiftBot replies**, generate a pairing key after connecting the webhook. In SwiftBot’s **Integrations → Highlighter** sheet, select the same server and channel, turn on **Sync Discord replies**, and paste the key. On a shared Mac use `http://127.0.0.1:8797`. Between Macs, use Highlighter’s HTTPS address. SwiftBot stores the key in Keychain. Highlighter stores its digest and binds it to the verified webhook destination. Replace or revoke the key from Publishing.

The active SwiftBot primary checks at most 100 recent messages in the selected channel per pass and requests lists of at most 40 Highlighter posts from the last two weeks. Direct replies to those posts are selected by default. Opt in to nearby messages to include ordinary messages sent up to three minutes after a post. Enable **Include Discord names and avatars** to attach a display name, handle, and avatar. Grant View Channel and Read Message History, and enable Message Content for reply text. Highlighter persists short quotes and aggregate emoji counts in its private inbox. [Discord message objects and replies](https://docs.discord.com/developers/resources/message#replies)

## Automatic weekly reels

Weekly montage jobs match replies as they prepare the export. Direct replies can pick out a unique play from their linked individual highlight. Highlighter compares other replies with play titles, players, weapons, modes and maps, using Apple’s on-device English sentence embeddings when available. Nearby messages need a unique match on play details. Ambiguous messages stay in the inbox. [Apple Natural Language](https://developer.apple.com/documentation/naturallanguage/finding-similarities-between-pieces-of-text)

The render includes up to three messages on different plays, giving priority to direct replies. The renderer follows trim and speed changes and places each message and its reactions next to the gameplay. The saved plan carries any available avatar snapshot through render and save retries. A scheduled weekly reel follows its regular publishing schedule.

## Coverage

The first version watches direct replies in the selected text channel. A scan updates messages inside its fetched window. Older cached replies can remain until their post ages out. The inbox and finished reel details show where the commentary came from.

## Discord commands

SwiftBot shows Highlighter beside SwiftMiner in its web settings. The existing reply pairing supplies the credential for `/highlighter status`, `/highlighter scan`, and `/highlighter reel`. SwiftBot only accepts these commands from Discord administrators in the paired channel and replies privately. Enable the command permission in Highlighter’s Publishing settings to let SwiftBot start a folder scan or queue the latest completed session reel. The reel command only builds the reel. Posting follows the existing Discord controls and schedule.
