"""Unit tests for scripts/listen.

Nothing here records audio or reaches the network. Every test either exercises a
pure function or substitutes a fake for the two things that leave the process —
`run` for every subprocess, and the history file for state — so the suite runs
identically with no sound server, no songrec installed, and no network.

Also asserted throughout: every subcommand returns a JSON-serializable dict and
`main()` exits 0. That is the helper's contract with the panel, and its violation
would show up as a blank widget rather than an error.

The recurring theme is a single upstream quirk. SongRec exits 0 whether or not it
matched, printing nothing to stdout and logging to stderr — so the exit code
carries no information at all, and "no match" and "songrec is broken" are
distinguished only by what stderr says. Nearly every recognition test here exists
because that distinction is invisible in review and, if collapsed, produces a
widget that silently says "not found" forever.

  python3 -m unittest discover -s tests
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import subprocess
import struct
import tempfile
import time
import unittest
import wave
from unittest import mock

HELPER = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts", "listen"
)


def load_helper():
    """Import scripts/listen as a module despite having no .py extension."""
    loader = importlib.machinery.SourceFileLoader("listen_helper", HELPER)
    spec = importlib.util.spec_from_loader("listen_helper", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


listen = load_helper()


class HistoryTempDir:
    """Point the module's history at a temp dir for the duration of a test."""

    def __enter__(self):
        self._tmp = tempfile.TemporaryDirectory()
        self._state, self._path = listen.STATE_DIR, listen.HISTORY_PATH
        listen.STATE_DIR = self._tmp.name
        listen.HISTORY_PATH = os.path.join(self._tmp.name, "history.json")
        return self._tmp.name

    def __exit__(self, *exc):
        listen.STATE_DIR, listen.HISTORY_PATH = self._state, self._path
        self._tmp.cleanup()
        return False


# --------------------------------------------------------------- source lists


class TestSources(unittest.TestCase):
    SHORT = "\n".join([
        "52\talsa_input.usb-OWC.mono-fallback\tPipeWire\ts32le 2ch 48000Hz\tIDLE",
        "60\talsa_output.usb-OWC.analog-stereo.monitor\tPipeWire\ts32le 2ch 48000Hz\tIDLE",
        "61\tomarchy_speaker_tuning.monitor\tPipeWire\tfloat32le 2ch 48000Hz\tIDLE",
    ])

    def test_monitors_come_before_microphones(self):
        # The common case is "what is this computer playing", so a monitor has to
        # be what an unqualified request resolves to. Order is also what the
        # panel draws, and a list that reshuffles between refreshes would move
        # the row under the cursor.
        rows = listen.parse_sources(self.SHORT, None)
        self.assertTrue(rows[0]["monitor"])
        self.assertTrue(rows[1]["monitor"])
        self.assertFalse(rows[-1]["monitor"])

    def test_the_monitor_suffix_is_what_identifies_a_monitor(self):
        # Not the description, which is localized, and not the index, which is
        # assigned in device-arrival order.
        rows = listen.parse_sources(self.SHORT, None)
        for row in rows:
            self.assertEqual(row["monitor"], row["name"].endswith(".monitor"))

    def test_the_default_sinks_monitor_is_flagged(self):
        rows = listen.parse_sources(
            self.SHORT, "alsa_output.usb-OWC.analog-stereo.monitor")
        flagged = [r for r in rows if r["default"]]
        self.assertEqual(len(flagged), 1)
        self.assertEqual(flagged[0]["name"], "alsa_output.usb-OWC.analog-stereo.monitor")

    def test_a_missing_default_flags_nothing_rather_than_guessing(self):
        # `pactl get-default-sink` can fail, and a wrong "default" badge is worse
        # than none: it is the row the user will press without reading.
        rows = listen.parse_sources(self.SHORT, None)
        self.assertEqual([r for r in rows if r["default"]], [])

    def test_malformed_lines_are_skipped_not_fatal(self):
        rows = listen.parse_sources("garbage\n\n52\tname.monitor", None)
        self.assertEqual([r["name"] for r in rows], ["name.monitor"])

    def test_structured_sources_include_descriptions_and_separate_defaults(self):
        raw = json.dumps([
            {
                "name": "speakers.monitor",
                "description": "Laptop speakers monitor",
                "properties": {},
            },
            {
                "name": "laptop.mic",
                "description": "Laptop microphone",
                "properties": {},
            },
            {
                "name": "buds.mic",
                "properties": {"device.description": "Pixel Buds"},
            },
        ])
        rows = listen.parse_source_details(
            raw, "speakers.monitor", "buds.mic")
        self.assertEqual([r["description"] for r in rows],
                         ["Laptop speakers monitor", "Laptop microphone", "Pixel Buds"])
        self.assertTrue(rows[0]["default"])
        self.assertFalse(rows[1]["default"])
        self.assertTrue(rows[2]["default"])

    def test_malformed_structured_source_output_is_empty(self):
        self.assertEqual(listen.parse_source_details("not json", None, None), [])


class TestResolveSource(unittest.TestCase):
    ROWS = [
        {"name": "sink.monitor", "monitor": True, "default": True},
        {"name": "other.monitor", "monitor": True, "default": False},
        {"name": "mic.source", "monitor": False, "default": False},
    ]

    def resolve(self, requested, rows=None):
        with mock.patch.object(listen, "list_sources", return_value=
                               self.ROWS if rows is None else rows):
            return listen.resolve_source(requested)

    def test_no_request_takes_the_default_sinks_monitor(self):
        self.assertEqual(self.resolve(None), ("sink.monitor", ""))

    def test_desktop_and_default_are_aliases_for_the_same_thing(self):
        # The panel's switch is a two-way choice and a keybinding should not have
        # to carry a PipeWire node name to use it.
        for alias in ("desktop", "default", ""):
            self.assertEqual(self.resolve(alias), ("sink.monitor", ""))

    def test_mic_takes_the_first_non_monitor(self):
        self.assertEqual(self.resolve("mic"), ("mic.source", ""))

    def test_mic_prefers_the_default_microphone(self):
        rows = [
            {"name": "sink.monitor", "monitor": True, "default": True},
            {"name": "first.mic", "monitor": False, "default": False},
            {"name": "default.mic", "monitor": False, "default": True},
        ]
        self.assertEqual(self.resolve("mic", rows), ("default.mic", ""))

    def test_an_explicit_node_name_is_honoured(self):
        self.assertEqual(self.resolve("other.monitor"), ("other.monitor", ""))

    def test_an_unknown_name_is_an_error_not_a_silent_fallback(self):
        # Falling back to the default here would record the wrong thing and
        # report success, which is the failure mode that wastes the most time:
        # the answer looks plausible and is about different audio.
        node, err = self.resolve("no.such.node")
        self.assertIsNone(node)
        self.assertIn("no.such.node", err)

    def test_mic_with_no_microphone_says_so(self):
        node, err = self.resolve("mic", rows=[self.ROWS[0]])
        self.assertIsNone(node)
        self.assertIn("microphone", err)

    def test_no_sources_at_all_is_an_error(self):
        node, err = self.resolve(None, rows=[])
        self.assertIsNone(node)
        self.assertTrue(err)

    def test_a_default_that_is_gone_falls_back_to_another_monitor(self):
        # Unplugging a dock between refreshes is ordinary. Any monitor beats
        # refusing to listen, and the reply names which one was used.
        rows = [{"name": "other.monitor", "monitor": True, "default": False}]
        self.assertEqual(self.resolve(None, rows=rows), ("other.monitor", ""))


# ----------------------------------------------------------- songrec's output


class TestParseSongrec(unittest.TestCase):
    def test_a_match_becomes_a_track(self):
        raw = json.dumps({"track": {
            "title": "Bohemian Rhapsody", "subtitle": "Queen",
            "url": "https://www.shazam.com/track/5933917",
            "images": {"coverarthq": "https://example/hq.jpg"}}})
        track = listen.parse_songrec(raw)
        self.assertEqual(track["title"], "Bohemian Rhapsody")
        self.assertEqual(track["artist"], "Queen")
        self.assertEqual(track["art"], "https://example/hq.jpg")
        self.assertEqual(track["source"], "shazam")

    def test_empty_stdout_is_no_match(self):
        # THE test. songrec prints nothing and exits 0 when it does not
        # recognize the clip, so empty stdout is the only no-match signal there
        # is. Reading the exit code instead reports every failed lookup as a
        # success with no track, which renders as a blank card.
        self.assertEqual(listen.parse_songrec(""), {})
        self.assertEqual(listen.parse_songrec("   \n"), {})

    def test_an_empty_matches_list_is_no_match(self):
        # The legacy subcommand prints Shazam's own reply, which is a 200 with an
        # empty list rather than an error.
        self.assertEqual(
            listen.parse_songrec(json.dumps({"matches": [], "tagid": "x"})), {})

    def test_a_track_without_a_title_is_not_a_match(self):
        # Half-filled metadata renders as a card with an artist and no song,
        # which reads as a bug in the widget rather than a thin reply.
        self.assertEqual(listen.parse_songrec(json.dumps({"track": {
            "subtitle": "Queen"}})), {})

    def test_unparseable_output_is_no_match_rather_than_a_crash(self):
        # A version bump that changes the output shape must degrade to "not
        # found", not take the panel down with a traceback.
        for raw in ("not json", "[1,2,3]", "null", '"a string"', "{"):
            self.assertEqual(listen.parse_songrec(raw), {})

    def test_a_flat_object_works_as_well_as_a_nested_one(self):
        # `recognize --json` is flat; the legacy command nests under "track".
        # Both are accepted because both are documented interfaces.
        track = listen.parse_songrec(json.dumps({"title": "T", "subtitle": "A"}))
        self.assertEqual((track["title"], track["artist"]), ("T", "A"))

    def test_the_standard_art_key_is_used_when_the_hq_one_is_absent(self):
        raw = json.dumps({"track": {"title": "T", "images": {"coverart": "u"}}})
        self.assertEqual(listen.parse_songrec(raw)["art"], "u")


class TestIdentifyFile(unittest.TestCase):
    """The no-match / real-failure split, which only stderr can settle."""

    def identify(self, rc, out, err):
        with mock.patch.object(listen, "have", return_value=True), \
             mock.patch.object(listen, "run", return_value=(rc, out, err)):
            return listen.identify_file("/tmp/clip.wav")

    def test_the_known_no_match_line_is_not_an_error(self):
        # Both empty is the contract for "we asked and it does not know".
        track, err = self.identify(
            0, "", "[2026-01-01T00:00:00Z ERROR songrec::cli_main] Error: No match for this song")
        self.assertEqual(track, {})
        self.assertEqual(err, "")

    def test_any_other_stderr_is_surfaced_as_an_error(self):
        # A corrupt clip, a dead network, a changed endpoint: all print
        # something else and all exit 0. Treating them as "no match" is how a
        # broken install looks like a quiet, permanent failure to recognize
        # anything.
        track, err = self.identify(
            0, "", "[2026-01-01T00:00:00Z ERROR songrec::cli_main] "
                   "Error: The format of the data has not been recognized.")
        self.assertEqual(track, {})
        self.assertIn("format of the data", err)

    def test_the_log_prefix_is_stripped_from_what_the_panel_shows(self):
        # The timestamp and module path are noise in a bar popout.
        _, err = self.identify(0, "", "[2026-01-01T00:00:00Z ERROR x::y] Error: boom")
        self.assertFalse(err.startswith("["))
        self.assertIn("boom", err)

    def test_a_timeout_is_its_own_message(self):
        track, err = self.identify(-1, "", "")
        self.assertEqual(track, {})
        self.assertIn("timed out", err)

    def test_a_missing_songrec_is_an_actionable_error(self):
        # Names the package, because this is the one dependency the plugin
        # cannot install for you.
        with mock.patch.object(listen, "have", return_value=False):
            track, err = listen.identify_file("/tmp/clip.wav")
        self.assertEqual(track, {})
        self.assertIn("songrec", err)

    def test_silence_on_both_streams_is_no_match(self):
        # Defensive: nothing on stdout and nothing on stderr means we learned
        # nothing, which is closer to "no match" than to a fault worth showing.
        self.assertEqual(self.identify(0, "", ""), ({}, ""))

    def test_a_nonzero_exit_without_stderr_is_still_an_error(self):
        track, err = self.identify(7, "", "")
        self.assertEqual(track, {})
        self.assertIn("status 7", err)

    def test_nonempty_unknown_output_is_not_reported_as_no_match(self):
        track, err = self.identify(0, '{"new_shape": true}', "")
        self.assertEqual(track, {})
        self.assertIn("unsupported", err)


# ---------------------------------------------------------------------- MPRIS


class TestMpris(unittest.TestCase):
    # `busctl --json=short get-property ... Metadata` output. Every value is a
    # {type, data} variant, which is what the parser unwraps.
    FULL = json.dumps({"type": "a{sv}", "data": {
        "xesam:title": {"type": "s", "data": "Bohemian Rhapsody"},
        "xesam:artist": {"type": "as", "data": ["Queen"]},
        "xesam:album": {"type": "s", "data": "A Night at the Opera"},
        "mpris:length": {"type": "x", "data": 354000000},
    }})
    # What Chromium publishes: art and length, no title. Copied from this host.
    BROWSER = json.dumps({"type": "a{sv}", "data": {
        "mpris:artUrl": {"type": "s",
                         "data": "file:///tmp/.org.chromium.Chromium.z8Q922"},
        "mpris:length": {"type": "x", "data": 0},
    }})

    def test_a_full_metadata_reply_is_parsed(self):
        track = listen.parse_mpris_metadata(self.FULL)
        self.assertEqual(track["title"], "Bohemian Rhapsody")
        self.assertEqual(track["artist"], "Queen")
        self.assertEqual(track["album"], "A Night at the Opera")

    def test_a_reply_without_a_title_is_no_answer(self):
        # The reason MPRIS cannot be the only path. A browser tab playing music
        # publishes an art URL and a length; accepting that as a match would put
        # an empty card on screen *and* skip the recording that would have
        # identified the track.
        self.assertEqual(listen.parse_mpris_metadata(self.BROWSER), {})

    def test_several_artists_are_joined(self):
        # A collaboration is an array of two, and this is the case that caught a
        # regex parser swallowing the key after the array into its value.
        raw = json.dumps({"data": {
            "xesam:title": {"type": "s", "data": "T"},
            "xesam:artist": {"type": "as", "data": ["A", "B"]}}})
        self.assertEqual(listen.parse_mpris_metadata(raw)["artist"], "A, B")

    def test_an_artist_sent_as_a_bare_string_still_works(self):
        # xesam:artist is specified as an array; players ship what they ship.
        raw = json.dumps({"data": {
            "xesam:title": {"type": "s", "data": "T"},
            "xesam:artist": {"type": "s", "data": "Solo"}}})
        self.assertEqual(listen.parse_mpris_metadata(raw)["artist"], "Solo")

    def test_garbage_is_empty_rather_than_a_crash(self):
        for raw in ("", "not even close", "[]", "null", '{"data": "wrong type"}',
                    '{"no data key": 1}'):
            self.assertEqual(listen.parse_mpris_metadata(raw), {})

    def test_only_a_playing_player_answers(self):
        # A paused player holds the track you were listening to a minute ago,
        # which is a confidently wrong answer to "what is this".
        calls = []

        def fake_run(argv, timeout):
            calls.append(argv[-1])
            if argv[-1] == "PlaybackStatus":
                return 0, 's "Paused"', ""
            return 0, self.FULL, ""

        with mock.patch.object(listen, "mpris_players", return_value=["org.mpris.MediaPlayer2.x"]), \
             mock.patch.object(listen, "run", side_effect=fake_run):
            self.assertEqual(listen.mpris_now_playing(), {})
        self.assertNotIn("Metadata", calls)  # never even asked

    def test_a_playing_player_is_reported_with_its_name(self):
        def fake_run(argv, timeout):
            if argv[-1] == "PlaybackStatus":
                return 0, 's "Playing"', ""
            return 0, self.FULL, ""

        with mock.patch.object(listen, "mpris_players",
                               return_value=["org.mpris.MediaPlayer2.spotify"]), \
             mock.patch.object(listen, "run", side_effect=fake_run):
            track = listen.mpris_now_playing()
        self.assertEqual(track["title"], "Bohemian Rhapsody")
        self.assertEqual(track["source"], "mpris")
        self.assertEqual(track["player"], "spotify")

    def test_a_titleless_playing_player_does_not_block_the_next_one(self):
        # Chromium and Spotify at once: the browser is playing something without
        # metadata and must not be the answer just for being first on the bus.
        replies = {
            "org.mpris.MediaPlayer2.chromium": self.BROWSER,
            "org.mpris.MediaPlayer2.spotify": self.FULL,
        }

        def fake_run(argv, timeout):
            if argv[-1] == "PlaybackStatus":
                return 0, 's "Playing"', ""
            # Found by name, not by position: the argument list grew a flag once
            # already and an index would have gone on matching the wrong thing.
            player = next(a for a in argv if a.startswith("org.mpris.MediaPlayer2."))
            return 0, replies[player], ""

        with mock.patch.object(listen, "mpris_players", return_value=list(replies)), \
             mock.patch.object(listen, "run", side_effect=fake_run):
            self.assertEqual(listen.mpris_now_playing()["player"], "spotify")


# ------------------------------------------------------------------- silence


class TestPeakAmplitude(unittest.TestCase):
    def write_wav(self, path, samples, width=2):
        with wave.open(path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(width)
            w.setframerate(listen.RATE)
            if width == 2:
                w.writeframes(struct.pack(f"<{len(samples)}h", *samples))
            else:
                w.writeframes(bytes(samples))

    def test_digital_silence_reads_as_zero(self):
        # A monitor for a sink nothing is playing through produces a perfectly
        # valid file of zeroes, and Shazam answers "no match" to it after a
        # network round trip. Catching it locally turns a confusing non-answer
        # into "nothing was playing".
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "s.wav")
            self.write_wav(p, [0] * 100)
            self.assertEqual(listen.peak_amplitude(p), 0)

    def test_a_loud_clip_reads_high(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "l.wav")
            self.write_wav(p, [0, 12000, -9000, 3000])
            self.assertEqual(listen.peak_amplitude(p), 12000)

    def test_a_negative_peak_counts(self):
        # Waveforms are not symmetric and a clip whose loudest excursion is
        # negative is not silence.
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "n.wav")
            self.write_wav(p, [0, -20000, 5])
            self.assertEqual(listen.peak_amplitude(p), 20000)

    def test_an_unreadable_file_does_not_veto_the_lookup(self):
        # This check is an optimization, not a gate. When it cannot tell, the
        # clip goes to Shazam — which is the answer we actually wanted.
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "bad.wav")
            with open(p, "w") as f:
                f.write("not a wav")
            self.assertGreater(listen.peak_amplitude(p), 0)

    def test_an_unexpected_sample_width_defers_to_shazam(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "w8.wav")
            self.write_wav(p, [128] * 50, width=1)
            self.assertGreater(listen.peak_amplitude(p), 0)


# ------------------------------------------------------------------- history


class TestHistory(unittest.TestCase):
    def test_a_track_gains_an_id_and_a_timestamp(self):
        with HistoryTempDir():
            entry = listen.remember({"title": "T", "artist": "A"})
            self.assertTrue(entry["id"])
            self.assertGreater(entry["at"], 0)

    def test_newest_is_first(self):
        # The panel draws this list top-down and the interesting entry is the one
        # you just added.
        with HistoryTempDir():
            listen.remember({"title": "old"})
            listen.remember({"title": "new"})
            self.assertEqual([e["title"] for e in listen.load_history()],
                             ["new", "old"])

    def test_a_second_press_during_the_same_song_does_not_duplicate(self):
        with HistoryTempDir():
            first = listen.remember({"title": "T", "artist": "A"})
            again = listen.remember({"title": "T", "artist": "A"})
            self.assertEqual(again["id"], first["id"])
            self.assertEqual(len(listen.load_history()), 1)

    def test_the_same_song_much_later_is_a_new_entry(self):
        # Hearing a track twice in an evening is worth two entries; the dedup is
        # about a double press, not about the song.
        with HistoryTempDir():
            first = listen.remember({"title": "T", "artist": "A"})
            stale = listen.load_history()
            stale[0]["at"] = first["at"] - 3600
            listen.save_history(stale)
            listen.remember({"title": "T", "artist": "A"})
            self.assertEqual(len(listen.load_history()), 2)

    def test_dedup_only_looks_at_the_newest_entry(self):
        # A different song in between means the first one really was heard again.
        with HistoryTempDir():
            listen.remember({"title": "A"})
            listen.remember({"title": "B"})
            listen.remember({"title": "A"})
            self.assertEqual([e["title"] for e in listen.load_history()],
                             ["A", "B", "A"])

    def test_the_history_is_capped(self):
        with HistoryTempDir():
            entries = [{"title": f"t{i}", "id": str(i), "at": i}
                       for i in range(listen.HISTORY_LIMIT + 20)]
            listen.save_history(entries)
            self.assertEqual(len(listen.load_history()), listen.HISTORY_LIMIT)

    def test_a_corrupt_history_reads_as_empty_rather_than_raising(self):
        # A half-written file must not take the panel down, and must not stop the
        # next identification from writing a good one over it.
        with HistoryTempDir() as td:
            with open(os.path.join(td, "history.json"), "w") as f:
                f.write("{ this is not json")
            self.assertEqual(listen.load_history(), [])
            listen.remember({"title": "T"})
            self.assertEqual(len(listen.load_history()), 1)

    def test_a_missing_history_is_empty_not_an_error(self):
        with HistoryTempDir():
            self.assertEqual(listen.load_history(), [])

    def test_non_dict_entries_are_filtered(self):
        with HistoryTempDir() as td:
            with open(os.path.join(td, "history.json"), "w") as f:
                json.dump({"entries": ["a string", {"title": "real"}, None]}, f)
            self.assertEqual([e["title"] for e in listen.load_history()], ["real"])

    def test_a_malformed_previous_timestamp_does_not_break_remembering(self):
        with HistoryTempDir():
            listen.save_history([{"title": "T", "artist": "A", "at": "bad"}])
            stored = listen.remember({"title": "T", "artist": "A"})
            self.assertIn("id", stored)
            self.assertEqual(len(listen.load_history()), 2)


# --------------------------------------------------------------- subcommands
#
# The contract the panel depends on: a JSON object on stdout and exit 0, whatever
# happened. Asserted per subcommand because each has its own failure path.


class TestSubcommandContract(unittest.TestCase):
    def invoke(self, argv):
        import io
        from contextlib import redirect_stdout

        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = listen.main(argv)
        return rc, json.loads(buf.getvalue())

    def test_every_subcommand_prints_json_and_exits_zero(self):
        with HistoryTempDir(), \
             mock.patch.object(listen, "list_sources", return_value=[]), \
             mock.patch.object(listen, "mpris_players", return_value=[]):
            for argv in (["sources"], ["now"], ["history"], ["forget", "--all"]):
                rc, payload = self.invoke(argv)
                self.assertEqual(rc, 0, argv)
                self.assertIsInstance(payload, dict, argv)
                self.assertIn("ok", payload, argv)

    def test_no_subcommand_is_still_json(self):
        # The panel parses stdout unconditionally, so even its own mistake has to
        # arrive as data.
        rc, payload = self.invoke([])
        self.assertEqual(rc, 0)
        self.assertFalse(payload["ok"])

    def test_an_exception_inside_a_subcommand_is_reported_as_data(self):
        # main() catching everything is what keeps a bug here from rendering as a
        # blank widget with nothing in the journal.
        def boom(args):
            raise RuntimeError("kaboom")

        with mock.patch.object(listen, "cmd_history", boom):
            rc, payload = self.invoke(["history"])
        self.assertEqual(rc, 0)
        self.assertFalse(payload["ok"])
        self.assertIn("kaboom", payload["error"])

    def test_identify_reports_a_source_error_without_recording(self):
        with mock.patch.object(listen, "list_sources", return_value=[]), \
             mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "record") as rec:
            rc, payload = self.invoke(["identify"])
        rec.assert_not_called()
        self.assertFalse(payload["ok"])
        self.assertTrue(payload["error"])

    def test_identify_prefers_mpris_and_skips_recording(self):
        # The free path. Recording anyway would cost twelve seconds and a network
        # round trip to learn what a player already published.
        with HistoryTempDir(), \
             mock.patch.object(listen, "mpris_now_playing",
                               return_value={"title": "T", "source": "mpris"}), \
             mock.patch.object(listen, "record") as rec:
            rc, payload = self.invoke(["identify"])
        rec.assert_not_called()
        self.assertEqual(payload["via"], "mpris")
        self.assertTrue(payload["matched"])

    def test_no_mpris_forces_a_recording(self):
        # For "I know a player is running, identify what is actually audible" —
        # a video in a browser tab over a paused music app, say.
        with mock.patch.object(listen, "mpris_now_playing") as mp, \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "record", return_value="boom"):
            rc, payload = self.invoke(["identify", "--no-mpris"])
        mp.assert_not_called()
        self.assertEqual(payload["error"], "boom")

    def test_microphone_and_explicit_sources_skip_mpris(self):
        for source in ("mic", "named.monitor"):
            with mock.patch.object(listen, "mpris_now_playing") as mp, \
                 mock.patch.object(listen, "resolve_source",
                                   return_value=(source, "")), \
                 mock.patch.object(listen, "record", return_value="captured"):
                rc, payload = self.invoke(["identify", "--source", source])
            mp.assert_not_called()
            self.assertEqual(payload["error"], "captured")

    def test_silence_short_circuits_before_the_network(self):
        with mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "record", return_value=""), \
             mock.patch.object(listen, "peak_amplitude", return_value=0), \
             mock.patch.object(listen, "identify_file") as idf:
            rc, payload = self.invoke(["identify"])
        idf.assert_not_called()
        self.assertTrue(payload["ok"])
        self.assertFalse(payload["matched"])
        self.assertIn("silence", payload["note"])

    def test_a_match_is_recorded_in_the_history(self):
        with HistoryTempDir(), \
             mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "record", return_value=""), \
             mock.patch.object(listen, "peak_amplitude", return_value=9000), \
             mock.patch.object(listen, "identify_file",
                               return_value=({"title": "T", "source": "shazam"}, "")):
            rc, payload = self.invoke(["identify"])
            self.assertTrue(payload["matched"])
            self.assertEqual(len(listen.load_history()), 1)

    def test_streaming_uses_the_resolved_source_without_recording_a_clip(self):
        with HistoryTempDir(), \
             mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "identify_stream",
                               return_value=({"title": "T", "source": "shazam"}, "")) as live, \
             mock.patch.object(listen, "record") as rec:
            rc, payload = self.invoke(
                ["identify", "--stream", "--seconds", "6"])
        live.assert_called_once_with("sink.monitor", 6)
        rec.assert_not_called()
        self.assertTrue(payload["matched"])
        self.assertTrue(payload["streaming"])

    def test_streaming_timeout_is_a_no_match_not_an_error(self):
        with mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "identify_stream",
                               return_value=({}, "")):
            rc, payload = self.invoke(
                ["identify", "--stream", "--seconds", "6"])
        self.assertTrue(payload["ok"])
        self.assertFalse(payload["matched"])
        self.assertEqual(payload["note"], "no match")

    def test_a_no_match_is_not_recorded(self):
        with HistoryTempDir(), \
             mock.patch.object(listen, "mpris_now_playing", return_value={}), \
             mock.patch.object(listen, "resolve_source",
                               return_value=("sink.monitor", "")), \
             mock.patch.object(listen, "record", return_value=""), \
             mock.patch.object(listen, "peak_amplitude", return_value=9000), \
             mock.patch.object(listen, "identify_file", return_value=({}, "")):
            rc, payload = self.invoke(["identify"])
            self.assertFalse(payload["matched"])
            self.assertEqual(listen.load_history(), [])

    def test_the_clip_length_is_clamped(self):
        # --seconds comes from a keybinding as often as from the panel, and a
        # 0-second clip records nothing while a 600-second one hangs the popout.
        captured = {}

        def fake_record(source, seconds, path):
            captured["seconds"] = seconds
            return "stop here"

        for asked, expect in ((0, 3), (1, 3), (12, 12), (999, 30)):
            with mock.patch.object(listen, "mpris_now_playing", return_value={}), \
                 mock.patch.object(listen, "resolve_source",
                                   return_value=("s.monitor", "")), \
                 mock.patch.object(listen, "record", fake_record):
                self.invoke(["identify", "--seconds", str(asked)])
            self.assertEqual(captured["seconds"], expect, asked)


class TestStreamingRecognition(unittest.TestCase):
    def invoke(self, argv):
        import io
        from contextlib import redirect_stdout

        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = listen.main(argv)
        return rc, json.loads(buf.getvalue())

    def test_streaming_builds_the_exact_songrec_device_command(self):
        raw = json.dumps({"track": {
            "title": "Airbag", "subtitle": "Radiohead"}})
        with mock.patch.object(listen, "have", return_value=True), \
             mock.patch.object(listen, "run",
                               return_value=(0, raw, "")) as run:
            track, err = listen.identify_stream("sink.monitor", 12)
        run.assert_called_once_with(
            ["songrec", "recognize", "--json",
             "--audio-device", "sink.monitor"],
            timeout=12,
        )
        self.assertEqual(track["title"], "Airbag")
        self.assertEqual(err, "")

    def test_streaming_timeout_is_an_ordinary_no_match(self):
        with mock.patch.object(listen, "have", return_value=True), \
             mock.patch.object(listen, "run",
                               return_value=(-1, "", "")):
            track, err = listen.identify_stream("mic", 6)
        self.assertEqual(track, {})
        self.assertEqual(err, "")

    def test_streaming_reports_real_songrec_failures(self):
        with mock.patch.object(listen, "have", return_value=True), \
             mock.patch.object(listen, "run",
                               return_value=(1, "", "device unavailable")):
            track, err = listen.identify_stream("mic", 6)
        self.assertEqual(track, {})
        self.assertIn("device unavailable", err)

    def test_forget_needs_a_target(self):
        with HistoryTempDir():
            rc, payload = self.invoke(["forget"])
            self.assertFalse(payload["ok"])

    def test_forget_removes_one_entry_and_leaves_the_rest(self):
        with HistoryTempDir():
            kept = listen.remember({"title": "keep"})
            listen.save_history(
                [{"title": "drop", "id": "dropme", "at": kept["at"] + 1}]
                + listen.load_history())
            rc, payload = self.invoke(["forget", "--id", "dropme"])
            self.assertTrue(payload["ok"])
            self.assertEqual([e["title"] for e in listen.load_history()], ["keep"])

    def test_forgetting_an_unknown_id_is_an_error_not_a_silent_success(self):
        with HistoryTempDir():
            rc, payload = self.invoke(["forget", "--id", "nope"])
            self.assertFalse(payload["ok"])


class TestRunHelper(unittest.TestCase):
    """`run` never raises: every caller is on the path to a JSON reply."""

    def test_a_missing_binary_is_minus_two(self):
        self.assertEqual(listen.run(["/nonexistent/binary"], timeout=1)[0], -2)

    def test_a_timeout_is_minus_one(self):
        rc, _, _ = listen.run(["sleep", "5"], timeout=0.2)
        self.assertEqual(rc, -1)

    def test_output_is_captured_as_text(self):
        rc, out, _ = listen.run(["printf", "hello"], timeout=5)
        self.assertEqual((rc, out), (0, "hello"))

    def test_stopping_a_process_terminates_its_whole_group(self):
        process = subprocess.Popen(
            ["bash", "-c", "sleep 30 & echo $!; wait"],
            stdout=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        child = int(process.stdout.readline().strip())
        listen._stop_process(process)

        deadline = time.monotonic() + 1
        while os.path.exists(f"/proc/{child}") and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertFalse(os.path.exists(f"/proc/{child}"))


if __name__ == "__main__":
    unittest.main()
