#!/bin/zsh
# Drive the user's own (logged-in) Google Chrome through Apple Events.
set -u

usage() {
  cat >&2 <<'EOF'
usage: chrome.sh tabs                          list tabs: <tab id> TAB <window id> TAB <url> TAB <title>
       chrome.sh open [-w <window id>] <url>   new tab in that window (default: the front normal
                                               window), wait for load, print its id
       chrome.sh go -t <id> <url>              navigate a tab, wait for load, print the final URL
       chrome.sh js [-t <tab>] [<file> | -]    run JS from a file or stdin (default), print its value
       chrome.sh close -t <id>
<id> is a tab id from `open` or `tabs`; <window id> is column 2 of `tabs`.
For js, <tab> may also be a URL substring (first match); without -t, js uses
the active tab of the front window.
EOF
  exit 2
}

# Playwright launches the same Chrome binary with --user-data-dir, and `tell application
# "Google Chrome"` may then address that logged-out instance. Pick the user's by PID instead.
chrome_pid() {
  if [[ -n ${CHROME_PID:-} ]]; then print -r -- $CHROME_PID; return; fi
  ps -axo pid=,command= \
    | grep -E '^ *[0-9]+ .*/Google Chrome\.app/Contents/MacOS/Google Chrome( |$)' \
    | grep -v -- '--user-data-dir' \
    | awk '{print $1; exit}'
}

(( $# )) || usage
cmd=$1; shift
tab="" arg=""
case $cmd in
  tabs) (( $# == 0 )) || usage ;;
  open)
    # Windows can be different Chrome profiles with different logins.
    if [[ ${1:-} == -w ]]; then
      [[ ${2:-} == <-> ]] || usage
      tab=$2; shift 2
    fi
    (( $# == 1 )) || usage; arg=$1 ;;
  go|js|close)
    if [[ ${1:-} == -t ]]; then
      (( $# >= 2 )) || usage
      tab=$2; shift 2
    fi
    case $cmd in
      # Navigating or closing by URL substring could hit one of the user's own tabs first.
      go)    [[ $tab == <-> ]] && (( $# == 1 )) || usage; arg=$1 ;;
      close) [[ $tab == <-> ]] && (( $# == 0 )) || usage ;;
      js)    (( $# <= 1 )) || usage; arg=${1:--} ;;
    esac ;;
  *) usage ;;
esac

pid=$(chrome_pid)
if [[ -z $pid ]]; then
  print -u2 "chrome.sh: the user's Google Chrome is not running (set CHROME_PID to override)"
  exit 1
fi

# JS goes to osascript as a file path, so nothing in it needs quoting.
if [[ $cmd == js && $arg == - ]]; then
  tmp=$(mktemp -t chrome-js) || exit 1
  trap 'rm -f "$tmp"' EXIT
  cat > "$tmp"
  arg=$tmp
fi
if [[ $cmd == js && ! -r $arg ]]; then
  print -u2 "chrome.sh: cannot read $arg"
  exit 1
fi

osascript -l JavaScript - "$pid" "$cmd" "$tab" "$arg" <<'JXA'
function run(argv) {
  const [pid, cmd, sel, arg] = argv;

  // Raw Apple Events, not JXA's Application(pid): with several Chromes running, that can
  // send everything to another one (Playwright's) and report its windows, usually none.
  // The four-letter codes are from Chrome's scripting.sdef.
  const D = $.NSAppleEventDescriptor;
  const code = s => [...s].reduce((n, c) => n * 256 + c.charCodeAt(0), 0);
  const type = s => D.descriptorWithTypeCode(code(s));
  const text = s => D.descriptorWithString(s);
  const target = D.descriptorWithProcessIdentifier(Number(pid));

  function record(fields, as) {
    const r = D.recordDescriptor;
    for (const k in fields) r.setDescriptorForKeyword(fields[k], code(k));
    return as ? r.coerceToDescriptorType(code(as)) : r;
  }
  function send(event, params) {
    const e = D.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(
      code(event.slice(0, 4)), code(event.slice(4)), target, -1, 0);
    for (const k in params) e.setParamDescriptorForKeyword(params[k], code(k));
    const err = $(); // a Ref() here segfaults when read
    const reply = e.sendEventWithOptionsTimeoutError(3 /* wait for reply */, 60, err);
    if (reply.isNil()) {
      const n = Number(err.code); // JXA hands NSInteger back as a string
      if (n === -1743) throw new Error("Not authorized to send Apple events to Chrome");
      if (n === -600) throw new Error("no running app with pid " + pid);
      throw new Error(err.localizedDescription.js);
    }
    const n = reply.paramDescriptorForKeyword(code("errn"));
    if (!n.isNil() && n.int32Value !== 0) {
      const msg = reply.paramDescriptorForKeyword(code("errs"));
      throw new Error((msg.isNil() ? "Chrome returned an error" : msg.stringValue.js) + " (" + n.int32Value + ")");
    }
    return value(reply.paramDescriptorForKeyword(code("----")));
  }
  function value(d) {
    if (d.isNil() || [code("null"), code("type")].includes(d.descriptorType)) return undefined; // "type" is missing value
    if (d.descriptorType === code("list")) {
      const out = [];
      for (let i = 1; i <= d.numberOfItems; i++) out.push(value(d.descriptorAtIndex(i)));
      return out;
    }
    // An object, e.g. the tab that "make new tab" returns: its id.
    if (d.descriptorType === code("obj ")) return value(d.coerceToDescriptorType(code("reco")).descriptorForKeyword(code("seld")));
    return d.stringValue.js; // booleans become "true" / "false"
  }

  const app = D.nullDescriptor;
  const object = (cls, from, form, key) =>
    record({ want: type(cls), from: from, form: D.descriptorWithEnumCode(code(form)), seld: key }, "obj ");
  const every = (cls, from) => object(cls, from, "indx", D.descriptorWithDescriptorTypeData(code("abso"), type("all ").data));
  const byId = (cls, from, id) => object(cls, from, "ID  ", text(id));
  const prop = (o, name) => object("prop", o, "prop", type(name));
  const get = (o, name) => send("coregetd", { "----": prop(o, name) });

  const windows = every("cwin", app), allTabs = every("CrTb", windows);
  const windowById = id => byId("cwin", app, id);
  const activeTab = w => byId("CrTb", w, get(prop(w, "acTa"), "ID  "));

  // Each column is its own event. If a tab opens, closes or moves in between, they no
  // longer line up and an id gets another tab's URL or window, so read until nothing moved.
  function tabs() {
    const layout = () => [get(windows, "ID  "), get(allTabs, "ID  ")];
    let before = layout();
    for (let n = 0; n < 50; n++) {
      const urls = get(allTabs, "URL "), titles = get(allTabs, "pnam"), after = layout();
      if (JSON.stringify(before) === JSON.stringify(after))
        return after[1].flatMap((ids, i) => ids.map((id, j) => ({ id, wid: after[0][i], url: urls[i][j], title: titles[i][j] })));
      before = after;
      delay(0.05);
    }
    throw new Error("Chrome's tabs kept changing while they were being read; try again");
  }

  function find(sel) {
    if (!sel) {
      const wids = get(windows, "ID  ");
      if (wids.length === 0) throw new Error("no Chrome window is open");
      return activeTab(windowById(wids[0]));
    }
    const isId = /^\d+$/.test(sel);
    const t = tabs().find(t => isId ? t.id === sel : t.url.includes(sel));
    if (t) return byId("CrTb", windowById(t.wid), t.id);
    throw new Error("no tab matches " + JSON.stringify(sel));
  }

  const setUrl = (t, url) => send("coresetd", { "----": prop(t, "URL "), data: text(url) });

  function waitLoad(t) {
    const end = Date.now() + 30000;
    delay(0.3); // the navigation may not have flipped `loading` yet
    while (get(t, "ldng") === "true") {
      if (Date.now() > end) throw new Error("timed out after 30s waiting for the page to load");
      delay(0.25);
    }
  }

  switch (cmd) {
    case "tabs":
      return tabs().map(t => [t.id, t.wid, t.url, t.title].join("\t")).join("\n");
    case "open": {
      let t;
      const wids = get(windows, "ID  ");
      if (sel && !wids.includes(sel)) throw new Error("no window with id " + sel);
      // An incognito window has none of the user's logins.
      const wid = sel || wids.find(id => get(windowById(id), "mode") === "normal");
      if (wid) {
        const w = windowById(wid);
        // Use the id Chrome answers with: another caller's tab may be the last one by now.
        const id = send("corecrel", {
          kocl: type("CrTb"),
          insh: record({ kobj: w, kpos: D.descriptorWithEnumCode(code("end ")) }, "insl"),
          prdt: record({ "URL ": text(arg) }),
        });
        t = byId("CrTb", w, id);
      } else {
        const w = windowById(send("corecrel", { kocl: type("cwin") }));
        // Its first tab, not the active one: another caller may have added a tab here already.
        t = byId("CrTb", w, get(every("CrTb", w), "ID  ")[0]);
        setUrl(t, arg);
      }
      waitLoad(t);
      return get(t, "ID  ");
    }
    case "go": {
      const t = find(sel);
      setUrl(t, arg);
      waitLoad(t);
      return get(t, "URL ");
    }
    case "close":
      send("coreclos", { "----": find(sel) });
      return "";
    case "js": {
      const source = $.NSString.stringWithContentsOfFileEncodingError(arg, $.NSUTF8StringEncoding, null);
      if (source.isNil()) throw new Error("cannot read " + arg + " as UTF-8");
      const t = find(sel);
      const execute = js => send("CrSuExJa", { "----": t, JvSc: text(js) });
      // Chrome turns a thrown exception into an empty result and a Promise into {}.
      // Direct eval keeps the caller's const/let local to this call, catches errors,
      // and parks a Promise's outcome on window so later calls can collect it.
      // Wrapper names are __-prefixed so a top-level `var` in the caller's code can't clash.
      const raw = execute(`(() => {
        const __err = e => e && e.message ? e.name + ": " + e.message : String(e);
        const __val = x => {
          try {
            return { ok: true, out: x === undefined || x === null ? "" : typeof x === "string" ? x : JSON.stringify(x) };
          } catch (e) {
            return { ok: false, out: "the code ran, but its value could not be turned into JSON: " + __err(e) };
          }
        };
        let __v;
        try { __v = eval(${JSON.stringify(source.js)}); }
        catch (e) { return JSON.stringify({ ok: false, out: "page JS threw: " + __err(e) }); }
        if (__v && typeof __v.then === "function") {
          const __box = window.__chromeSh = window.__chromeSh || {};
          const __id = Math.random().toString(36).slice(2);
          __box[__id] = null;
          Promise.resolve(__v).then(r => { __box[__id] = __val(r); },
                                    e => { __box[__id] = { ok: false, out: "page JS threw: " + __err(e) }; });
          return JSON.stringify({ pending: __id });
        }
        return JSON.stringify(__val(__v));
      })()`);
      // chrome:// pages and the PDF viewer refuse scripts and give back nothing.
      if (typeof raw !== "string") throw new Error("Chrome returned no result; this page may not accept scripts");
      let done = JSON.parse(raw);
      if (done.pending) {
        const key = JSON.stringify(done.pending), end = Date.now() + 60000;
        for (;;) {
          const s = execute(
            `(() => { const b = window.__chromeSh; if (!b || !(${key} in b)) return "gone";
               const r = b[${key}]; if (!r) return "wait"; delete b[${key}]; return JSON.stringify(r); })()`);
          if (typeof s !== "string" || s === "gone") throw new Error("the page navigated away before the Promise settled");
          if (s !== "wait") { done = JSON.parse(s); break; }
          if (Date.now() > end) throw new Error("timed out after 60s waiting for the Promise");
          delay(0.2);
        }
      }
      if (!done.ok) throw new Error(done.out);
      return done.out;
    }
  }
}
JXA
