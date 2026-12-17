#!/usr/bin/env bash
# snotify-remote-test.sh - the remote link end to end (docs/remote.md): a
# resident Snotify from APP, with a state dir and a settings domain of its own,
# links to HOST over ssh; a post made on HOST with `banners remote` must arrive
# here as a history file with remote.host and a banner (one real banner shows).
#
# Usage: scripts/snotify-remote-test.sh HOST [APP]   (or: just test-remote HOST)
#        APP defaults to dist/Snotify.app (`just test-app` builds it)
#
# Nothing installed is touched on either side: the hosts list goes into a
# throwaway defaults domain rather than through `snotify config remote add`,
# which would write the LaunchAgent, and the post on HOST runs a copy of
# linux/snotify-app with its own XDG_STATE_HOME and XDG_CONFIG_HOME. Its
# XDG_RUNTIME_DIR is the real one, since that is where ssh -R puts the socket.
# The exception is step 5: the catch-up on reconnect reads HOST's installed
# snotify, so that step posts through it while no Mac is linked (one file in
# HOST's real history, deleted at the end) and needs this branch installed
# there (`just linux install --host HOST`).
set -euo pipefail

host=${1:-}
[[ -n $host ]] || { sed -n '7,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
app=${2:-$repo/dist/Snotify.app}
bin=$app/Contents/MacOS/Snotify
[[ -x $bin ]] || { echo "no app at $app; just test-app builds one" >&2; exit 1; }

fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }

# The local socket's path must fit sockaddr_un's 104 bytes.
t=$(mktemp -d "${TMPDIR:-/tmp}/snr.XXXXXX")
suite=org.lonkar.snotify.remote-test.$$
export XDG_STATE_HOME=$t/state SNOTIFY_DEFAULTS_SUITE=$suite
rdir=""
pid=""
kept=""
cleanup() {
  if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  defaults delete "$suite" >/dev/null 2>&1 || true
  [[ -n $rdir ]] && ssh -o BatchMode=yes "$host" "rm -rf '$rdir'" >/dev/null 2>&1
  [[ -n $kept ]] && ssh -o BatchMode=yes "$host" "rm -f '$kept'" >/dev/null 2>&1
  rm -rf "$t"
}
trap cleanup EXIT

ssh -o BatchMode=yes -o ConnectTimeout=10 "$host" true || fail "cannot reach $host"
defaults write "$suite" remote -array "$host"
"$bin" --resident >"$t/resident.log" 2>&1 &
pid=$!

state_file=$XDG_STATE_HOME/snotify/remote/$host.state
state=""
for _ in $(seq 1 40); do
  state=$(cat "$state_file" 2>/dev/null || true)
  [[ $state == connected || $state == down:* ]] && break
  sleep 0.5
done
[[ $state == connected ]] || fail "the link to $host is not up: ${state:-no state file}; $(tail -3 "$t/resident.log")"
echo "1 ok: the resident instance linked to $host"

rdir=$(ssh -o BatchMode=yes "$host" 'mktemp -d "${TMPDIR:-/tmp}/snotify-remote.XXXXXX"')
scp -q -o BatchMode=yes "$repo/linux/snotify-app" "$host:$rdir/snotify-app"
title="Remote test $$"
ssh -o BatchMode=yes "$host" "cd '$rdir' && export XDG_STATE_HOME='$rdir/state' XDG_CONFIG_HOME='$rdir/config' &&
  python3 snotify-app config banners remote >/dev/null &&
  python3 snotify-app --title '$title' --body 'over the ssh link' --from remote-test &&
  sed -n 's/^status: //p' state/snotify/history/*.md" > "$t/remote-status" || fail "the post on $host failed"
grep -q "posted to " "$t/remote-status" || fail "$host did not hand the post over: $(cat "$t/remote-status")"
echo "2 ok: $host handed the post to this Mac ($(tr -d '"' < "$t/remote-status"))"

hist=$XDG_STATE_HOME/snotify/history
got=""
for _ in $(seq 1 20); do
  got=$(grep -l "^title: \"$title\"$" "$hist"/*.md 2>/dev/null || true)
  [[ -n $got ]] && grep -q '^status: "posted"$' "$got" && break
  sleep 0.5
done
[[ -n $got ]] || fail "no history file here for the post"
# sender.host is a "  host:" line too, so look under remote: only
grep -A4 '^remote:$' "$got" | grep -q "^  host: \"$host\"$" || fail "the copy here has no remote.host: $(grep -A3 '^remote:' "$got")"
grep -q '^  received: ' "$got" || fail "the copy here has no remote.received"
grep -q '^status: "posted"$' "$got" || fail "the banner here was not posted: $(grep ^status "$got")"
echo "3 ok: the post is in this Mac's history with remote.host and its banner went up"

# 4. a SIGTERM, as launchd's bootout sends, takes the ssh down with the app
kill "$pid"; wait "$pid" 2>/dev/null || true; pid=""
sleep 0.5
if pgrep -f "ssh .*-R .*$t/state/snotify/remote/" >/dev/null; then
  pkill -f "ssh .*-R .*$t/state/snotify/remote/" || true
  fail "the ssh forward outlived the resident instance"
fi
echo "4 ok: SIGTERM stops the ssh forward with the app"

# 5. a post made while no Mac is linked comes over on the next connect, quietly
title5="Remote catch-up $$"
kept=$(ssh -o BatchMode=yes "$host" "s=\$(command -v snotify || printf '%s' \"\$HOME/.local/bin/snotify\");
  \"\$s\" --title '$title5' --body 'while the link was down' --from remote-test >/dev/null 2>&1 || true;
  \"\$s\" history --since 10m --limit 0 --paths | while IFS= read -r p; do grep -l '^title: \"$title5\"\$' \"\$p\" || true; done")
[[ -n $kept ]] || fail "$host kept no history file for the post made with no Mac linked"
"$bin" --resident >"$t/resident.log" 2>&1 &
pid=$!
got=""
for _ in $(seq 1 60); do
  got=$(grep -l "^title: \"$title5\"$" "$hist"/*.md 2>/dev/null || true)
  [[ -n $got ]] && break
  sleep 0.5
done
[[ -n $got ]] || fail "the catch-up did not copy the post over: $(cat "$XDG_STATE_HOME/snotify/remote/$host.state" 2>/dev/null); $(tail -3 "$t/resident.log")"
grep -q '^  catchup: "true"$' "$got" || fail "the copy is not marked remote.catchup"
grep -q '^status: "kept: copied on reconnect"$' "$got" || fail "a catch-up copy got a banner: $(grep ^status "$got")"
echo "5 ok: the post made while the link was down came over on reconnect, without a banner"
echo "all ok"
