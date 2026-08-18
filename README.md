# Listen for Omarchy

Identify music from desktop audio or a selected microphone, directly from the
Omarchy bar. Listen checks MPRIS metadata first and falls back to Shazam through
SongRec when the player does not already know the track.

![Listen panel showing a recognized track and recent history](preview.png)

## Features

- Identify audio playing on the computer through PipeWire monitor sources.
- Identify music in the room from a selectable microphone.
- Use MPRIS for instant, local results when a media player exposes metadata.
- Fall back to SongRec/Shazam when recognition is needed.
- Show matches and failures as desktop notifications when the panel is closed.
- Keep a local, deduplicated history of the 50 most recent matches.
- Support mouse, keyboard, middle-click, and Quickshell IPC workflows.
- Follow the active Omarchy theme and shared panel UI conventions.

The microphone picker lists connected inputs by readable name, marks the system
default, and remembers an explicit choice.

![Microphone input selector](docs/microphone-selector.png)

## Requirements

- Omarchy 4
- `songrec` for Shazam recognition
- `pipewire-pulse` for `parec` and source discovery
- `libnotify` for background result notifications
- systemd's `busctl` for the MPRIS fast path
- Network access when SongRec needs to contact Shazam

Only SongRec normally needs installing on Omarchy:

```bash
sudo pacman -S songrec
```

## Install

```bash
omarchy plugin add https://github.com/nille/omarchy-shazam --enable
```

`--enable` places Listen in the right section of the bar. Without it, enable the
widget later through **Omarchy Menu -> Bar -> Widgets** or:

```bash
omarchy plugin enable nille.listen --section right
```

No install hook or build step runs. The plugin is QML plus one Python
standard-library helper.

## Use

Open the music-note icon in the bar, choose **This Computer** or **Microphone**,
select a microphone when needed, choose the clip length, and press **Identify**.
The button becomes **Cancel** while recording or looking up a track.

Middle-clicking the bar icon identifies without opening the panel.

### Keybinding

Add this to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + N", "Identify the music playing", "omarchy-shell nille.listen identify")
```

The `identify` IPC action uses the source selected in the panel. The `desktop`
and `mic` actions force a source for separate keybindings:

```lua
o.bind("SUPER + N", "Identify desktop audio", "omarchy-shell nille.listen desktop")
o.bind("SUPER + ALT + N", "Identify microphone audio", "omarchy-shell nille.listen mic")
```

### Panel keys

| Key | Action |
| --- | --- |
| `enter` | Activate the selected control or open a selected track |
| `esc` | Cancel an active lookup, otherwise close the panel |
| `j` / `k` | Move through controls and history |
| `h` / `l` | Change source or clip length |
| `m` | Switch between desktop and microphone mode |
| `o` | Open the selected or current match |
| `x` | Forget the selected history entry |
| `r` | Refresh history |

Use the trash button beside **Recent** to clear all history.

## Privacy and data

MPRIS metadata stays local. Recognition clips are written to a temporary WAV,
sent through SongRec's Shazam request, and deleted as soon as the lookup
finishes or is cancelled. No account or API key is used.

Match history is stored locally at:

```text
$XDG_STATE_HOME/omarchy-shazam/history.json
```

When `XDG_STATE_HOME` is unset, this resolves to
`~/.local/state/omarchy-shazam/history.json`.

SongRec is an unofficial Shazam client. It is not endorsed by Apple or Shazam,
and recognition may stop working if the public service changes.

## Uninstall

Remove the plugin:

```bash
omarchy plugin remove nille.listen
```

Optionally remove its generated match history:

```bash
rm -rf ~/.local/state/omarchy-shazam
```

The plugin does not modify system files or create background services. Omarchy
may retain a timestamped backup beside the removed plugin directory.

## Helper CLI

The backend can also be used directly:

```bash
scripts/listen sources
scripts/listen now
scripts/listen identify
scripts/listen identify --source mic --seconds 20
scripts/listen identify --source bluez_input.XX:XX:XX:XX:XX:XX
scripts/listen identify --no-mpris
scripts/listen history
scripts/listen forget --id abc123
scripts/listen forget --all
```

Every subcommand prints one JSON object, including errors, so UI and script
callers receive the same stable contract.

## Development

```bash
omarchy plugin validate .
python3 -m unittest discover -s tests -p 'test_*.py'
tests/qml/run
tests/qml/lint
tests/harness/smoke
```

`Model.js` and `scripts/listen` contain the testable behavior. `Panel.qml`
renders the state and delegates parsing, labels, settings arguments, and result
classification to the model. The lint wrapper supplies the same temporary
`qs.Ui` and `qs.Commons` import shim as the standalone harness; Qt may still
report advisory warnings for dynamic Quickshell properties without `.qmltypes`
metadata.

See [CHANGELOG.md](CHANGELOG.md) for release notes.

## License

[MIT](LICENSE)
