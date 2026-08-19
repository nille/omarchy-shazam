.pragma library

// Pure helpers for Panel.qml. No QML types, no side effects, no I/O — so every
// one of these is reachable from tests/qml without a bar, a sound server, or a
// network.
//
// The panel is a view: it renders what the helper reported and decides nothing
// on its own. Parsing, labels, clamping, predicates and the argv for every
// subprocess live here. That split is what let the PIXY plugin's cursor
// arithmetic be tested at all, and it is copied deliberately.

// Clip lengths the panel offers. 12s is the default: Shazam matches on much
// less, but a clip starting in a gap between tracks or under someone talking is
// the common failure, and the extra seconds are paid once per press.
var CLIP_SECONDS = [6, 12, 20]
var DEFAULT_SECONDS = 12

// How long a "listening" state may last before the panel stops believing it.
// The helper's own ceiling is the clip plus SongRec's network timeout; this is
// that plus slack, so a helper killed outright still unsticks the UI.
var LISTEN_TIMEOUT_MS = 60000

// The settings key holding "desktop" or "mic". Named once here because the
// obvious name for it — "source" — is reserved by the bar and unusable; see
// sourceSettingArgs for what happens if it is used anyway. Panel.qml reads the
// same constant, so the manifest, the read and the write cannot drift apart.
var SOURCE_KEY = "captureSource"
var MICROPHONE_KEY = "microphoneSource"
var NOTIFICATIONS_KEY = "notificationsEnabled"

// ---------------------------------------------------------------- subprocess
//
// argv arrays, never shell strings: the panel runs these through Quickshell's
// process API, so a stray quote would be a literal argument rather than a syntax
// error — visible only as a subcommand that never matches anything.

function identifyArgs(helper, source, seconds, skipMpris, streaming) {
  var argv = [helper, "identify"]
  if (source) argv.push("--source", source)
  argv.push("--seconds", String(clampSeconds(seconds)))
  if (skipMpris) argv.push("--no-mpris")
  if (streaming) argv.push("--stream")
  return argv
}

function sourcesArgs(helper) { return [helper, "sources"] }
function nowArgs(helper) { return [helper, "now"] }
function historyArgs(helper) { return [helper, "history"] }

function forgetArgs(helper, id) {
  // --all when no id: the caller distinguishes "clear the list" from "drop this
  // row", and passing neither would be an error the panel cannot show.
  return id ? [helper, "forget", "--id", id] : [helper, "forget", "--all"]
}

// The helper accepts these two aliases so a keybinding never has to carry a
// PipeWire node name, which changes when a dock is unplugged.
function sourceAlias(mic) { return mic ? "mic" : "desktop" }

// ------------------------------------------------------------------ settings
//
// Both of the panel's controls are persisted, through the shell's own
// setBarWidget, so the panel and the widget settings dialog are one value and
// cannot disagree. Same route the PIXY plugin's preview switch uses: a plugin has
// no handle on PluginRegistry, so reaching that part of the shell means a CLI hop.

function settingArgs(moduleName, key, jsonValue) {
  // `{}` is the selector — no selector means every instance of this widget, which
  // is right because there is one pair of ears.
  return ["omarchy-shell", "-q", "shell", "setBarWidget",
          moduleName, String(key), jsonValue, "{}"]
}

// The value argument is parsed as JSON, which cuts both ways and is why these are
// two functions rather than one String(). A number must arrive bare — "12" quoted
// is the string "12", and Number("12") happens to work, so that one fails
// silently much later. A string must arrive quoted, or `mic` is not valid JSON and
// the write is rejected outright.
function secondsSettingArgs(moduleName, seconds) {
  return settingArgs(moduleName, "clipSeconds", String(clampSeconds(seconds)))
}

// "captureSource" and not "source". `source`, `exec` and `type` are reserved by
// the bar: BarModel.customModuleType treats a widget carrying any of them as a
// user-supplied custom QML module, and customModulePath then loads the value as
// a file path. Persisting source:"mic" therefore made the bar try to load
// `file://mic` as QML in place of this panel — the widget vanished from the bar
// and took its IpcHandler with it, with one WARN line to say so. There is no
// namespacing on widget settings, so the only defense is not using those names.
function sourceSettingArgs(moduleName, mic) {
  return settingArgs(moduleName, SOURCE_KEY, JSON.stringify(sourceAlias(mic)))
}

function microphoneSettingArgs(moduleName, source) {
  return settingArgs(moduleName, MICROPHONE_KEY, JSON.stringify(String(source || "")))
}

function notificationSettingArgs(moduleName, enabled) {
  return settingArgs(moduleName, NOTIFICATIONS_KEY, enabled ? "true" : "false")
}

// ---------------------------------------------------------------- notification
//
// A match found from a keybinding has nowhere to go: the panel is shut, and the
// bar glyph changing is not something anyone is watching for. A notification is
// the whole answer for that path, and it is also the only way the result survives
// long enough to read while you are doing something else.
//
function shellQuote(value) {
  return "'" + String(value || "").replace(/'/g, "'\\''") + "'"
}

function notifyArgs(reply, image) {
  var kind = resultKind(reply)
  var title = ""
  var body = ""
  var glyph = "\u{F075A}"

  if (kind === "match") {
    var track = reply.track
    title = trackTitle(track)
    body = trackSubtitle(track)
    var via = trackVia(track)
    if (via) body = body ? body + "\n" + via : via
  } else if (kind === "silence") {
    title = "Nothing playing"
    body = resultDetail(reply)
    glyph = "\u{F0581}"
  } else if (kind === "nomatch") {
    title = "No match"
    body = resultDetail(reply)
    glyph = "\u{F075B}"
  } else {
    title = "Could not listen"
    body = replyError(reply)
    glyph = "\u{F0026}"
  }

  var argv = ["omarchy-notification-send", "--app-name",
              "Omarchy Shazam Widget", "-g", glyph]
  if (image) argv.push("--image", image)
  if (kind === "match")
    argv.push("--exec", "xdg-open " + shellQuote(searchUrl(reply.track)))
  argv.push(title, body)
  return argv
}

// ------------------------------------------------------------------- options
//
// Handed straight to Ui/ButtonGroup, so the field is named `value` — the name
// ButtonGroup actually reads. An option object without one stringifies to
// "undefined" and every chip reports that on click, which is a bug the PIXY
// plugin shipped once and is not worth rediscovering.

function clipOptions(currentSeconds) {
  var values = CLIP_SECONDS.slice()
  var current = clampSeconds(currentSeconds)
  if (values.indexOf(current) < 0) {
    values.push(current)
    values.sort(function(a, b) { return a - b })
  }

  var out = []
  for (var i = 0; i < values.length; i++) {
    var s = values[i]
    out.push({
      value: String(s),
      label: s + "s",
      tooltip: "Record " + s + " seconds before asking"
    })
  }
  return out
}

function nextClipSeconds(seconds, direction) {
  var current = clampSeconds(seconds)
  if (direction > 0) {
    for (var i = 0; i < CLIP_SECONDS.length; i++)
      if (CLIP_SECONDS[i] > current) return CLIP_SECONDS[i]
    return CLIP_SECONDS[0]
  }
  for (var j = CLIP_SECONDS.length - 1; j >= 0; j--)
    if (CLIP_SECONDS[j] < current) return CLIP_SECONDS[j]
  return CLIP_SECONDS[CLIP_SECONDS.length - 1]
}

function sourceOptions() {
  return [
    { value: "desktop", label: "THIS COMPUTER", icon: sourceIcon(false),
      tooltip: sourceHint(false) },
    { value: "mic", label: "MICROPHONE", icon: sourceIcon(true),
      tooltip: sourceHint(true) }
  ]
}

function clampSeconds(seconds) {
  var n = Math.round(Number(seconds))
  if (!isFinite(n)) return DEFAULT_SECONDS
  return Math.max(3, Math.min(30, n))
}

// ------------------------------------------------------------------- parsing

function parseReply(text) {
  // The helper's contract is one JSON object per invocation, always. A parse
  // failure here therefore means the helper did not run at all — a missing file,
  // a bad interpreter — which is worth a different message than any error the
  // helper itself would have reported as data.
  if (!text) return null
  try {
    var data = JSON.parse(text)
    return (data && typeof data === "object" && !Array.isArray(data)) ? data : null
  } catch (e) {
    return null
  }
}

function replyError(reply) {
  if (reply === null) return "The helper did not reply"
  return reply.error || ""
}

// ---------------------------------------------------------------- the result
//
// Four outcomes, and the panel draws a different thing for each. They are
// separated here because three of them arrive with ok:true and only the text
// distinguishes them — exactly the shape that collapses into "nothing happened"
// if the panel guesses.

function resultKind(reply) {
  if (reply === null) return "error"
  if (!reply.ok) return "error"
  if (reply.matched && reply.track) return "match"
  if (reply.note && reply.note.indexOf("silence") >= 0) return "silence"
  return "nomatch"
}

function resultTitle(reply) {
  switch (resultKind(reply)) {
    case "match": return trackTitle(reply.track)
    case "silence": return "Nothing playing"
    case "nomatch": return "No match"
    default: return "Could not listen"
  }
}

function resultDetail(reply) {
  switch (resultKind(reply)) {
    case "match": return trackSubtitle(reply.track)
    case "silence":
      // Names the thing to change rather than restating the failure. The source
      // is the setting that is wrong nine times out of ten: listening to a sink
      // nothing is playing through.
      return "Nothing was audible on " + sourceLabel(reply.source || "")
    case "nomatch": return "Shazam did not recognize it"
    default: return replyError(reply)
  }
}

function resultMeta(reply) {
  var detail = resultDetail(reply)
  if (resultKind(reply) !== "match") return detail
  var via = trackVia(reply.track)
  return via ? (detail ? detail + " · " + via : via) : detail
}

// Whether the result is worth keeping on screen. A match stays until replaced; a
// failure fades, because the next thing the user does is press the button again
// and a stale error above a fresh attempt reads as the attempt failing.
function resultSticky(reply) { return resultKind(reply) === "match" }

// ----------------------------------------------------------------- the track

function trackTitle(track) {
  return (track && track.title) ? track.title : "Unknown track"
}

function trackSubtitle(track) {
  if (!track) return ""
  var parts = []
  if (track.artist) parts.push(track.artist)
  if (track.album && track.album !== track.title) parts.push(track.album)
  if (track.year) parts.push(String(track.year))
  return parts.join(" · ")
}

// Where the answer came from, shown small next to the result. Worth surfacing:
// "from your player" and "from Shazam" have different trustworthiness, and a
// wrong MPRIS title (a stream whose metadata is the station name) is otherwise
// indistinguishable from a wrong match.
function trackVia(track) {
  if (!track) return ""
  if (track.source === "mpris") return track.player ? "from " + track.player : "from your player"
  return "via Shazam"
}

function trackHasArt(track) {
  if (!track || !track.art) return false
  var match = String(track.art).match(/^https:\/\/([^\/?#:]+)(?::443)?(?:[\/?#]|$)/i)
  if (!match) return false
  var host = match[1].toLowerCase()
  return host === "mzstatic.com" || host.slice(-13) === ".mzstatic.com"
}

// A local file:// art URL is what browsers publish, and it is a temp file that
// is gone by the time anyone scrolls back to it — so it is deliberately not
// treated as art. http(s) only, per trackHasArt.

function searchUrl(track) {
  // A link out, for the case Shazam got right but you want elsewhere. Shazam's
  // own URL when it gave us one, a search otherwise — never a dead link.
  if (track && track.url
      && /^https:\/\/(?:www\.)?shazam\.com(?:[\/?#]|$)/i.test(String(track.url)))
    return String(track.url)
  var q = [trackTitle(track), track && track.artist ? track.artist : ""].join(" ")
  return "https://www.shazam.com/search?q=" + encodeURIComponent(q.trim())
}

// ---------------------------------------------------------------- the source

function sourceLabel(name) {
  // PipeWire node names are unreadable in a 400px popout
  // ("alsa_output.usb-Other_World_Computing_OWC_Thunderbolt_3_Audio_Device-00.analog-stereo.monitor"),
  // and the part that matters is only ever which end of the machine it is.
  if (!name) return "this computer"
  if (name === "mic") return "the microphone"
  if (name === "desktop" || name === "default") return "this computer"
  return name.indexOf(".monitor") >= 0 ? "this computer" : "the microphone"
}

function sourceIcon(mic) {
  // md-microphone / md-monitor_speaker, both verified present in the Nerd Font.
  return mic ? "\u{F036C}" : "\u{F0F2A}"
}

function sourceHint(mic) {
  return mic
    ? "Listening to the microphone — for music in the room"
    : "Listening to this computer — for anything it is playing"
}

// Monitors first, microphones after, which is the order the helper emits and the
// order the panel draws. Filtering happens here so the panel's repeater can bind
// straight to a list.
function sourceRows(reply) {
  if (reply === null || !reply.sources) return []
  return reply.sources
}

function defaultSourceName(reply) {
  var rows = sourceRows(reply)
  for (var i = 0; i < rows.length; i++) if (rows[i]["default"]) return rows[i].name
  for (var j = 0; j < rows.length; j++) if (rows[j].monitor) return rows[j].name
  return rows.length ? rows[0].name : ""
}

function microphoneRows(rows) {
  var out = []
  if (!rows) return out
  for (var i = 0; i < rows.length; i++)
    if (!rows[i].monitor) out.push(rows[i])
  return out
}

function selectedMicrophone(rows, configured) {
  var microphones = microphoneRows(rows)
  var wanted = String(configured || "")
  for (var i = 0; i < microphones.length; i++)
    if (microphones[i].name === wanted) return wanted

  // Preserve a stored preference while the source query is still in flight.
  // Once a non-empty list arrives, an unplugged device falls back to the system
  // default so the next Identify press still records something useful.
  if (!microphones.length && wanted) return wanted
  for (var j = 0; j < microphones.length; j++)
    if (microphones[j]["default"]) return microphones[j].name
  return microphones.length ? microphones[0].name : "mic"
}

function microphoneLabel(rows, name) {
  var microphones = microphoneRows(rows)
  for (var i = 0; i < microphones.length; i++) {
    if (microphones[i].name !== name) continue
    return microphones[i].description || microphones[i].name
  }
  return name && name !== "mic" ? name : "Microphone"
}

function microphoneOptions(rows) {
  var microphones = microphoneRows(rows)
  var out = []
  for (var i = 0; i < microphones.length; i++) {
    var row = microphones[i]
    var label = row.description || row.name
    if (row["default"]) label += " (system default)"
    out.push({ value: String(row.name), label: String(label) })
  }
  return out
}

// --------------------------------------------------------------- the history

function historyRows(reply) {
  if (reply === null || !reply.entries) return []
  return reply.entries
}

function historyLabel(entry) { return trackTitle(entry) }

function historySubtitle(entry) {
  var parts = []
  var sub = trackSubtitle(entry)
  if (sub) parts.push(sub)
  var when = relativeTime(entry ? entry.at : 0)
  if (when) parts.push(when)
  return parts.join(" · ")
}

// Relative rather than absolute: "14:32" needs the reader to know what time it
// is now, and the only question ever asked of this list is how long ago.
//
// `now` is passed in rather than read from the clock so this stays pure and
// testable; the panel supplies Date.now() / 1000.
function relativeTime(at, now) {
  var stamp = Number(at)
  if (!isFinite(stamp) || stamp <= 0) return ""
  var reference = (now === undefined) ? Math.floor(Date.now() / 1000) : now
  var delta = Math.max(0, Math.round(reference - stamp))

  if (delta < 45) return "just now"
  if (delta < 90) return "a minute ago"
  var minutes = Math.round(delta / 60)
  if (minutes < 60) return minutes + " min ago"
  var hours = Math.round(delta / 3600)
  if (hours < 24) return hours === 1 ? "an hour ago" : hours + " hours ago"
  var days = Math.round(delta / 86400)
  if (days === 1) return "yesterday"
  if (days < 7) return days + " days ago"
  var weeks = Math.round(days / 7)
  return weeks === 1 ? "a week ago" : weeks + " weeks ago"
}

// ------------------------------------------------------------------ the state
//
// What the bar icon and the button say. Kept here because "listening" is a state
// the panel enters optimistically — before the helper has said anything — and
// the rules for leaving it again are the fiddly part.

function buttonLabel(listening) { return listening ? "Cancel" : "Identify" }

function buttonIcon(listening) {
  // md-stop-circle-outline while listening, md-music_note_search at rest.
  return listening ? "\u{F0667}" : "\u{F1227}"
}

function barIcon(listening, hasMatch) {
  // Plain note at rest, microphone while capturing, check after a match.
  if (listening) return "\u{F036C}"
  return hasMatch ? "\u{F05E0}" : "\u{F0387}"
}

function progressFraction(elapsedMs, seconds) {
  // Only the recording part is knowable — the network round trip that follows is
  // not — so the bar fills to the end of the clip and then holds. Holding is
  // honest; a bar that creeps to 100% and waits there implies a deadline that
  // does not exist.
  var total = clampSeconds(seconds) * 1000
  if (!(total > 0)) return 0
  return Math.max(0, Math.min(1, Number(elapsedMs) / total))
}

function listenPhase(elapsedMs, seconds) {
  return progressFraction(elapsedMs, seconds) >= 1 ? "asking" : "recording"
}

function phaseLabel(phase) {
  if (phase === "streaming") return "Listening live…"
  return phase === "asking" ? "Asking Shazam…" : "Listening…"
}

// A listen that has run past every timeout the helper could impose is a helper
// that died without printing anything. The panel needs a way out that does not
// depend on hearing back.
function listenExpired(elapsedMs) {
  return Number(elapsedMs) > LISTEN_TIMEOUT_MS
}
