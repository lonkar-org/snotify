#!/usr/bin/env bash
# snotify-linux-app-test.sh - exercise linux/snotify-app the way
# snotify-app-test.sh exercises Snotify.app: the history file a post writes,
# the group replacement, the history, icons and config subcommands, the
# retention, and, where a display can be reached, the banner through the
# daemon and the windows rendered to PNGs. Nothing on the machine is touched:
# the state goes to a temporary XDG_STATE_HOME and the settings to a
# temporary XDG_CONFIG_HOME, and a daemon this run started is stopped at the end.
#
# Usage: scripts/snotify-linux-app-test.sh [APP]   (default linux/snotify-app; or: just linux test)
#
# Headless (CI, a server), the post goes to notify-send or records a failed
# status, which the first step accepts, and the window steps are skipped and
# say so. Exit 1 on the first step that does not hold.
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
app=${1:-$here/../linux/snotify-app}
[[ -x $app ]] || { echo "no app at $app" >&2; exit 1; }

t=$(mktemp -d)
export XDG_STATE_HOME=$t/state XDG_CONFIG_HOME=$t/config
hist=$XDG_STATE_HOME/snotify/history
cleanup() {
  # a daemon started by these posts carries this run's state dir; stop it
  if [[ $("$app" --ping 2>/dev/null || true) == "$XDG_STATE_HOME/snotify" ]]; then "$app" --quit >/dev/null 2>&1 || true; fi
  rm -rf "$t"
}
trap cleanup EXIT

fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }
snotify() { timeout 40 "$app" "$@"; }

# The daemon on the bus serves whoever posts, with the settings and state it
# started with; an installed one would read the real config. So the posts
# below go to a daemon of this run's own, started with this environment, and
# the installed one comes back by activation on the next real post.
rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
"$app" --quit >/dev/null 2>&1 || true
if [[ -n ${WAYLAND_DISPLAY:-} || -n ${DISPLAY:-} ]] || ls "$rt"/wayland-* >/dev/null 2>&1; then
  setsid "$app" --daemon >/dev/null 2>&1 < /dev/null &
  for _ in $(seq 1 40); do [[ $("$app" --ping 2>/dev/null || true) == "$XDG_STATE_HOME/snotify" ]] && break; sleep 0.25; done
fi

# 1. a post
snotify --title "Test one" --body "the body" --from tester --icon fa-rocket --color orange \
  --meta run=1 --info-md $'# Info\n\nSome *text*.' --on-click "true" >/dev/null || rc=$?
first=$(find "$hist" -name '*.md' 2>/dev/null | sort | head -1)
[[ -n $first ]] || fail "no history file after a post (exit ${rc:-0})"
grep -q '^title: "Test one"$' "$first" || fail "no title in $first"
grep -q '^body: "the body"$' "$first" || fail "no body in $first"
grep -q '^from: "tester"$' "$first" || fail "no from in $first"
grep -q '^  run: "1"$' "$first" || fail "no meta.run in $first"
grep -q '^  process: ' "$first" || fail "no sender.process in $first"
grep -q '^status: "\(posted\|posted via desktop\|posted via notify-send\|failed: .*\)"$' "$first" || fail "no status in $first: $(grep ^status "$first")"
grep -q '^Some \*text\*\.$' "$first" || fail "the Info Markdown is not the body of $first"
echo "1 ok: a post writes one Markdown file with the metadata as frontmatter"

# 2. a group
snotify --title "Grouped one" --group g1 >/dev/null 2>&1 || true
sleep 0.2
snotify --title "Grouped two" --group g1 >/dev/null 2>&1 || true
one=$(grep -l '^title: "Grouped one"$' "$hist"/*.md)
two=$(grep -l '^title: "Grouped two"$' "$hist"/*.md)
grep -q "^  replaced_by: \"$(basename "$two")\"$" "$one" || fail "the first grouped entry does not record the second"
echo "2 ok: a repeat with the same group is recorded as replacing the earlier one"

# 3. history
out=$(snotify history)
[[ $out == *"Test one"* && $out == *"Grouped two"* ]] || fail "history does not list the posts: $out"
[[ $(snotify history "the body" | wc -l) -eq 1 ]] || fail "a word search did not narrow to one"
[[ $(snotify history from:tester | wc -l) -eq 1 ]] || fail "from:tester did not narrow to one"
[[ $(snotify history run:1 | wc -l) -eq 1 ]] || fail "run:1 did not match meta.run"
[[ $(snotify history --limit 1 | wc -l) -eq 1 ]] || fail "--limit 1 gave more than one"
snotify history --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert len(d)==3 and d[0]["title"], d' || fail "--json is not three entries"
[[ $(snotify history --paths | head -1) == "$hist/"* ]] || fail "--paths are not paths"
[[ $(snotify history --since 2000-01-01 | wc -l) -eq 3 ]] || fail "--since a date lost entries"
snotify history --since 1x >/dev/null 2>&1 && fail "a bad --since was accepted"
echo "3 ok: history lists, searches by word and by key, limits and prints json"

# 4. icons
snotify icons rocket | grep -q 'fa-rocket' || fail "icons rocket does not list fa-rocket"
snotify icons fa-rocket --png "$t/glyph.png" --color red >/dev/null || fail "icons --png failed"
[[ $(head -c 8 "$t/glyph.png" | od -An -c | tr -d ' \n') == *PNG* ]] || fail "glyph.png is not a PNG"
count() { find "$hist" -name '*.md' | wc -l; }
n=$(count)
snotify --title x --icon no-such-glyph-xyz >/dev/null 2>&1 && fail "an unknown glyph was accepted"
snotify --title x --color notacolour >/dev/null 2>&1 && fail "an unknown colour was accepted"
[[ $(count) -eq "$n" ]] || fail "a refused post still wrote a file"
echo "4 ok: icons search and render; an unknown glyph or colour is refused before posting"

# 5. config
[[ $(snotify config retention) == 90 ]] || fail "retention default is not 90"
[[ $(snotify config retention 7) == "retention: 7" ]] || fail "setting retention did not echo"
[[ $(snotify config retention) == 7 ]] || fail "retention did not stick"
[[ $(snotify config retention forever) == "retention: forever" ]] || fail "forever not accepted"
[[ $(snotify config duration 3) == "duration: 3" ]] || fail "duration not set"
[[ $(snotify config position bottom-left) == "position: bottom-left" ]] || fail "position not set"
snotify config position middle >/dev/null 2>&1 && fail "a bad position was accepted"
[[ $(snotify config banners) == auto ]] || fail "banners default is not auto"
snotify config banners panel >/dev/null 2>&1 && fail "a bad banners value was accepted"
[[ $(snotify config menubar yes) == "menubar: on" ]] || fail "menubar yes is not on"
[[ $(snotify config menubar off) == "menubar: off" ]] || fail "menubar off did not stick"
snotify config dock on >/dev/null 2>&1 && fail "dock is not a setting here"
[[ $(snotify config | wc -l) -eq 5 ]] || fail "config does not list five settings"
snotify config retention 30 >/dev/null
echo "5 ok: config reads and writes the settings in the test directory"

# 6. retention
old=$hist/2020-01-01T00-00-00.000-abcdef.md
printf -- '---\nid: "old"\ntitle: "Old"\n---\n' > "$old"
snotify --title "Prune trigger" >/dev/null 2>&1 || true
[[ ! -f $old ]] || fail "an entry older than the retention survived a post"
echo "6 ok: an entry older than the retention goes on the next post"

# 7. the banner and the windows, with a display
if [[ -n ${WAYLAND_DISPLAY:-} || -n ${DISPLAY:-} ]] || ls "$rt"/wayland-* >/dev/null 2>&1; then
  status=$(sed -n 's/^status: "\(.*\)"$/\1/p' "$first")
  if [[ $status == posted || $status == "posted via desktop" ]]; then
    echo "7 ok: the banner went through the daemon ($status)"
  else
    echo "7 skipped: the daemon could not draw here ($status)"
  fi
  # 7b. the desktop's own server, when one is on the bus, with the actions
  if gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications \
       -m org.freedesktop.Notifications.GetServerInformation >/dev/null 2>&1; then
    snotify config banners desktop >/dev/null
    snotify --title "Through the desktop" --body "actions and all" --icon fa-bell --color blue >/dev/null || rc=$?
    viad=$(grep -l '^title: "Through the desktop"$' "$hist"/*.md)
    grep -q '^status: "posted via desktop"$' "$viad" || fail "banners desktop did not post through the server: $(grep ^status "$viad")"
    snotify config banners auto >/dev/null
    echo "7b ok: banners desktop posts through org.freedesktop.Notifications"
  else
    echo "7b skipped: no notification server on the bus"
  fi
  # 7c. the tray item, when a panel hosts one
  if gdbus call --session -d org.kde.StatusNotifierWatcher -o /StatusNotifierWatcher \
       -m org.freedesktop.DBus.Properties.Get org.kde.StatusNotifierWatcher IsStatusNotifierHostRegistered 2>/dev/null | grep -q true; then
    snotify config menubar on >/dev/null
    sleep 1
    items=$(gdbus call --session -d org.kde.StatusNotifierWatcher -o /StatusNotifierWatcher \
      -m org.freedesktop.DBus.Properties.Get org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems 2>/dev/null)
    [[ $items == *StatusNotifierItem* ]] || fail "the tray item did not register: $items"
    ours=$(printf '%s' "$items" | grep -o "org.kde.StatusNotifierItem-[0-9]*-1" | tail -1)
    gdbus call --session -d "$ours" -o /MenuBar -m com.canonical.dbusmenu.GetLayout 0 1 '[]' | grep -q 'Open History' || fail "the menu has no Open History"
    gdbus call --session -d "$ours" -o /StatusNotifierItem -m org.freedesktop.DBus.Properties.Get org.kde.StatusNotifierItem ToolTip | grep -q 'open notification' || fail "the tooltip has no count"
    gdbus call --session -d "$ours" -o /StatusNotifierItem -m org.kde.StatusNotifierItem.Activate 0 0 >/dev/null || fail "Activate failed"
    sleep 0.5
    gdbus call --session -d "$ours" -o /StatusNotifierItem -m org.kde.StatusNotifierItem.Activate 0 0 >/dev/null
    [[ $(snotify config | grep '^menubar') == "menubar: on (in the tray)" ]] || fail "config does not say the item is in the tray: $(snotify config | grep ^menubar)"
    snotify config menubar off >/dev/null
    sleep 0.5
    items=$(gdbus call --session -d org.kde.StatusNotifierWatcher -o /StatusNotifierWatcher \
      -m org.freedesktop.DBus.Properties.Get org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems 2>/dev/null)
    [[ $items != *"$ours"* ]] || fail "the tray item stayed after menubar off"
    echo "7c ok: menubar on registers the tray item with its menu and count, off removes it"
  else
    echo "7c skipped: no tray host on this desktop"
  fi
  snotify show --snapshot "$t/window.png" >/dev/null || fail "show --snapshot failed"
  [[ -s $t/window.png ]] || fail "window.png is empty"
  snotify --show-info "$first" --snapshot "$t/info.png" >/dev/null || fail "--show-info --snapshot failed"
  [[ -s $t/info.png ]] || fail "info.png is empty"
  snotify --preview "$t/toasts.png" >/dev/null || fail "--preview failed"
  [[ -s $t/toasts.png ]] || fail "toasts.png is empty"
  echo "8 ok: the history window, the Info window and the banner preview render to PNGs"
else
  echo "7 skipped: no display here"
  echo "8 skipped: no display here"
fi

# 9. remote (docs/remote.md): a post handed to a Mac over a socket, as the
# Mac's ssh -R would put it in XDG_RUNTIME_DIR/snotify. A stand-in listener
# takes the place of the Mac: it reads the name line and the file and
# answers ok. The runtime dir is this run's own, so no real Mac sees these.
run=$t/run
mkdir -p "$run/snotify" && chmod 700 "$run"
listen() { # listen SOCKET OUT: take one post, write it to OUT, answer ok
  python3 - "$1" "$2" <<'PY' &
import os, socket, sys
path, out = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path); s.listen(1); s.settimeout(30)
c, _ = s.accept()
data = b""
while True:
    b = c.recv(65536)
    if not b:
        break
    data += b
open(out, "wb").write(data)
c.sendall(b"ok\n"); c.close(); s.close(); os.unlink(path)
PY
  for _ in $(seq 1 40); do [[ -S $1 ]] && return 0; sleep 0.1; done
  fail "the stand-in Mac did not start listening on $1"
}
remote() { XDG_RUNTIME_DIR=$run WAYLAND_DISPLAY='' DISPLAY='' timeout 20 "$app" "$@"; }
status_of() { sed -n 's/^status: "\(.*\)"$/\1/p' "$(grep -l "^title: \"$1\"$" "$hist"/*.md)"; }

snotify config banners remote >/dev/null
listen "$run/snotify/mac-test.sock" "$t/got"
remote --title "To the Mac" --body "over the socket" --from tester || fail "a remote post exited $?"
wait
[[ $(status_of "To the Mac") == "posted to test" ]] || fail "the remote post's status: $(status_of "To the Mac")"
name=$(basename "$(grep -l '^title: "To the Mac"$' "$hist"/*.md)")
[[ $(head -1 "$t/got") == "$name" ]] || fail "the Mac got $(head -1 "$t/got"), not the name $name"
sed -n 2p "$t/got" | grep -q '^---$' || fail "the file sent does not start with its frontmatter"
grep -q '^title: "To the Mac"$' "$t/got" || fail "the file sent has no title"
echo "9 ok: banners remote hands the history file to the Mac's socket and records it"

# 9b. a socket nobody listens on: kept, exit 0, quiet
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$run/snotify/mac-gone.sock"
out=$(remote --title "Nobody home" 2>&1) || fail "a post with no Mac listening exited non-zero"
[[ -z $out ]] || fail "a post with no Mac listening printed: $out"
[[ $(status_of "Nobody home") == "kept: no Mac connected" ]] || fail "the stale-socket status: $(status_of "Nobody home")"
echo "9b ok: a stale socket is skipped, the post is kept and nothing is printed"

# 9c. auto with no display goes to the Mac when one has put a socket here
snotify config banners auto >/dev/null
rm -f "$run/snotify/mac-gone.sock"
listen "$run/snotify/mac-auto.sock" "$t/got-auto"
remote --title "Auto to the Mac" || fail "an auto remote post exited $?"
wait
[[ $(status_of "Auto to the Mac") == "posted to auto" ]] || fail "auto with no display: $(status_of "Auto to the Mac")"
echo "9c ok: auto with no display and a Mac's socket posts to the Mac"

# 9d. what the Mac's catch-up asks: everything since a timestamp
since=$(sed -n 's/^time: "\(.*\)"$/\1/p' "$(grep -l '^title: "To the Mac"$' "$hist"/*.md)")
n=$(snotify history --since "$since" --paths | wc -l)
[[ $n -ge 3 ]] || fail "--since $since listed $n, not the three remote posts"
[[ -z $(snotify history --since 2999-01-01T00:00:00+00:00 --paths) ]] || fail "--since the future listed something"
echo "9d ok: --since takes a timestamp, which the Mac's catch-up uses"
