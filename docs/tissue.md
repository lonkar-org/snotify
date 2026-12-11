<!-- @Yogesh(name): tissue, the box the used ones pile up in or a plain name like linux-tray.md? -->
<!-- @Yogesh(check): Claude's draft from the 2026-10-21 conversation, in Claude's words, from your "menubar icon for linux" message; rewrite it or keep it -->
# Tissue: where a missed banner goes on Linux

Decided 2026-10-21 and built the same day in `linux/snotify-app`: the
`banners` setting and its table, the direct D-Bus post with the actions,
`outcome.cleared` and the Open facet, the tray item, its menu and its panel.
This is the design, the reasons, the decisions taken and what is still
open.

## The problem

On the Pi a banner that nobody clicked is gone after eight seconds and the
only place left to see it is `snotify show`. Yogesh found this on
2026-10-21, the day the Linux build first drew its own cards on compute2
(Raspberry Pi OS trixie, labwc, wf-panel-pi 1.2): "if you missed
notification on desktop you only see it in notify app". On macOS the same
banner slides into Notification Center and sits there until you clear it,
so a banner you missed is still a banner you'll see.

Checked the same day on compute2: the panel's notification server answers
`GetServerInformation` with `wf-panel-pi, RaspberryPi, 1.0, 1.2` and
`GetCapabilities` with `actions, body, persistence` and it keeps nothing
you can open after the toast goes. There's no notification center on that
desktop and no widget for one. The panel does host tray items:
`org.kde.StatusNotifierWatcher` and a `StatusNotifierHost` are both on the
session bus from `wf-panel-pi` (its `libtray.so`) so a tray icon is
possible there without installing anything.

## What happens today

Snotify's own cards, on a compositor with layer-shell (labwc, sway,
Hyprland, river, wayfire, KDE): a card stays for `duration` seconds, 8 by
default and the entry records `outcome.clicked`, `outcome.info_opened` or
`outcome.dismissed` when you do one of those. A card that expires records
nothing so the history can't tell a missed banner from a seen one.

Everywhere else (GNOME, X11, no layer-shell library): `notify-send` with
the title and the body. No glyph, no click, no Info, no outcome, and
whatever the desktop keeps of it, Snotify doesn't know.

## Two kinds of desktop

Some desktops keep notifications and some don't and mucus.md already says
which way Snotify leans: your notifications land in the Linux notification
system when there is one and Snotify won't duplicate them. So the first
decision is where a post goes per desktop and the answer has to be the
desktop's own center when it has one and Snotify's own cards when it
doesn't.

| Desktop | Keeps notifications | Tray host | Default |
| --- | --- | --- | --- |
| GNOME | yes, the calendar drawer | only with the AppIndicator extension | desktop |
| KDE Plasma | yes, the notifications applet | yes | desktop |
| Cinnamon, Budgie, COSMIC | yes | yes | desktop |
| sway, Hyprland, river, wayfire with mako or dunst | the daemon has a history command, no panel for it | waybar, swaybar | snotify |
| sway and friends with swaync | yes, the control center | waybar | desktop |
| Raspberry Pi OS, labwc with wf-panel-pi | no | yes | snotify |
| X11, anything | varies | varies | notify-send, as today |

<!-- @Yogesh(check): the table is from the docs of each project as of 2026-10-21, not tested; the only row tested is the Pi -->

`snotify config banners auto|snotify|desktop` is the setting. `auto` is the
table: read `XDG_CURRENT_DESKTOP` and the notification server's name from
`GetServerInformation`, pick `desktop` for a server that keeps a history
(`gnome-shell`, `Plasma`, `swaync`), pick `snotify` for one that doesn't
(`wf-panel-pi`, `mako`, `dunst`) when layer-shell is there and fall back
to `notify-send` when neither works. `snotify config` prints which one
`auto` picked and why so nobody has to guess. Anyone on GNOME who wants
Snotify's cards sets `snotify` and gets them, with the tray if the
extension is installed.

`desktop` is not `notify-send`. It's the `org.freedesktop.Notifications`
call made directly over D-Bus which carries the app name and the glyph as
the icon, the `--group` as `replaces_id`, an Info action and the default
action and the daemon listens for `ActionInvoked` and `NotificationClosed`
and writes the outcomes into the entry the same way the cards do. A
`NotificationClosed` with reason 2 (the user dismissed it) is
`outcome.dismissed`; reason 1 (expired) is nothing, like a card. So on GNOME
a click still runs the click command and the history still says what
happened, only the drawing is GNOME's.

## Open until acknowledged

An entry is open until it carries `outcome.clicked`, `outcome.info_opened`,
`outcome.dismissed` or the new `outcome.cleared`. Expiry doesn't close it,
which is what Notification Center does on macOS and what Yogesh asked for:
"once that are not acknowledged or clicked". Nothing new is stored
anywhere; it's a filter over the files, same as every other view and the
history window gets an Open facet under Show with its count and a mark on
the row.

`outcome.cleared` is written by Clear in the tray panel and by Clear all,
and by Delete in the history window as it does today through the Trash.
Under `desktop` the desktop's own center clearing isn't visible to us, so
there the Open facet only knows about clicks and dismissals and the tray is
off by default anyway.

## The tray item

`snotify config menubar on` on Linux puts an item in the tray, the same key
as the menu bar item on macOS, off by default on both. The install prints
the line to turn it on when `auto` picked `snotify`, since on that desktop
the tray is the only center there is.

It's a StatusNotifierItem spoken directly on the session bus from the
daemon, `org.kde.StatusNotifierItem` plus `com.canonical.dbusmenu` for the
right-click menu, about three hundred lines of Python beside the D-Bus
interface the daemon already exports. Not libayatana-appindicator: that's
GTK 3 and it won't load into a GTK 4 process and a helper process for it
is more to keep alive than the protocol is to write. The icon is the splat
with a count badge drawn by cairo when there are open entries and the plain
splat when there are none. The item stays Active at zero as well, since the
icon is also the way into the history and Yogesh asked for one that stays.

Left click, which arrives as `Activate(x, y)`, opens a panel: a layer-shell
window anchored to the same corner as the cards, under the panel, with the
open entries newest first, each row the glyph, the title, the sender and
the time and the body so a row looks like the card did. Clicking a row is
the card's click, it runs the click command when there is one and opens the
entry in the history when there isn't and records `outcome.clicked`. A
cross on the row clears it. At the bottom, Clear all and Open History, and
the count in the heading. Esc or a click outside closes it which needs
layer-shell keyboard mode on-demand and a close on focus loss. Right click
is the dbusmenu: Open History, Clear all, Quit.

Where no `StatusNotifierWatcher` is on the bus the daemon registers nothing
and `snotify config` says "menubar: on, but this desktop has no tray", so
the setting never fails quietly.

The daemon that owns the icon is started by the first post, through D-Bus
activation and nothing starts it at login. So after a reboot or after
`just linux install` or `just linux ci` which both stop the running daemon,
the icon isn't in the panel until something posts and "an icon that stays
there" holds from the first banner to the logout and not before. A side
agent caught this on 2026-10-21. The fix is the Mac's `snotify config login
on`: an autostart entry under `~/.config/autostart` that runs `snotify-app
--daemon`, written and removed by the setting. Not built yet.
<!-- @Yogesh(decide): build `login` now, or only once the tray has earned a place on the Pi? -->

## Options I put aside

Doing nothing: `snotify show` is the center, open it when you come back.
That is where Yogesh is today and it's the thing he reported.

Being the notification server: own `org.freedesktop.Notifications` and
draw every app's notifications with a center of our own. It would conflict
with the panel's server on every desktop and it makes Snotify responsible
for Firefox's banners. No.

A resident window as the center with no tray: no way in except the desktop
entry and `snotify show` which is doing nothing with more code.

## What would change my mind

If `wf-panel-pi`'s tray can't show a pixmap the daemon updates or its
`Activate` never reaches the item, the badge and the panel-on-click fall
apart and the tray becomes a plain icon with a menu which is still a way
in. That is the first thing to test, before any of the panel is written.
If GNOME users turn up wanting Snotify's cards and a tray, the setting
already allows it and the table's default stays.

## Left open

- The desktop's center and Snotify's history can disagree under `desktop`
  since a clear there is invisible to us.
- Nothing here is a do-not-disturb. That's congestion.md's gate, not this.
- X11 gets none of it and keeps `notify-send`.
- Nothing starts the daemon at login, so the tray icon is missing after a
  reboot until the first post; `login on` above is the fix.
- Under `desktop` the sound is the desktop's so `--sound Glass` means
  whatever GNOME plays for a notification.
- The macOS app has no `outcome.cleared` either, since Notification Center
  doesn't tell an app when you clear its banner. Parity is the macOS side
  catching up, not the Linux side holding back.
  <!-- @Yogesh(decide): is Open worth adding to the macOS window with only clicked, info_opened and dismissed to close it? -->
