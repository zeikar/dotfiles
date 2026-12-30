# YouTube Studio

`scripts/youtube.py` uploads a landscape video, fills in its details, compares what YouTube saved, and schedules or publishes it. It needs ffmpeg, and YouTube Studio open in Chrome, in Korean, on the right channel. For vertical Shorts, see the script it comes from, [tangent's `youtube.py`](https://github.com/zeikar/tangent/blob/main/.claude/skills/upload/scripts/youtube.py).

The YouTube API is no shortcut: a video uploaded from an API project that hasn't passed YouTube's audit is locked private.

## The JSON

One file per video, kept with it. Paths are relative to the file.

```json
{
  "channel": "UC…",
  "video": "video.mp4",
  "file_name": "My song.mp4",
  "thumbnail": "thumbnail.jpg",
  "title": "…",
  "description": "First line\nSecond line",
  "tags": ["piano", "piano cover"],
  "playlist": "My playlist",
  "new_playlist": false,
  "made_for_kids": false,
  "paid_promotion": false,
  "altered_content": false,
  "publish_at": "2030-05-14 18:00"
}
```

- `file_name` is what YouTube shows as the file's name. The script refuses to touch a video uploaded under another name, so give each video its own, never `video.mp4`. It can't change after the upload.
- `playlist` is a name, or `null` for none. The video is taken out of every other one. A name that doesn't exist stops the script unless `new_playlist` is `true`, which creates it, public.
- `tags` must be all of the video's tags, the channel's default ones included. The script adds missing tags and never removes any.
- `made_for_kids`, `paid_promotion` and `altered_content` are the user's declarations to YouTube: take the answers from them.
- `publish_at` is needed only for `schedule`: this computer's time zone, on a quarter of an hour, at least an hour ahead.

## Steps

`Y=scripts/youtube.py`, in the skill's folder. Run one command at a time.

1. `python3 $Y check VIDEO.json` prints all that would go out and tries the upload page without sending anything. Fix every `PROBLEM`.
2. Show the user the title, the description, the playlist (say so when it's new, since it's public) and the three declarations, and get their word for the upload, unless they already gave it for exactly that.
3. `python3 $Y upload VIDEO.json` sends the video and saves it as **private**. Run it in the background: it can wait up to 45 minutes on a slow connection, and killing it midway leaves a partial upload. What was sent goes to an `.upload.json` beside the video and named after it, which stops a second upload: keep them together.
4. `python3 $Y fill VIDEO.json` enters the details, saves, loads the page again and compares every field and the thumbnail.
5. Give the user the link, with what YouTube's copyright check said, and ask when it should go public.
6. `python3 $Y schedule VIDEO.json` or `python3 $Y publish VIDEO.json`, only on the user's word for that video and time. Either can notify subscribers. `schedule` also moves a video already scheduled.

Ask the user to leave the script's tab in front until a command ends: Studio doesn't open its menus in a background tab. If they have the same video's page open, tell them to reload it: saving the old one would undo the changes.

To change something later, edit the JSON, ask the user, since the video may be public already, and run `fill` again: it enters only what differs. `verify` only compares. `fill`, `verify`, `schedule` and `publish` are safe to run again.

## When it stops

It stops at the first unexpected thing and leaves its tab open. Read the message and look at that page. When Studio's page has changed, fix the script; don't click around the problem by hand. Close the tab afterwards.

- **`upload` stopped:** never just run it again. Its tab may still be sending: let it finish or close it, then load Studio's content list and look for the video or a draft.
  - It's there and plays: have the user finish the draft as private, put its ID in the `.upload.json` if that says `null`, and go on with `fill`.
  - It's there but cut off: the user deletes it. Then delete the `.upload.json` and upload again.
  - It isn't there, and the user agrees: delete the `.upload.json`, then upload.
- **The video on YouTube is not this file:** the file changed after the upload, and YouTube can't swap it. Ask the user. A private one they can delete, to upload again; never delete a published or scheduled one over this.
- **A video uploaded by hand** has no `.upload.json`. Write one with its ID and the file's hash, `{"id": "…", "sha256": "…"}`, with the name YouTube shows as `file_name`, check the ID against the video's title in Studio, and run `fill`, which sends the thumbnail again.

## Studio's page

For fixing the script, or for what it doesn't do:

- Studio keeps hidden copies of many buttons, menus and options, and always holds `오류가 발생했습니다.` in `#error-message`. Only what has an `offsetWidth` counts.
- The form can show one thing and save another. A typed time showed as 1 PM and was saved as midnight, and a description filled in a background tab lost its line breaks. So the script picks the date and time from their lists, and reads everything back from a fresh page.
- `/channel/<id>/videos/upload` lists the videos, a `ytcp-video-row` each, with `#video-title`, `.tablecell-visibility`, `.tablecell-restrictions` (copyright claims; `—` is none) and `.tablecell-date`.

Tried in December 2026 on two scheduled landscape videos: `check` and `verify` in full; `fill` and `schedule` with changed values up to the save, and without changes to the end. Not yet run here: saving, `upload`, `publish`, creating a playlist, and scheduling a private video. Tangent's script saves, uploads and publishes the same way; its wait after creating a playlist hasn't been run since a fix. Watch each the first time, then drop it from this paragraph.
