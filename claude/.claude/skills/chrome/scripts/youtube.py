#!/usr/bin/env python3
"""Upload a landscape video through YouTube Studio in the user's own Chrome.

  youtube.py check    VIDEO.json   print what would go out, try the upload page; sends nothing
  youtube.py upload   VIDEO.json   send the video, save it as private
  youtube.py fill     VIDEO.json   put the JSON's details on the video, save, compare
  youtube.py verify   VIDEO.json   compare what YouTube saved with the JSON
  youtube.py schedule VIDEO.json   compare, then set it to go public at "publish_at"
  youtube.py publish  VIDEO.json   compare, then make it public now

The JSON's fields are in references/youtube-studio.md. Needs Studio in Korean, open in
Chrome on the right channel, and ffmpeg. Stops at the first thing that isn't as expected
and leaves its tab open to look at. One run at a time.
"""
import base64
import fcntl
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path

CHROME = Path(__file__).resolve().parent / "chrome.sh"
RADIOS = {  # JSON field: (radio for false, radio for true)
    "made_for_kids": ("VIDEO_MADE_FOR_KIDS_NOT_MFK", "VIDEO_MADE_FOR_KIDS_MFK"),
    "paid_promotion": ("VIDEO_PAID_PRODUCT_PLACEMENT_NO", "VIDEO_PAID_PRODUCT_PLACEMENT_NOTIFY"),
    "altered_content": ("VIDEO_HAS_ALTERED_CONTENT_NO", "VIDEO_HAS_ALTERED_CONTENT_YES"),
}
REQUIRED = {"channel": str, "video": str, "file_name": str, "thumbnail": str, "title": str, "description": str, "tags": list, "playlist": (str, type(None)), **dict.fromkeys(RADIOS, bool)}
OPTIONAL = {"new_playlist": bool, "publish_at": str}
PRIVATE, PUBLIC, SCHEDULED, NO_PLAYLIST = "비공개", "공개", "예약됨", "선택"
PIECE = 6 * 1024 * 1024
VIDEO_LINK = r"(?:youtube\.com/shorts/|youtu\.be/|[?&]v=)([\w-]{11})"

HELPERS = r"""
const S = ms => new Promise(r => setTimeout(r, ms));
const vis = e => !!(e && (e.offsetWidth || e.offsetHeight));
const press = e => (e.querySelector("button") || e).click();
const until = async (what, f, ms = 20000) => { const end = Date.now() + ms;
  for (;;) { const v = f(); if (v) return v; if (Date.now() > end) throw new Error("timed out: " + what + (document.hidden ? " (the tab was in the background; Studio doesn't open its menus there)" : "")); await S(200); } };
const text = e => e.innerText.replace(/\u00a0/g, " ").trim();
const type = async (box, value) => { box.focus(); const r = document.createRange(); r.selectNodeContents(box);
  const s = getSelection(); s.removeAllRanges(); s.addRange(r); document.execCommand("insertText", false, value);
  await S(600); box.blur(); await S(300); if (text(box) !== value) throw new Error("field reads: " + text(box).slice(0, 200)); };
const drop = (input, name, mime) => { const d = new DataTransfer(); d.items.add(new File(window.__parts, name, {type: mime}));
  input.files = d.files; input.dispatchEvent(new Event("change", {bubbles: true})); };
const visibility = () => text(document.querySelector("ytcp-video-metadata-visibility")).split("\n").pop().trim();
const radio = n => document.querySelector(`tp-yt-paper-radio-button[name=${n}]`);
const save = async () => { const b = await until("save button", () => [...document.querySelectorAll("ytcp-button#save, #save-button")].filter(e => !e.closest("tp-yt-paper-dialog")).find(vis));
  if (b.getAttribute("aria-disabled") === "true") return "nothing to save";
  press(b); await until("save to finish", () => b.getAttribute("aria-disabled") === "true"); return "saved"; };
// The popup's own element has no size even when it is open; its buttons do.
const popup = async () => { document.querySelector("ytcp-video-metadata-visibility").querySelector("#select-button, ytcp-dropdown-trigger, [role=button], button").click();
  return await until("visibility popup", () => [...document.querySelectorAll("ytcp-video-visibility-edit-popup")].find(p => [...p.querySelectorAll("#save-button")].some(vis))); };
const closePopup = async p => { press([...p.querySelectorAll("#save-button")].find(vis)); await S(1200); };
const shownTime = p => { const d = p.querySelector("#datepicker-trigger"), t = p.querySelector("#time-of-day-container input"); return vis(d) && t ? `${text(d)} ${t.value}` : ""; };
"""


def fail(message):
    sys.exit(f"youtube.py: {message}")


class Video:
    def __init__(self, path):
        self.json = Path(path).resolve()
        try:
            spec = json.loads(self.json.read_text(encoding="utf-8"))
        except (OSError, ValueError) as e:
            fail(f"cannot read {path}: {e}")
        if not isinstance(spec, dict):
            fail(f"{path} is not a JSON object")
        for key, kind in REQUIRED.items():
            if key not in spec:
                fail(f'no "{key}" in {path}')
            if not isinstance(spec[key], kind):
                fail(f'"{key}" has the wrong type in {path}')
        for key in spec.keys() - REQUIRED.keys():
            if not isinstance(spec[key], OPTIONAL.get(key, ())):
                fail(f'"{key}" in {path} is unknown or has the wrong type')
        self.channel = spec["channel"]
        self.video, self.thumb = (self.json.parent / spec[k] for k in ("video", "thumbnail"))
        self.file_name = spec["file_name"].strip()
        self.title, self.description = spec["title"].strip(), spec["description"].strip()
        self.tags = [t.strip() if isinstance(t, str) else "" for t in spec["tags"]]
        self.playlist, self.new_playlist = spec["playlist"], spec.get("new_playlist", False)
        if self.playlist is not None and not self.playlist.strip():
            fail('"playlist" is empty: use null for none')
        self.radios = {k: pair[spec[k]] for k, pair in RADIOS.items()}
        self.when = None
        if "publish_at" in spec:
            try:
                self.when = datetime.strptime(spec["publish_at"], "%Y-%m-%d %H:%M")
            except ValueError:
                fail('"publish_at" must look like "2030-05-14 18:00", in this computer\'s time zone')
            if self.when.minute % 15:
                fail('"publish_at": Studio offers only every quarter of an hour')
        # {"id": null until YouTube gives one, "sha256": of the video sent, "thumb": of the thumbnail once verified}
        # Named after the video, so another JSON for the same file can't send it again.
        self.record = self.video.with_suffix(".upload.json")

    @property
    def month(self):
        return f"{self.when.year}년 {self.when.month}월"

    @property
    def clock(self):
        return f"{'오전' if self.when.hour < 12 else '오후'} {self.when.hour % 12 or 12}:{self.when.minute:02d}"

    @property
    def shown_when(self):
        """publish_at as Studio's popup writes it."""
        return f"{self.when.year}. {self.when.month}. {self.when.day}. {self.clock}"

    def problems(self):
        out = [f"missing {p}" for p in (self.video, self.thumb) if not p.is_file()]
        if not self.title or len(self.title) > 100 or "\n" in self.title:
            out.append("title must be one line of 1 to 100 characters")
        if len(self.description.encode()) > 5000:
            out.append("description is over 5000 bytes")
        if re.search("[<>]", self.title + self.description):
            out.append("YouTube rejects < and > in the title and description")
        if self.video.suffix.lower() != ".mp4" or not re.fullmatch(r"[^/\n]+\.mp4", self.file_name):
            out.append("video and file_name must be .mp4 files")
        if any(not t or re.search("[,<>\n]", t) for t in self.tags) or len(set(self.tags)) < len(self.tags):
            out.append("tags must be different, non-empty strings without , < or >")
        return out

    def already_sent(self):
        return [f"already sent to YouTube, maybe only partly: see {self.record} and Studio's content list"] if self.record.is_file() else []

    def sent(self):
        if not self.record.is_file():
            fail("not uploaded yet")
        return json.loads(self.record.read_text())

    def video_id(self):
        """The ID of the uploaded video, once its file is known to be this one."""
        sent = self.sent()
        if not sent["id"]:
            fail("an upload was started but its ID never arrived; look in Studio's content list (references/youtube-studio.md, When it stops)")
        if not self.video.is_file():
            fail(f"missing {self.video}")
        if digest(self.video) != sent["sha256"]:
            fail(f"the video on YouTube is not {self.video} (references/youtube-studio.md, When it stops)")
        return sent["id"]

    def record_thumb(self):
        self.record.write_text(json.dumps(self.sent() | {"thumb": digest(self.thumb)}) + "\n")

    def thumb_recorded(self):
        return self.sent().get("thumb") == digest(self.thumb)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def chrome(*args, code=None):
    r = subprocess.run([str(CHROME), *args], input=code, text=True, capture_output=True)
    if r.returncode:
        fail(r.stderr.strip() or f"chrome.sh {args[0]} failed")
    return r.stdout.strip()


class Tab:
    """A tab of our own, in the window that already has the channel's YouTube Studio open."""

    def __init__(self, channel, url):
        rows = [line.split("\t") for line in chrome("tabs").splitlines()]
        windows = list(dict.fromkeys(r[1] for r in rows if r[2].startswith("https://studio.youtube.com/")))
        if not windows:
            fail("open YouTube Studio for the channel in Chrome first")
        self.id = chrome("open", "-w", windows[0], url)
        self.js('if (!location.href.startsWith(url)) throw new Error("wrong page: " + location.href);', url=url)
        page = self.js('return {home: (await until("Studio menu", () => document.querySelector("a#home-button[href*=channel]"))).getAttribute("href"), lang: document.documentElement.lang};')
        if page["home"] != f"/channel/{channel}":
            fail(f"this window is signed in to another channel ({page['home']}), not {channel}")
        if not page["lang"].startswith("ko"):
            fail(f"Studio is in {page['lang']!r}; this script reads it in Korean")

    def js(self, body, **values):
        consts = "".join(f"const {k} = {json.dumps(v)};\n" for k, v in values.items())
        out = chrome("js", "-t", self.id, code=f"(async () => {{ {HELPERS}\n{consts}\nreturn JSON.stringify(await (async () => {{ {body} }})() ?? null); }})()")
        return json.loads(out)

    def load(self, path):
        """Put a file's bytes on window.__parts, checked against the original."""
        raw = path.read_bytes()
        self.js("window.__parts = [];")
        for i in range(0, len(raw), PIECE):
            self.js("window.__parts.push(Uint8Array.from(atob(part), c => c.charCodeAt(0)));", part=base64.b64encode(raw[i : i + PIECE]).decode())
        got = self.js("""const h = await crypto.subtle.digest("SHA-256", await new Blob(window.__parts).arrayBuffer());
            return [...new Uint8Array(h)].map(x => x.toString(16).padStart(2, "0")).join("");""")
        if got != hashlib.sha256(raw).hexdigest():
            fail(f"{path.name} arrived in the page damaged")

    def close(self):
        chrome("close", "-t", self.id)


def upload_page(v):
    tab = Tab(v.channel, f"https://studio.youtube.com/channel/{v.channel}/videos/upload?d=ud")
    tab.js('await until("upload dialog", () => document.querySelector("ytcp-uploads-dialog input[type=file]"));')
    return tab


def edit_page(v):
    tab = Tab(v.channel, f"https://studio.youtube.com/video/{v.video_id()}/edit")
    # The file name ties the video to the JSON: a wrong ID would overwrite another live one.
    tab.js("""const shown = await until("file name", () => (document.querySelector("ytcp-video-info")?.innerText.match(/파일 이름\\s*\\n\\s*(\\S[^\\n]*)/) || [])[1]);
        if (shown.trim() !== file) throw new Error(`this video was uploaded from ${shown}, not ${file}`);
        await until("details form", () => { const b = document.querySelector("#title-textarea #textbox"); return b && text(b); }); await S(1000);
        if (!vis(radio("VIDEO_HAS_ALTERED_CONTENT_NO"))) press(await until("show more", () => document.querySelector("#toggle-button")));
        await until("all options", () => vis(radio("VIDEO_HAS_ALTERED_CONTENT_NO")));""", file=v.file_name)
    return tab


def check(v):
    print(f"Channel:     {v.channel}\nVideo:       {v.video}, as {v.file_name}\nThumbnail:   {v.thumb}\nTitle:       {v.title}")
    print(f"Playlist:    {v.playlist or 'none'}{' (created, public, if there is none)' if v.new_playlist else ''}")
    for key, name in v.radios.items():
        print(f"{key}: {'yes' if name == RADIOS[key][1] else 'no'}")
    print(f"Publish at:  {v.when or 'not set'}\nTags:        {', '.join(v.tags)}\nDescription:\n{v.description}\n")
    problems = v.problems() + v.already_sent()
    for p in problems:
        print(f"PROBLEM: {p}")
    if v.video.is_file():
        tab = upload_page(v)
        tab.load(v.video)
        tab.close()
        print("The upload page works and the video reaches it intact. Nothing was sent.")
    if problems:
        sys.exit(1)


def upload(v):
    if problems := v.problems() + v.already_sent():
        fail("; ".join(problems))
    tab = upload_page(v)
    tab.load(v.video)
    # Recorded before the first byte leaves, so no failure can lead to a second upload.
    sent = {"id": None, "sha256": digest(v.video)}
    v.record.write_text(json.dumps(sent) + "\n")
    tab.js('drop(document.querySelector("ytcp-uploads-dialog input[type=file]"), name, "video/mp4");', name=v.file_name)

    dialog = 'return {text: text(document.querySelector("ytcp-uploads-dialog")), links: [...document.querySelectorAll("ytcp-uploads-dialog a[href]")].map(a => a.href)};'

    def wait_for(what, found, seconds, required=True):
        deadline = time.time() + seconds
        while True:
            state = tab.js(dialog)
            foot = " ".join(state["text"].split("\n")[-4:])
            if re.search("실패|중단|오류", foot):
                fail(f"YouTube says: {foot}")
            if result := found(state, foot):
                return result
            if time.time() > deadline:
                if not required:
                    return f"no clear answer on {what}: {foot}"
                fail(f"timed out waiting for {what}: {foot}")
            time.sleep(2)

    sent["id"] = wait_for("the video link", lambda state, _: next((m.group(1) for a in state["links"] if (m := re.search(VIDEO_LINK, a))), None), 600)
    v.record.write_text(json.dumps(sent) + "\n")
    print(f"Uploading as {sent['id']}", flush=True)
    # Closing the tab earlier would cut the transfer off.
    wait_for("the transfer to finish", lambda _, foot: "업로드 중" not in foot and re.search("업로드 완료|까지 처리|검사가 완료", foot), 1800)
    tab.js("""const d = document.querySelector("ytcp-uploads-dialog"); const last = () => vis(d.querySelector("#done-button"));
        // Studio wants this answered, unless the channel has a default for it.
        const a = await until("audience option", () => [...d.querySelectorAll(`tp-yt-paper-radio-button[name=${audience}]`)].find(vis));
        if (a.getAttribute("aria-checked") !== "true") { a.click(); await S(500); }
        for (let i = 0; i < 5 && !last(); i++) { press(d.querySelector("#next-button")); await S(1500); }
        const r = await until("private option", () => [...d.querySelectorAll("tp-yt-paper-radio-button[name=PRIVATE]")].find(vis));
        if (r.getAttribute("aria-checked") !== "true") { r.click(); await S(500); }
        if (r.getAttribute("aria-checked") !== "true") throw new Error("could not select private");""", audience=v.radios["made_for_kids"])
    checks = wait_for("the copyright check", lambda _, foot: foot if "검사가 완료" in foot else None, 180, required=False)
    tab.js("""const d = document.querySelector("ytcp-uploads-dialog"); press(d.querySelector("#done-button"));
        await until("the dialog to close", () => !vis(d.querySelector("#done-button")));""")
    require_visibility(v, PRIVATE)
    tab.close()
    print(f"Saved as private: https://studio.youtube.com/video/{sent['id']}/edit\nYouTube: {checks}")


def require_visibility(v, wanted):
    """Read it from a freshly loaded page: Studio's save button says nothing about what was stored."""
    tab = edit_page(v)
    # A fresh page can show the old visibility for a moment.
    if (now := tab.js("for (let i = 0; i < 50 && visibility() !== wanted; i++) await S(200); return visibility();", wanted=wanted)) != wanted:
        fail(f"visibility is {now!r}, expected {wanted!r}")
    if wanted == SCHEDULED:
        # A time can look right in the form and be saved as midnight.
        now = tab.js("const p = await popup(); for (let i = 0; i < 25 && shownTime(p) !== wanted; i++) await S(200); return shownTime(p);", wanted=v.shown_when)
        if now != v.shown_when:
            fail(f"it is scheduled for {now!r}, expected {v.shown_when!r}")
    tab.close()


def set_playlist(tab, v):
    if tab.js('return text(document.querySelector("ytcp-video-metadata-playlists"));') == (v.playlist or NO_PLAYLIST):
        return
    tab.js("""const t0 = performance.now(); const t = document.querySelector("ytcp-video-metadata-playlists").querySelector("ytcp-dropdown-trigger, ytcp-text-dropdown-trigger");
        (t.querySelector("[role=button], button") || t).click();
        const picker = await until("playlist picker", () => [...document.querySelectorAll("ytcp-playlist-dialog tp-yt-paper-dialog")].find(vis));
        const rows = () => [...picker.querySelectorAll("ytcp-checkbox-lit")].map(c => ({name: text(c.closest("label, li") || c), box: c.querySelector("[role=checkbox]")}));
        // Lists load late; one that isn't there yet would be created a second time.
        for (let seen = 0, same = 0; same < 10;) { await S(200); const n = rows().length; same = n && n === seen ? same + 1 : 0; seen = n; if (performance.now() - t0 > 20000) throw new Error("playlists did not load"); }
        const on = r => r.box.getAttribute("aria-checked") === "true";
        if (name && !rows().some(r => r.name === name)) {
          if (!create) throw new Error(`no playlist "${name}"; there are: ` + rows().map(r => r.name).join(", "));
          press([...picker.querySelectorAll(".new-playlist-button")].find(vis));
          (await until("new playlist menu", () => [...document.querySelectorAll("tp-yt-paper-item[test-id=new_playlist]")].find(vis))).click();
          const d = await until("new playlist form", () => [...document.querySelectorAll("ytcp-playlist-creation-dialog")].find(vis)); await S(800);
          if (!/공개 상태\\n+공개\\n/.test(d.innerText)) throw new Error("new playlist would not be public");
          await type(d.querySelector("#textbox"), name);
          press(await until("create button", () => [...d.querySelectorAll("#create-button")].find(b => vis(b) && b.getAttribute("aria-disabled") === "false")));
          // The form's outer element keeps its size once closed; its button doesn't.
          await until("the new playlist", () => ![...d.querySelectorAll("#create-button")].some(vis) && rows().some(r => r.name === name)); await S(800);
        }
        for (const r of rows()) if (on(r) !== (r.name === name)) { r.box.click(); await S(300); }
        const chosen = rows().filter(on).map(r => r.name).join(", ");
        if (chosen !== (name || "")) throw new Error("playlists selected: " + chosen);
        press([...picker.querySelectorAll(".done-button")].find(vis)); await S(800);""", name=v.playlist, create=v.new_playlist)


def fill(v):
    if problems := v.problems():
        fail("; ".join(problems))
    tab = edit_page(v)
    tab.js("""for (const [box, value] of [["#title-textarea", title], ["#description-textarea", description]]) {
          const b = document.querySelector(box + " #textbox"); if (text(b) !== value) await type(b, value); }
        for (const n of radios) { const r = radio(n); if (!r) throw new Error("no option " + n);
          if (r.getAttribute("aria-checked") !== "true") { r.click(); await S(300); } }
        const have = [...document.querySelectorAll("#tags-container ytcp-chip")].map(text); const add = tags.filter(t => !have.includes(t));
        if (add.length) { const i = document.querySelector("#tags-container input#text-input"); i.focus(); i.value = add.join(",") + ",";
          i.dispatchEvent(new Event("input", {bubbles: true}));
          for (const k of ["keydown", "keypress", "keyup"]) i.dispatchEvent(new KeyboardEvent(k, {key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true}));
          await S(800); }""",
        title=v.title, description=v.description, radios=list(v.radios.values()), tags=v.tags)
    new_thumb = not (v.thumb_recorded() and thumb_ok(tab, v)[0])
    if new_thumb:
        tab.load(v.thumb)
        tab.js("""const src = () => [...document.querySelectorAll("ytcp-thumbnail-uploader img")].find(x => x.naturalWidth)?.src; const before = src();
            drop(await until("thumbnail input", () => document.querySelector("ytcp-thumbnail-uploader input[type=file]"), 5000), name, mime);
            await until("new thumbnail", () => src() && src() !== before && document.querySelector("ytcp-thumbnail-uploader").className.includes("Selected"));""",
            name=v.thumb.name, mime="image/png" if v.thumb.suffix.lower() == ".png" else "image/jpeg")
    set_playlist(tab, v)
    print(saved := tab.js("return await save();"))
    if new_thumb and saved != "saved":
        fail("the new thumbnail was not saved")
    tab.close()
    compare(v, thumb_sent=True)
    v.record_thumb()


# YouTube keeps a 320x180 copy. On two videos the right thumbnail scored 8 and 10, the other one's over 80.
THUMB_LIMIT = 15


def need_thumb(v):
    if not v.thumb.is_file():
        fail(f"missing {v.thumb}")


def thumb_ok(tab, v):
    """Whether the saved thumbnail is ours, and the largest difference found (None: no custom one).

    Compares 5x5 tiles, since one mean over a mostly dark frame hides a changed drawing.
    A small change still passes, which is why the file sent is recorded too.
    """
    data = tab.js("""if (!document.querySelector("ytcp-thumbnail-uploader").className.includes("Selected")) return null;
        const find = () => [...document.querySelectorAll("ytcp-thumbnail-uploader img")].find(x => x.naturalWidth);
        const i = await until("", find, 5000).catch(() => null); if (!i) return null;
        const b = await (await fetch(i.src)).blob(); return await new Promise(ok => { const f = new FileReader(); f.onload = () => ok(f.result.split(",")[1]); f.readAsDataURL(b); });""")
    if not data:
        return False, None
    width, height, size = 80, 45, 5

    def pixels(path):
        # Without the outer 2%, whose edges the two scalings treat differently.
        r = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-vf", f"format=rgb24,scale=1280:720,crop=1228:692:26:14,scale={width}:{height}:flags=area", "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True)
        return r.stdout if r.returncode == 0 else fail(f"ffmpeg: {r.stderr.decode().strip()}")

    with tempfile.NamedTemporaryFile(suffix=".jpg") as f:
        f.write(base64.b64decode(data))
        f.flush()
        saved = pixels(f.name)
    ours = pixels(v.thumb)

    def tile(top, left):
        at = [(y * width + x) * 3 + c for y in range(top, top + size) for x in range(left, left + size) for c in range(3)]
        return sum(abs(saved[i] - ours[i]) for i in at) / len(at)

    worst = max(tile(y, x) for y in range(0, height, size) for x in range(0, width, size))
    return worst <= THUMB_LIMIT, worst


def compare(v, thumb_sent=False):
    """Reload the video's page and compare. Returns its visibility, and when it goes public if scheduled."""
    need_thumb(v)
    tab = edit_page(v)
    got = tab.js("""const v = s => text(document.querySelector(s));
        return {title: v("#title-textarea #textbox"), description: v("#description-textarea #textbox"), playlist: v("ytcp-video-metadata-playlists"), visibility: visibility(),
          tags: [...document.querySelectorAll("#tags-container ytcp-chip")].map(text),
          radios: Object.fromEntries(Object.entries(radios).map(([k, n]) => [k, radio(n)?.getAttribute("aria-checked") === "true"]))};""", radios=v.radios)
    same_thumb, diff = thumb_ok(tab, v)
    results = {
        "title": got["title"] == v.title,
        "description": got["description"] == v.description,
        "tags": sorted(got["tags"]) == sorted(v.tags),
        "playlist": got["playlist"] == (v.playlist or NO_PLAYLIST),
        "thumbnail": same_thumb and (thumb_sent or v.thumb_recorded()),
        **got["radios"],
    }
    for name, ok in results.items():
        print(f"{'ok  ' if ok else 'DIFF'} {name}" + (f" (difference {diff:.1f})" if name == "thumbnail" and diff is not None else ""))
    when = ""
    if got["visibility"] == SCHEDULED:
        when = tab.js('const p = await popup(); await until("scheduled time", () => shownTime(p)); await S(1000); return shownTime(p);')
    print(f"Visibility: {got['visibility']} {when}".rstrip())
    if not all(results.values()):
        fail("YouTube doesn't match the JSON; the tab is left open")
    tab.close()
    return got["visibility"], when


def verify(v):
    state, when = compare(v)
    if state == SCHEDULED and v.when and when != v.shown_when:
        fail(f"it is scheduled for {when}, not {v.shown_when}")


def schedule(v):
    if not v.when:
        fail('no "publish_at" in the JSON')
    if v.when < datetime.now() + timedelta(hours=1):
        fail(f"{v.when} is less than an hour away, or past")
    state, when = compare(v)
    if state not in (PRIVATE, SCHEDULED):
        fail(f"visibility is {state!r}, expected {PRIVATE!r} or {SCHEDULED!r}")
    if when != v.shown_when:
        tab = edit_page(v)
        # Typed dates and times can show in the form without being taken: pick both from their lists.
        tab.js("""const p = await popup(); await S(800); const d = () => p.querySelector("#datepicker-trigger");
            if (!vis(d())) { press(p.querySelector("#second-container-expand-button")); await until("schedule form", () => vis(d())); await S(800); }
            (d().querySelector("ytcp-dropdown-trigger") || d()).click();
            const months = () => [...document.querySelectorAll("ytcp-date-picker .calendar-month")]; await until("calendar", () => months().length); await S(800);
            const m = months().find(m => m.textContent.trim().startsWith(month)); if (!m) throw new Error(`the calendar has no ${month}`);
            const cell = [...m.querySelectorAll(".calendar-day")].find(e => e.textContent.trim() === day && !/invisible|disabled/.test(e.className)); if (!cell) throw new Error(`cannot pick ${month} ${day}`);
            cell.click(); await S(1000);
            const t = p.querySelector("#time-of-day-container input"); t.focus(); t.click();
            (await until("time list", () => [...document.querySelectorAll("tp-yt-paper-item")].filter(vis).find(e => e.textContent.trim() === clock))).click(); await S(1000);
            if (shownTime(p) !== wanted) throw new Error("the form reads: " + shownTime(p));
            await closePopup(p); if (await save() !== "saved") throw new Error("the schedule was not saved");""",
            month=v.month, day=str(v.when.day), clock=v.clock, wanted=v.shown_when)
        require_visibility(v, SCHEDULED)
        tab.close()
    print(f"Goes public {v.when:%Y-%m-%d %H:%M}, this computer's time zone\nhttps://youtu.be/{v.video_id()}")


def publish(v):
    if v.when and v.when > datetime.now():
        fail(f'"publish_at" is {v.when}: run schedule, or take it out of the JSON to publish now')
    state, _ = compare(v)
    if state == PRIVATE:
        tab = edit_page(v)
        tab.js("""if (!document.querySelector("#badge-hd")?.className.includes("BadgeHdProcessed")) throw new Error("YouTube is still processing the HD version; try again in a few minutes");
            const p = await popup();
            const r = await until("public option", () => [...document.querySelectorAll("tp-yt-paper-radio-button[name=PUBLIC]")].find(vis)); r.click(); await S(800);
            if (r.getAttribute("aria-checked") !== "true") throw new Error("could not select public");
            await closePopup(p); if (await save() !== "saved") throw new Error("the change to public was not saved");""")
        require_visibility(v, PUBLIC)
        tab.close()
    elif state != PUBLIC:
        fail(f"visibility is {state!r}, expected {PRIVATE!r}; set it to private in Studio first")
    link = f"https://youtu.be/{v.video_id()}"
    for _ in range(10):
        try:
            with urllib.request.urlopen(f"https://www.youtube.com/oembed?format=json&url={link}", timeout=10) as r:
                print(f"Public as \"{json.load(r)['title']}\"\n{link}")
                return
        except OSError:
            time.sleep(3)
    fail("saved as public, but YouTube doesn't show it to signed-out viewers yet")


COMMANDS = {"check": check, "upload": upload, "fill": fill, "verify": verify, "schedule": schedule, "publish": publish}

if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in COMMANDS:
        sys.exit(__doc__)
    lock = open(__file__)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        fail("another run is still going")
    COMMANDS[sys.argv[1]](Video(sys.argv[2]))
