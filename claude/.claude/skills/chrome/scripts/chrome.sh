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
  const app = Application(Number(pid));

  function find(sel) {
    if (!sel) {
      if (app.windows.length === 0) throw new Error("no Chrome window is open");
      const t = app.windows[0].activeTab;
      return app.windows[0].tabs.byId(t.id());
    }
    const ids = app.windows.tabs.id(), urls = app.windows.tabs.url(), wids = app.windows.id();
    const byId = /^\d+$/.test(sel);
    for (let i = 0; i < ids.length; i++)
      for (let j = 0; j < ids[i].length; j++)
        if (byId ? String(ids[i][j]) === sel : urls[i][j].includes(sel))
          return app.windows.byId(wids[i]).tabs.byId(ids[i][j]);
    throw new Error("no tab matches " + JSON.stringify(sel));
  }

  function waitLoad(t) {
    const end = Date.now() + 30000;
    delay(0.3); // the navigation may not have flipped `loading` yet
    while (t.loading()) {
      if (Date.now() > end) throw new Error("timed out after 30s waiting for the page to load");
      delay(0.25);
    }
  }

  switch (cmd) {
    case "tabs": {
      const ids = app.windows.tabs.id(), urls = app.windows.tabs.url(), titles = app.windows.tabs.title();
      const wids = app.windows.id();
      const out = [];
      for (let i = 0; i < ids.length; i++)
        for (let j = 0; j < ids[i].length; j++) out.push([ids[i][j], wids[i], urls[i][j], titles[i][j]].join("\t"));
      return out.join("\n");
    }
    case "open": {
      let w, t;
      if (sel) {
        if (!app.windows.id().map(String).includes(sel)) throw new Error("no window with id " + sel);
        w = app.windows.byId(sel); // Chrome window ids are strings; tab ids are numbers
      } else {
        // An incognito window has none of the user's logins.
        const i = app.windows.mode().indexOf("normal");
        if (i < 0) {
          const nw = app.Window().make();
          t = nw.tabs.byId(nw.activeTab.id());
          t.url = arg;
        } else {
          w = app.windows.byId(app.windows[i].id());
        }
      }
      if (!t) {
        w.tabs.push(app.Tab({ url: arg }));
        t = w.tabs.byId(w.tabs[w.tabs.length - 1].id());
      }
      waitLoad(t);
      return String(t.id());
    }
    case "go": {
      const t = find(sel);
      t.url = arg;
      waitLoad(t);
      return t.url();
    }
    case "close":
      find(sel).close();
      return "";
    case "js": {
      const code = $.NSString.stringWithContentsOfFileEncodingError(arg, $.NSUTF8StringEncoding, null);
      if (code.isNil()) throw new Error("cannot read " + arg + " as UTF-8");
      const t = find(sel);
      // Chrome turns a thrown exception into an empty result and a Promise into {}.
      // Direct eval keeps the caller's const/let local to this call, catches errors,
      // and parks a Promise's outcome on window so later calls can collect it.
      // Wrapper names are __-prefixed so a top-level `var` in the caller's code can't clash.
      const raw = t.execute({ javascript: `(() => {
        const __err = e => e && e.message ? e.name + ": " + e.message : String(e);
        const __val = x => {
          try {
            return { ok: true, out: x === undefined || x === null ? "" : typeof x === "string" ? x : JSON.stringify(x) };
          } catch (e) {
            return { ok: false, out: "the code ran, but its value could not be turned into JSON: " + __err(e) };
          }
        };
        let __v;
        try { __v = eval(${JSON.stringify(code.js)}); }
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
      })()` });
      // chrome:// pages and the PDF viewer refuse scripts and give back nothing.
      if (typeof raw !== "string") throw new Error("Chrome returned no result; this page may not accept scripts");
      let done = JSON.parse(raw);
      if (done.pending) {
        const key = JSON.stringify(done.pending), end = Date.now() + 60000;
        for (;;) {
          const s = t.execute({ javascript:
            `(() => { const b = window.__chromeSh; if (!b || !(${key} in b)) return "gone";
               const r = b[${key}]; if (!r) return "wait"; delete b[${key}]; return JSON.stringify(r); })()` });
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
