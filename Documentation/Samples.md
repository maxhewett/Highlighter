# Local sample corpus

Samples/ is user-supplied footage, not a training set for a learned model. Add files freely; reference paths remain local, and recordings are never copied into source control. Filenames and folder labels are weak contextual labels, not frame-level annotations or ground truth.

Initial inventory (ffprobe, 2026-12-04):

| Relative path | Duration | Resolution | Video |
| --- | ---: | --- | --- |
| Kill Streak:multikills/10 STREAK - Made with Clipchamp.mp4 | 132.13s | 1280×720 | H.264 30 fps |
| Kill Streak:multikills/THE_FINALS_1390634531249192960.mp4 | 30.42s | 1920×1080 | H.264 ~59.64 fps |
| Full Games/THE FINALS_replay_2026.10.25-21.29.mp4 | 900.01s | 1920×1080 | H.264 ~60 fps |
| Full Games/THE FINALS_replay_2026.11.24-21.21.mp4 | 900.01s | 1920×1080 | H.264 ~60 fps |
| Spectating/stopped a steal/Stopped a steal.mp4 | 49.90s | 1920×1080 | H.264 ~60 fps |
| Spectating/Multikill/spectatingmultikill.mp4 | 19.06s | 1920×1080 | H.264 ~60 fps |

At 8s, the multikill sample shows a first-person HUD. At 8s, the spectating multikill sample shows both an ELIMINATED center banner and an ELIMINATED BY right banner while spectating. Therefore text presence alone must not be classified as an elimination/death belonging to the recording owner.

`Resources/HUDProfiles/samples-1080p-ocr-study.json` contains coarse regions measured from those actual inspected 1920×1080 frames. It deliberately has **no event rules**, is **uncalibrated**, and is only an OCR study, not a supported HUD profile. Region coordinates use top-left normalized bounds. Validate per resolution, HUD scale, language, game build and player/spectator state before enabling any rule.

## Manual annotations

[Annotation schema](../Resources/Calibration/annotation-corpus.schema.json) defines versioned labels bound to a recording's SHA-256. The relative path is for locating the file within the local corpus. Verify the fingerprint before associating labels with media, and check that label times fall within the recording duration. A profile reference identifies the study context when applicable.

[Initial spectating annotations](../Resources/Calibration/samples-spectating.json) label three HUD cues in the actual 7.990690 s frame. The center **ELIMINATED** banner, right **ELIMINATED BY** card and spectator controls also appeared in the independently checked frames at 7.490690 s and 8.490690 s. The timestamp records cue visibility. Attribution to a player stays unknown. These point observations leave the rest of the clip and the other recordings unreviewed for annotation coverage. Keep manual labels independent of the analyzer's OCR output.

Local review frame stills and the OCR study output are in ignored `var/calibration`. The profile remains uncalibrated with no gameplay event rules.

[First-person HUD annotations](../Resources/Calibration/samples-first-person.json) record visible cashout, elimination, assist and team-wipe banners at seven selected points in the supplied 1080p and 720p clips. The recording fingerprints bind annotations to local originals. The timestamps record when a cue was seen and player identity stays unknown. The preview detector found the expected cue in each of these seven local checks within the sampled cue interval or one second of its edge. The spectating case shows why the center banner alone is insufficient for attribution. These selected points leave accuracy and coverage on unseen footage unmeasured.

[Full-match HUD annotations](../Resources/Calibration/samples-full-match.json) include the review of a false revive candidate near 4:12. The text is the interaction marker over a downed teammate. Detector v3 records this as a revive prompt and excludes it from export eligibility. A completed revive can appear with an explicit reward indication.

## Cash and camera context

In `Stopped a steal.mp4`, the cyan team row at 28s shows a balance of $28,341 beside a separate $18,000 still in play. At 34s the row shows $46,841 and the center of the screen displays the cashout completion banner. Detector v4 reported the $18,500 change between its confirmed balance reads. The sampled window also shows elimination footage while spectating JONWATSO. The cue and score identify the team outcome. Credit for a specific steal or defense remains unassigned in this sample.

At 9.5s in `spectatingmultikill.mp4`, the lower-right spectator HUD shows STELLARBID. The lower-left health line shows StellarBid. In the 30-second first-person sample, the name maximillian appears immediately below 250 / 250 health at 1s. Detector v4 reproduced both handles in the corresponding perspective.
