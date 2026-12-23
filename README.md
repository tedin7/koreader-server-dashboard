# KOReader Server Dashboard

A full-screen, live status page of your Linux server on an e-ink reader, as a [KOReader](https://github.com/koreader/koreader) plugin.

<img src="docs/screenshot.png" width="420" alt="The dashboard with invented data">

*(invented data)*

Part of the same Kindle setup as **[pad3-kindle-edicola](https://github.com/tedin7/pad3-kindle-edicola)**: Home launcher, RSS reader and Miniflux sync for KOReader. Each works without the other.

## What it does

- Shows CPU, RAM, disk, swap, failed systemd services, Docker containers and alarms, updated every 5 seconds.
- Shows **your own** numbers too (tasks, errors, jobs, sites): write them to a JSON file and they appear on the page.
- Refreshes only the parts of the screen that changed, so the page does not flicker. A full refresh every 30 minutes clears ghosting.
- Fills the screen: numbers and gaps grow when there are few alarms and shrink when there are many. Tap the list for all of them.
- While it is open the reader stays awake and the light does not dim. Both go back to normal when you close it. This uses more battery: keep the reader on a charger if you leave it open.

## Install

**1. On the server** (Linux, Python 3.9+, no other dependency)

```sh
sudo mkdir -p /opt/serverdash /etc/serverdash
sudo cp server/serverdash.py /opt/serverdash/
openssl rand -hex 24 | sudo tee /etc/serverdash/token >/dev/null
sudo chmod 600 /etc/serverdash/token
sudo cp server/serverdash.service /etc/systemd/system/
sudo systemctl enable --now serverdash
```

It listens on `127.0.0.1:18090`. To reach it from the reader, set `SERVERDASH_BIND` to a **private** address (home network or VPN). It speaks plain HTTP, so do not expose it to the internet without an HTTPS proxy in front.

**2. On the reader**

- Copy `serverdash.koplugin/` to `koreader/plugins/`.
- In `koreader/settings/` create two text files:
  - `serverdash-url.txt`, for example `http://192.0.2.10:18090`
  - `serverdash-token.txt`, with the token from step 1
- Restart KOReader and open *Tools → Server dashboard*. You can also assign it to a gesture.

To look at it before setting up a server, run `python3 tests/demo_server.py`: it serves the data of the screenshot on `127.0.0.1:18090`.

## Your own numbers

Set `SERVERDASH_EXTRA` to a JSON file that any script of yours can rewrite. See [`server/extra.example.json`](server/extra.example.json). Every key is optional:

| Key | Meaning |
|---|---|
| `tiles` | `name`, `value`, `note`, `alert`: big boxes at the top, before the built-in ones (4 in all) |
| `sections` | `title`, `detail`, `cells` (up to 6: `name`, `value`, `alert`), `lines` of text |
| `alarms` | `title`, `critical` |
| `machine` | text on the right of the *Machine* title |
| `note` | text after the update time |

Write to a temporary file and rename it, so the server never reads half a file. If the file cannot be read, the page says so in the alarms.

## For plugin authors: staying awake on a Kindle

Setting `PluginShare.pause_auto_suspend = true` is not enough. In KOReader v2026.07.1, when suspend is paused and nobody touches the screen for longer than the suspend timeout, AutoSuspend's Kindle timer reschedules itself with a negative delay, forever. KOReader freezes, and then the Kindle's own timer puts it to sleep. This plugin calls `autosuspend:onInputEvent()` at every update, which avoids it.

## Tested on

The page comes from a private version running on a Kindle (1072×1448) with KOReader v2026.07.1. This generic version has been tested in the KOReader emulator at the same resolution, not yet on a device. It needs `curl` on the reader.

```sh
python3 -m unittest discover tests
```

## License

[AGPL-3.0](LICENSE), like KOReader. Independent project, not part of KOReader.
