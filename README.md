# Steam Toasts as Desktop Notifications

> [!NOTE]
> This plugin, including its code and this README, was written with AI assistance
> (Claude Code). It has been tested by hand on one Linux setup; review it before
> relying on it.

A [Millennium](https://github.com/SteamClientHomebrew/Millennium) plugin for Linux
that sends Steam's desktop notification toasts (friend online, friend playing a game,
chat messages, controller connected …) to your desktop's notification daemon through
`notify-send`, instead of Steam's own popup windows.

Notifications get the toast's text and picture:

- **Title:** the toast's first line, e.g. a friend's name or `Controller Connected`.
- **Body:** the remaining lines joined into one, e.g. `is playing Deadlock`.
- **Icon:** the toast's picture (a friend's avatar, game art). Controller toasts get
  the icon theme's `input-gaming` icon, and anything else Steam's `steam` icon.

They use app name `Steam` and the hint `desktop-entry: steam`, so the notification
daemon can group them and apply its own rules and sounds.

## Requirements

- Linux with a notification daemon and `notify-send` (libnotify) installed on the host.
- Millennium 3.x (tested with 3.7.0); [Bun](https://bun.sh) only to build from source.

## Install

### From a release

1. Download `steam-toast-notify.star` from the
   [latest release](https://github.com/Nykorin/millennium-steam-toast-notify/releases/latest).
2. Put it in Millennium's plugins folder: on Linux `~/.local/share/millennium/plugins/`,
   or use **Browse local files** on Millennium's **Plugins** page.
3. Enable **Steam Toasts as Desktop Notifications** on Millennium's Plugins page and
   restart Steam (the patch below applies when Steam loads its UI).

### From source

```sh
git clone https://github.com/Nykorin/millennium-steam-toast-notify
cd millennium-steam-toast-notify
bun install
bun run build   # builds steam-toast-notify.star into Millennium's plugins folder
```

Enable **Steam Toasts as Desktop Notifications** in Millennium's Plugins page and
restart Steam (the patch below applies when Steam loads its UI).

## How it works

- **Patch:** the Lua backend patches one line of Steam's UI code: the toast loop's
  `…m_popup.SteamClient.Window.ShowWindow(),….PlayNotificationSound(…)`. It now asks
  the plugin first, and only shows Steam's popup and plays its sound if the plugin
  doesn't take the toast.
- **Reading the toast:** Steam has already rendered the toast into its hidden popup.
  The frontend reads the text and the first image from it. Images are served from
  `https://steamloopback.host/…`, which only Steam can reach, so the frontend fetches
  the image and passes it to the backend as base64.
- **Sending it:** the backend saves the image to `~/.cache/steam-toast-notify/` and
  runs `notify-send`.
  - Millennium runs plugin backends inside Steam's runtime container
    (pressure-vessel), which has no `notify-send`. The backend runs the host's copy
    from `/run/host/usr/bin`, through the host's own dynamic loader and libraries.
  - The icons live under the home directory because the container's
    `$XDG_RUNTIME_DIR` is private to it.
- **Fallback:** if a toast has no text after 1 second, or `notify-send` fails,
  Steam's own popup is shown instead.

Only desktop toasts are forwarded; in-game overlay toasts stay in the game's overlay.

## Limitations

- Clicking a notification doesn't open the chat or game it's about.
- Steam's own toast sound isn't played; the notification daemon's applies.
- The patch matches Steam's minified UI code. If a Steam client update changes that
  line, the patch is skipped (Millennium's log says `find pattern had no match`) and
  Steam shows its own popups again.

## Troubleshooting

Each forwarded toast is logged to `~/.cache/steam-toast-notify/plugin.log`: the text,
the icon used and `notify-send`'s exit status. Errors also show in Millennium's
**Logs** page. Millennium keeps those until Steam restarts, along with the yellow
`!` it shows next to the plugin.

To put toasts in another corner when the plugin falls back to Steam's popups, use
[Steam Toast Position](https://github.com/Nykorin/millennium-steam-toast-position).

## License

[MIT](LICENSE)
