#!/usr/bin/env bash
# snotify-linux.sh - install, check, remove and test Snotify on Linux: the
# Python app in linux/, the bin/ scripts and the skill, with the daemon's D-Bus
# service file and a desktop entry. Runs on the Linux machine, or from anywhere
# with --host HOST, which rsyncs this checkout to the host and runs the same
# command there over ssh.
#
# Usage: scripts/snotify-linux.sh {install | status | uninstall | test | ci | shot OUT.png} [--host HOST] [--keep]
#        (or: just linux install --host pi)
#   install    copy linux/snotify-app, bin/, skills/ and the Nerd Font to
#              ~/.local/share/snotify; link ~/.local/bin/snotify and
#              snotify-claude and ~/.claude/skills/notify; write the D-Bus
#              service file, so the first post starts the daemon, and a desktop
#              entry, so Snotify is in the menu; stop a running daemon so the
#              next post gets this build; post one banner
#   status     exit 0 when all of that is in place and matches this checkout
#   uninstall  remove all of it and stop the daemon
#   test       scripts/snotify-linux-app-test.sh against this checkout
#   ci         what CI's Ubuntu leg runs: the shellcheck pass, the hook tests,
#              the notify-send fallback of bin/snotify without the app, then test
#   shot OUT   restart the daemon from this checkout, post three sample banners
#              and capture the screen to OUT.png with grim (with --host the PNG
#              is copied back here): the real look, for tuning and the README
#   --host H   do it on H (an ssh destination); --keep leaves the copy there
#
# The banners need python3-gi, gir1.2-gtk-4.0, gir1.2-adw-1,
# gir1.2-gtk4layershell-1.0 and libgtk4-layer-shell0 (apt; the gir package
# does not pull the library in); without them the app still keeps the history
# and posts through notify-send. install names what is missing.
#
# First run 2026-10-21 on compute2, a Raspberry Pi 5 with Debian 13 and labwc.
# Learned there: Debian's shellcheck 0.10 flags SC2015 where the Mac's 0.11
# does not, so a script clean here can fail there and in CI; and over ssh the
# session bus and the Wayland socket are not in the environment, which the
# app covers by looking under XDG_RUNTIME_DIR.
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
repo=$(cd -- "$here/.." && pwd)
self=$0

usage() { sed -n '8,21p' "$self" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf 'snotify-linux: %s\n' "$*" >&2; exit 1; }

cmd="" arg="" host="" keep=0
while (( $# )); do
  case $1 in
    --host) host=${2:-}; [[ -n $host ]] || die "--host needs a host"; shift 2 ;;
    --keep) keep=1; shift ;;
    -h|--help) usage ;;
    -*) die "unknown option $1" ;;
    *)
      if [[ -z $cmd ]]; then cmd=$1; elif [[ $cmd == shot && -z $arg ]]; then arg=$1; else die "unexpected argument $1"; fi
      shift ;;
  esac
done
case $cmd in install|status|uninstall|test|ci) ;; shot) [[ -n $arg ]] || die "shot wants OUT.png" ;; *) usage ;; esac

# MARK: on another machine

if [[ -n $host ]]; then
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$host" true || die "cannot reach $host"
  dir=$(ssh -o BatchMode=yes "$host" 'mktemp -d "${TMPDIR:-/tmp}/snotify.XXXXXX"')
  # shellcheck disable=SC2329,SC2317  # run by the trap below (0.11 says unused, 0.10 says unreachable)
  cleanup() {
    if (( keep )); then printf 'kept %s:%s\n' "$host" "$dir"; else ssh -o BatchMode=yes "$host" "rm -rf '$dir'"; fi
  }
  trap cleanup EXIT
  printf '==> syncing to %s:%s\n' "$host" "$dir"
  (cd "$repo" && git ls-files -co --exclude-standard -z | rsync -a --from0 --files-from=- ./ "$host:$dir/")
  printf '==> %s on %s\n' "$cmd" "$host"
  # The app finds the host's session bus and Wayland socket by itself.
  remote_arg=$arg
  [[ $cmd == shot ]] && remote_arg=$dir/shot.png
  ssh -o BatchMode=yes -o SetEnv=TERM=dumb "$host" "chmod +x '$dir'/bin/* '$dir'/scripts/*.sh '$dir'/linux/snotify-app && cd '$dir' && scripts/snotify-linux.sh $cmd $remote_arg"
  if [[ $cmd == shot ]]; then
    scp -q -o BatchMode=yes "$host:$dir/shot.png" "$arg"
    printf 'wrote %s\n' "$arg"
  fi
  exit 0
fi

[[ $(uname -s) == Linux ]] || die "this is the Linux build; on macOS use scripts/snotify-app.sh (or --host HOST)"

app=$repo/linux/snotify-app
dest=$HOME/.local/share/snotify
bindir=$HOME/.local/bin
service=$HOME/.local/share/dbus-1/services/org.lonkar.snotify.service
desktop=$HOME/.local/share/applications/org.lonkar.snotify.desktop
skill_link=$HOME/.claude/skills/notify

missing_modules() {
  # the gir package alone leaves the library out, and the typelib loads
  # without it until the first call
  compgen -G '/usr/lib/*/libgtk4-layer-shell.so.0' >/dev/null || compgen -G '/usr/lib/libgtk4-layer-shell.so.0' >/dev/null \
    || echo libgtk4-layer-shell0
  python3 - <<'PY' 2>/dev/null || echo python3-gi
import gi
for ns, ver, pkg in (("Gtk", "4.0", "gir1.2-gtk-4.0"), ("Adw", "1", "gir1.2-adw-1"), ("Gtk4LayerShell", "1.0", "gir1.2-gtk4layershell-1.0")):
    try:
        gi.require_version(ns, ver)
    except ValueError:
        print(pkg)
PY
}

installed_ok() {
  [[ -x $dest/snotify-app ]] && cmp -s "$dest/snotify-app" "$app" || return 1
  [[ -L $bindir/snotify && $(readlink "$bindir/snotify") == "$dest/bin/snotify" ]] || return 1
  [[ -L $bindir/snotify-claude && $(readlink "$bindir/snotify-claude") == "$dest/bin/snotify-claude" ]] || return 1
  [[ -L $skill_link && $(readlink "$skill_link") == "$dest/skills/notify" ]] || return 1
  [[ -f $service && -f $desktop && -f $dest/nerd-fonts/glyphnames.json ]]
}

case $cmd in
  install)
    command -v python3 >/dev/null || die "python3 is needed"
    mapfile -t missing < <(missing_modules)
    if (( ${#missing[@]} )); then
      printf 'banners need: sudo apt install %s\n(the history and notify-send work without them)\n' "${missing[*]}"
    fi
    mkdir -p "$dest" "$bindir" "$(dirname "$service")" "$(dirname "$desktop")" "$HOME/.claude/skills"
    rm -rf "${dest:?}/bin" "${dest:?}/skills" "${dest:?}/nerd-fonts"
    cp -R "$repo/bin" "$repo/skills" "$dest/"
    cp -R "$repo/Resources/nerd-fonts" "$dest/nerd-fonts"
    cp "$app" "$dest/snotify-app"
    chmod +x "$dest/snotify-app" "$dest"/bin/*
    ln -sfn "$dest/bin/snotify" "$bindir/snotify"
    ln -sfn "$dest/bin/snotify-claude" "$bindir/snotify-claude"
    ln -sfn "$dest/skills/notify" "$skill_link"
    printf '[D-BUS Service]\nName=org.lonkar.snotify\nExec=%s --daemon\n' "$dest/snotify-app" > "$service"
    # A headless host (a server posting to a Mac over `banners remote`) has no
    # python3-cairo, and the icon only matters to a desktop menu: skip it there.
    if python3 -c 'import cairo' 2>/dev/null; then
      "$dest/snotify-app" --app-icon "$dest/snotify.png" >/dev/null
    else
      echo "no python3-cairo: skipped the menu icon"
    fi
    cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Snotify
Comment=Notifications that stick: the history window
Exec=$dest/snotify-app show
Icon=$dest/snotify.png
Terminal=false
Categories=Utility;
StartupNotify=false
EOF
    if command -v update-desktop-database >/dev/null; then update-desktop-database "$(dirname "$desktop")" 2>/dev/null || true; fi
    "$dest/snotify-app" --quit >/dev/null 2>&1 || true
    printf 'installed %s\nlinked %s and %s\nlinked %s\nwrote %s\n' "$dest" "$bindir/snotify" "$bindir/snotify-claude" "$skill_link" "$service"
    [[ :$PATH: == *:$bindir:* ]] || printf '%s is not on this shell'"'"'s PATH (a login shell usually adds it)\n' "$bindir"
    "$bindir/snotify" --title "Snotify is installed" --body "Scripts on this machine notify through this app now." \
      --icon md-check_circle --color green --from snotify-linux.sh || true
    printf 'missed banners: "snotify config menubar on" puts Snotify in the tray with the open ones; "snotify config" says where banners go here\n'
    ;;
  status)
    installed_ok || die "not installed or stale; run $self install"
    echo "installed and current: $dest"
    ;;
  uninstall)
    if [[ -x $dest/snotify-app ]]; then "$dest/snotify-app" --quit >/dev/null 2>&1 || true; fi
    [[ -L $bindir/snotify && $(readlink "$bindir/snotify") == "$dest/bin/snotify" ]] && rm -f "$bindir/snotify"
    [[ -L $bindir/snotify-claude && $(readlink "$bindir/snotify-claude") == "$dest/bin/snotify-claude" ]] && rm -f "$bindir/snotify-claude"
    [[ -L $skill_link && $(readlink "$skill_link") == "$dest/skills/notify" ]] && rm -f "$skill_link"
    rm -rf "$dest" "$service" "$desktop"
    echo "removed"
    ;;
  test)
    exec "$here/snotify-linux-app-test.sh" "$app"
    ;;
  shot)
    command -v grim >/dev/null || die "grim is needed for the capture (apt install grim)"
    pkill -f '[s]notify-app --daemon' || true
    log=${TMPDIR:-/tmp}/snotify-daemon.log
    nohup "$app" --daemon > "$log" 2>&1 < /dev/null &
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do "$app" --ping >/dev/null 2>&1 && break; sleep 0.25; done
    "$app" --ping >/dev/null 2>&1 || die "the daemon did not come up; $log says: $(grep -v -E 'Vulkan|a11y' "$log" | tail -3)"
    "$app" --title "Backup done" --body "412 files changed, 1.3 GB, 4 m 12 s. Nothing was deleted." --from backup.sh \
      --icon fa-check_circle --color green --on-click true --sound default \
      --info-md $'# Backup 2026-10-21\n\n| | |\n|---|---|\n| changed | 412 |\n| size | 1.3 GB |\n\nNothing was deleted.'
    sleep 0.6
    "$app" --title "Claude finished in snotify" --body "The Linux build posts its first banner. Three files changed, tests pass." \
      --from "Claude Code" --icon md-robot --color teal --on-click true --info-md "The whole message would be here."
    sleep 0.6
    "$app" --title "Deploy failed" --subtitle "staging" --body "api v2.14.0 rolled back after 2 of 3 pods crashed on start" \
      --from deploy.sh --icon fa-warning --color red
    sleep 1.5
    grim "$arg"
    printf 'captured %s\n' "$arg"
    ;;
  ci)
    # shellcheck disable=SC1091  # the system's own file, not one of ours
    . /etc/os-release 2>/dev/null || PRETTY_NAME=$(uname -sr)
    printf '%s, %s, bash %s, %s\n' "$PRETTY_NAME" "$(uname -m)" "${BASH_VERSION%%(*}" "$(jq --version)"
    if command -v shellcheck >/dev/null; then
      printf '==> shellcheck %s\n' "$(shellcheck --version | sed -n 's/^version: //p')"
      shellcheck -S style "$repo"/bin/snotify "$repo"/bin/snotify-claude "$repo"/scripts/*.sh "$repo"/homebrew/*.sh
      echo ok
    else
      echo '==> shellcheck: not installed here, skipped'
    fi
    echo '==> hook tests'
    "$here/snotify-claude-test.sh"

    echo '==> snotify fallback without the app'
    # A copy of the client alone, so no linux/snotify-app sits beside it, and
    # a HOME with nothing installed; a stub notify-send records its arguments.
    t=$(mktemp -d)
    trap 'rm -rf "$t"' EXIT
    mkdir -p "$t/bin" "$t/home"
    cp "$repo/bin/snotify" "$t/bin/snotify"
    log=$t/calls
    printf '#!/bin/sh\nprintf "%%s\\n" "$@" >> "%s"\n' "$log" > "$t/bin/notify-send"
    chmod +x "$t/bin/notify-send" "$t/bin/snotify"
    fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }
    client() { HOME=$t/home PATH=$t/bin:/usr/bin:/bin "$t/bin/snotify" "$@"; }
    client --title 'Hello' --body 'from the Pi' --sound default --from backup.sh --icon fa-rocket --color red \
      --group g --on-click 'true' --meta k=v || fail "exit $? with notify-send on PATH"
    [[ $(cat "$log") == $'Hello\nfrom the Pi' ]] || fail "notify-send got: $(tr '\n' '|' < "$log")"
    echo '1 ok: title and body reach notify-send, the app-only flags are ignored'
    : > "$log"
    client --title 'Only title' || fail "exit $? for a title alone"
    [[ $(wc -l < "$log") -eq 2 && $(head -1 "$log") == 'Only title' ]] || fail "notify-send got: $(tr '\n' '|' < "$log")"
    echo '2 ok: a title alone posts with an empty body'
    rm -f "$t/bin/notify-send"
    client --title 'Nobody listening' || fail "exit $? without notify-send"
    echo '3 ok: exit 0 with no notify-send at all'
    out=$(client history 2>&1 >/dev/null) && fail 'history exited 0 without the app'
    [[ $out == *snotify-app* ]] || fail "history said: $out"
    for sub in show config icons; do client "$sub" 2>/dev/null && fail "$sub exited 0 without the app"; done
    echo '4 ok: history, show, config and icons say the app is missing and exit 1'
    client --body 'no title' 2>/dev/null && fail 'a missing title exited 0'
    client --bogus 2>/dev/null && fail 'an unknown flag exited 0'
    echo '5 ok: a missing title and an unknown flag are usage errors'

    echo '==> the app'
    "$here/snotify-linux-app-test.sh" "$app"
    echo '==> all passed'
    ;;
esac
