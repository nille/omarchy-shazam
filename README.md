# Listen for Omarchy

Identify the music that is playing — from a bar widget that looks and behaves like the first-party
ones.

Press one key. It records a few seconds of whatever this computer is playing, or of the room, asks
Shazam what it is, and tells you. No account, no API key, nothing to paste anywhere.

## What it does

- **Identifies what this computer is playing**, by listening to the audio output itself. Nothing is
  routed, no loopback device is created, and no other app notices — every PipeWire sink already
  publishes a `.monitor` source carrying what is played through it, and that is what gets recorded.
- **Or identifies music in the room**, from the microphone. One switch, or the `m` key.
- **Asks your media player first.** If something with MPRIS metadata is playing — a music player, a
  podcast app — the answer is already on the bus, and it arrives instantly with no recording and no
  network round trip. Only when no player knows the track does it record and ask Shazam. This is a
  fast path and not a substitute: browsers routinely publish cover art and a duration but no title,
  which is why there are two paths rather than one.
- **Works from a keybinding, with no panel.** This is the point of the whole thing: by the time you
  have found the mouse, the chorus is over. The answer arrives as a desktop notification, and it is
  in the panel's list next time you open it.
- **Keeps a list of what you have found**, with the artist, the album and how long ago. Click a row to
  look it up, `x` to forget one, `X` to clear the lot.
- **Honest about the four different answers.** "That's Airbag by Radiohead", "Shazam did not recognize
  it", "nothing was audible on this computer" and "songrec is not installed" are four different
  things with four different fixes, and the panel says which one happened. Three of them are a
  *successful* listen, so a panel that only checked whether the helper worked would show the same
  blank card for all three.
- **Keyboard driven**, and **themed** — colors, font, rounding and borders all come from the active
  Omarchy theme, so `omarchy theme set` restyles it live.

## Install

```bash
omarchy plugin add https://github.com/nille/omarchy-listen --enable
```

`--enable` puts it straight into the bar's right section. Without it, add it later via **Omarchy menu
→ Bar → Widgets**, or with:

```bash
omarchy plugin enable nille.listen --section right
```

Then install SongRec, which is what does the actual recognition:

```bash
sudo pacman -S songrec
```

That is the only dependency that is not already on an Omarchy box. `parec` comes with
`pipewire-pulse`, `busctl` with systemd, and `notify-send` with `libnotify` — all three are already
there.

No build step, no binary, no Python packages: the helper is a single standard-library script, which is
what lets `omarchy plugin add` — which deliberately never runs plugin code or install hooks — set this
up end to end.

### A keybinding

Add to `~/.config/hypr/bindings.conf`:

```
bindd = SUPER, N, Identify the music playing, global, quickshell:nille.listen:identify
```

`identify` uses whichever source the panel is set to. `desktop` and `mic` force one regardless, so two
keys can cover both without a trip through settings.

### Uninstall

```bash
omarchy plugin remove nille.listen
rm -rf ~/.local/state/omarchy-shazam    # the history
```

`plugin remove` also keeps a timestamped copy of the plugin directory beside it as
`.nille.listen.bak.<stamp>`, which is Omarchy's doing rather than this plugin's — delete it once you
are sure.

## Keys

| Key | Does |
| --- | --- |
| `enter` | Identify (or cancel one in progress) |
| `esc` | Cancel a listen; close the panel otherwise |
| `m` | Switch between this computer and the microphone |
| `j` / `k` | Walk the rows |
| `h` / `l` | Change the setting on the row |
| `o` | Look up the selected track in a browser |
| `x` / `X` | Forget one entry / all of them |
| `r` | Re-read the list |

Middle-clicking the bar icon identifies without opening the panel, the same as the keybinding.

## The helper

`scripts/listen` is the whole backend and works on its own:

```bash
scripts/listen sources                       # what can be listened to
scripts/listen now                           # what a media player reports, no network
scripts/listen identify                      # record and identify
scripts/listen identify --source mic --seconds 20
scripts/listen identify --no-mpris           # always record, even if a player knows
scripts/listen history
scripts/listen forget --id abc123 | --all
```

Every subcommand prints one JSON object and exits 0 — including when it fails, where it prints
`{"ok": false, "error": "..."}`. That is deliberate: the panel is a user interface, not an error
handler, and a helper that exits nonzero and prints a traceback gives it nothing to display.

History lives in `$XDG_STATE_HOME/omarchy-shazam/history.json` (50 entries, oldest dropped).

## What it is not

**SongRec is an unofficial Shazam client.** It reimplements the fingerprinting algorithm and queries
Shazam's public API. It works and it needs no key, but it is not endorsed by Shazam or Apple, and it
could stop working if that API changes. This plugin is a bar widget around it, and takes no position
on either.

**Identification needs the network.** The fingerprint is computed locally — about 50 ms — but matching
happens at Shazam. Nothing is recorded to disk beyond a temporary WAV, deleted as soon as the lookup
returns.

**Shazam matches recordings, not performances.** It will name the studio track you are hearing. It
will not identify live music, someone playing the piano, or a cover it has never been given.

Shazam is a trademark of Apple Inc. This project is not affiliated with either.

## Development

```bash
tests/harness/run                                                    # the panel, standalone
python3 tests/test_listen.py                                         # the helper — 64 tests
QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/qml   # Model.js — 101 tests
```

`/usr/bin/qmltestrunner` is Qt5 on Arch and exits silently on these files; the Qt6 binary is the one
that works.

Logic lives in `Model.js` and `scripts/listen`, both of which are testable without a bar. `Panel.qml`
renders and decides nothing — parsing, labels, clamping, predicates and every argv are in `Model.js`.

## License

MIT
