<!-- @Yogesh(name): remote.md is a placeholder; the other docs are mucus, sneeze, congestion, tissue -->
<!-- @Yogesh(check): Claude's draft from the 2026-12-11 conversation, in Claude's words, from your request relayed by the tmux-companion session; rewrite it or keep it -->
# Remote: a post on Debian, a banner on the Mac

Decided 2026-12-11, not built yet. This is the design, the reasons, the
decisions taken and what's still open.

## The problem

The Claude Code `settings.json` in my macOS/Linux setup is shared with Linux
hosts, one of them Debian, and its hooks call
`$HOME/.local/bin/snotify-claude` for `asked`, `prompt` and `stop`. That file
exists only on the Mac so every prompt on the Debian host ended in
"UserPromptSubmit hook failed". The stopgap there guards each hook with
`[ -x ... ] && ... || true`, which stops the error and leaves the Debian host
with no notifications at all.

The Linux build (`linux/snotify-app`) would run on the Debian host and keep
the history there but that host has no desktop anyone looks at. The person is
at the Mac so the banner belongs on the Mac.

## Decided 2026-12-11

- **The Mac dials out.** The resident Snotify keeps one ssh connection to
  each remote host and forwards a unix socket onto it. Nothing on the Mac
  listens on a port and nothing runs the mesh VPN's command-line client; ssh
  reaches the Debian host however the ssh config says to.
- **The remote host keeps its own history first.** A post on the Debian
  host is a file in that host's history like any other and is handed to the
  Mac only if the socket answers. Unreachable means kept, not dropped, per
  [mucus.md](mucus.md).
- **Missed posts come across on reconnect, without banners.** The Mac copies
  the files it doesn't have into its own history. A banner for a prompt that
  waited an hour while the lid was shut is noise.
- **A click hands off to tmux-companion.** A remote post's `--on-click` never
  runs on the Mac. The click opens tmux-companion's mirror of the remote pane.
- **The hosts live in Snotify's config.** `snotify config remote add debian`
  takes an ssh alias and the ssh config does the rest: user, key, ProxyJump.

## How it works

```text
Debian                                       Mac
hook ─ snotify-claude ─ snotify-app          Snotify (resident)
                         │ 1. write history      │
                         │ 2. connect, send file │
   $XDG_RUNTIME_DIR/snotify/mac-<name>.sock ◀── ssh -R ── ~/.local/state/snotify/remote.sock
```

1. The resident app runs, per host,
   `ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -R REMOTE:LOCAL host`
   where LOCAL is a socket the app listens on and REMOTE is
   `$XDG_RUNTIME_DIR/snotify/mac-<hostname>.sock` on the Debian host. One
   socket per Mac so two Macs on the same host both get the post.
2. `snotify` on the Debian host writes the history file as today, then for each
   `mac-*.sock` in that directory connects with a one second timeout and sends
   the file: its name, a newline, then the file as written. A refused or stale
   socket is skipped without a word. The post's status says
   `posted to NAME` or `kept: no Mac connected` and the exit status is 0
   either way, since the post is kept.
3. The Mac writes the file into its own history under the same name, adds
   `remote.host: debian` and `remote.received` and posts the banner with the
   glyph, colour, sound, title and Info from it, the host as its subtitle
   when it has none of its own, and answers `ok`. `sender.host`,
   `terminal.tmux_pane` and `terminal.tmux` are already in the file.
4. On every connect the Mac runs `ssh host snotify history --since T --paths`
   with T the `time` of the newest post already here from that host, the
   last day on a first connect, gets the files back length-prefixed over the
   same ssh and writes the ones it doesn't have with
   `remote.catchup: "true"` and no banner.
5. Outcomes recorded on the Mac (clicked, Info opened, dismissed) stay in the
   Mac's copy. The Debian host's copy never learns them.
   <!-- @Yogesh(decide): send outcomes back to the Debian host over the same connection, or is the Mac's copy the one that counts? -->

The same payload, a history file, serves the live post and the catch-up so
there's one parser and one format on the wire, the one already on disk.

### On the Debian host

- `linux/snotify-app` already posts without GTK: `gi` is imported only when
  something is drawn so the Debian host needs `python3` and nothing from the
  desktop. `banners` gets a fourth value, `remote`: no card, no
  `notify-send`, the socket only. `auto` picks it when there's no
  `WAYLAND_DISPLAY` or `DISPLAY` and a Mac has put a socket in
  `$XDG_RUNTIME_DIR/snotify`.
- `snotify-claude` exits 1 when the event has no `session_id`
  (`bin/snotify-claude:65`). Under a hook that's an error on every prompt so
  as a hook it exits 0 whatever happens and logs to
  `~/.local/state/snotify/claude.log` instead.
- `scripts/snotify-linux.sh install --host debian` installs it to
  `~/.local/bin` and the guard in my setup then finds it and calls it.

### On the Mac

- Server mode needs the resident instance since posting is post-and-exit
  today. `snotify config remote add HOST` turns on the LaunchAgent
  (`Resident.swift`) if it's off and says so.
- A connection is started at launch, on wake (`NSWorkspace.didWakeNotification`)
  and when the network path changes (`NWPathMonitor`), and once more 30
  seconds after ssh exits. Nothing retries on a timer beyond that.
  <!-- @Yogesh(decide): is the one retry 30 seconds after an exit a timer that mucus.md's "never polling" rules out? -->
- sshd on the Debian host keeps a stale socket after a dropped connection and
  the next `-R` to the same path fails unless `StreamLocalBindUnlink yes` is
  in its `sshd_config`. Without editing sshd, the Mac runs
  `ssh host rm -f REMOTE` before each connect.
- The menu bar item shows each host as connected, connecting or down, with
  the reason as the tooltip, and clicking a down host reconnects it.
  `snotify config remote` lists them the same way.

### The click

tmux-companion has no command for this yet. It has
`remote::open_at_pane(host, at, pane)` in `src/remote.rs`, which the inbox uses,
and it ends in `tmux attach-session` outside tmux, which a banner click with no
terminal can't do. Its session proposed this call on 2026-12-11, not built:

```sh
tmux-companion host goto HOST PANE [--at SESSION:WINDOW.PANE] [--socket PATH] [--client NAME]
```

- HOST is tmux-companion's own name for the host, as
  `tmux-companion hosts --print` lists it, matched exactly. So a name in
  `snotify config remote` is that name too.
- PANE is `terminal.tmux_pane`, `%12`.
- `--at` comes from a new field the remote records at post time,
  `terminal.tmux_at`, from
  `tmux display -p -t "$TMUX_PANE" '#{session_name}:#{window_index}.#{pane_index}'`.
  It saves tmux-companion a round trip and still opens the session when the
  pane has since closed.
- `--socket` is `terminal.tmux` up to the first comma. Pane ids are unique
  only within one tmux server and tmux-companion refuses a socket that isn't
  the host's default rather than land on the wrong pane.
- It moves the most recently active Mac tmux client with `switch-client`,
  never `attach`, so it works without a terminal.
- Exit 0 prints `SESSION@HOST, pane %N`. Anything else prints one line, host
  unknown, link down, pane gone or no client attached, and fails fast rather
  than wait for the link.

Snotify runs it, brings the terminal app forward (`terminal.app` from the
remote is the wrong one, so the Mac's own, from the attached client) and on a
nonzero exit posts the one line as a quiet banner of its own and logs it. The
Info button works as for a local post and the history window's Run click
button runs the same call. Until then, and without tmux-companion, a click
opens Info and the history window shows no Run button for a remote post.
<!-- @Yogesh(decide): tmux-companion's `host goto` above is its session's proposal; build it as proposed? -->
<!-- @Yogesh(check): which terminal app to bring forward on the Mac: the one hosting the most recent tmux client, or a `snotify config remote-terminal` setting? -->

## Settings

```sh
snotify config remote add debian        # an ssh alias
snotify config remote remove debian
snotify config remote                   # each host and its state
snotify config banners remote           # on the Debian host: the Mac only
```

## Not this

- A listening port on the Mac, HTTP or the mesh VPN's command-line client.
- Running a remote host's `--on-click` on the Mac. A process on the Debian host
  that can write to the socket can put a banner on the Mac and nothing more.
- Posting from the Mac to a Linux desktop. The same socket would carry it the
  other way but nobody has asked.
- tmux-companion's Cap'n Proto link as the transport. Snotify shouldn't need
  tmux-companion to post, only to click.

## Build order

1. `banners remote` and the socket send in `linux/snotify-app`, with a test
   that posts to a socket it listens on and one with a stale socket.
2. `snotify-claude` exiting 0 as a hook.
3. The Mac's listener, the ssh per host, `remote.*` fields and the catch-up,
   tested against a Debian host with `just linux`.
4. `snotify config remote`, the menu bar states and README.
5. `terminal.tmux_at` on the remote and the `host goto` handoff, once
   tmux-companion has it.
6. The guard in my macOS/Linux setup calling the Linux `snotify-claude`
   instead of skipping. The guard needed no edit: it runs `snotify-claude`
   wherever the file exists, and installing the Linux build puts it there.

## Open

- Whether `host goto` gets built as proposed, the marker above.
- Outcomes back to the Debian host, the marker above.
- Whether the retry after an exit counts as polling, the marker above.
- Whether a catch-up of more than some number of posts gets one summary
  banner, "debian: 14 while you were away", or none.
