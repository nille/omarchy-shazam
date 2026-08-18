// The four outcomes of a listen, and what the panel says about each.
//
// This is the file the whole design turns on. Three of the four outcomes arrive
// from the helper with `ok: true`, and only the other fields tell them apart — so
// a panel that reads the obvious field gets "no match", "nothing was playing" and
// "a real failure" confused, and all three render as a card that says nothing.
// Pinning resultKind here is what stops a later refactor collapsing them.
//
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/qml
//
// Note: /usr/bin/qmltestrunner is Qt5 on Arch and exits silently on these files.
// The Qt6 binary under /usr/lib/qt6/bin is the one that works.
import QtQuick
import QtTest
import "../../Model.js" as Model

Item {
    // The four replies the helper actually emits, built the way cmd_identify builds
    // them so a change to its contract shows up as a failure here rather than as a
    // blank panel.
    function matchReply(track) {
        return {
            ok: true,
            matched: true,
            track: track || {
                title: "Airbag",
                artist: "Radiohead",
                source: "shazam"
            },
            via: "shazam",
            error: ""
        };
    }
    function noMatchReply() {
        return {
            ok: true,
            matched: false,
            track: null,
            via: "shazam",
            source: "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor",
            error: "",
            note: "no match"
        };
    }
    function silenceReply() {
        return {
            ok: true,
            matched: false,
            track: null,
            via: "shazam",
            source: "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor",
            error: "",
            note: "silence — nothing playing on this source"
        };
    }
    function errorReply(message) {
        return {
            ok: false,
            matched: false,
            track: null,
            via: "shazam",
            error: message || "songrec not found (pacman -S songrec)"
        };
    }

    TestCase {
        name: "ModelResult"

        // ---- the four kinds ----

        function test_a_match_is_a_match() {
            compare(Model.resultKind(matchReply()), "match");
        }

        function test_no_match_is_not_an_error() {
            // THE test. The helper says ok:true because it worked — it listened, it
            // asked, Shazam said no. Reading `ok` as "did we find something" turns every
            // unrecognized song into "Could not listen", which sends people to check
            // their audio setup over a song Shazam has never heard of.
            compare(Model.resultKind(noMatchReply()), "nomatch");
            compare(Model.resultTitle(noMatchReply()), "No match");
        }

        function test_silence_is_its_own_answer() {
            // Also ok:true, also matched:false — identical to no-match in both fields
            // the panel would think to read. The distinction lives in `note`, and it is
            // worth keeping because the two have opposite fixes: no match means try a
            // different part of the song, silence means you are listening to the wrong
            // source.
            compare(Model.resultKind(silenceReply()), "silence");
            compare(Model.resultTitle(silenceReply()), "Nothing playing");
        }

        function test_a_real_failure_is_an_error() {
            compare(Model.resultKind(errorReply()), "error");
            compare(Model.resultTitle(errorReply()), "Could not listen");
        }

        function test_a_missing_reply_is_an_error() {
            // parseReply returns null when the helper did not run at all. That is not an
            // outcome the helper can report — by definition — so the panel has to supply
            // the words.
            compare(Model.resultKind(null), "error");
            compare(Model.resultDetail(null), "The helper did not reply");
        }

        function test_matched_without_a_track_is_not_a_match() {
            // Belt and braces against a helper bug: `matched: true` with nothing attached
            // would otherwise draw a card titled "Unknown track" with no way to tell it
            // from a real answer.
            var reply = matchReply();
            reply.track = null;
            compare(Model.resultKind(reply), "nomatch");
        }

        // ---- what the detail line says ----

        function test_silence_names_the_source_rather_than_the_symptom() {
            // "Nothing was audible on this computer" points at the setting that is
            // wrong. Restating "no audio detected" tells the reader what they already
            // know from the title.
            var detail = Model.resultDetail(silenceReply());
            compare(detail, "Nothing was audible on this computer");
        }

        function test_silence_on_the_mic_says_so() {
            var reply = silenceReply();
            reply.source = "alsa_input.usb-EMEET_HD_Webcam_eMeet_C960-02.analog-stereo";
            compare(Model.resultDetail(reply), "Nothing was audible on the microphone");
        }

        function test_an_error_shows_the_helpers_own_words() {
            // The helper knows what went wrong and the panel does not, so it is passed
            // through rather than mapped to something friendlier and vaguer.
            compare(Model.resultDetail(errorReply("parec not found (install pipewire-pulse or pulseaudio)")), "parec not found (install pipewire-pulse or pulseaudio)");
        }

        function test_a_match_details_the_artist() {
            compare(Model.resultDetail(matchReply()), "Radiohead");
        }

        // ---- stickiness ----

        function test_only_a_match_survives_the_panel_closing() {
            // A failure is worth nothing on the next open: the next thing anyone does is
            // press the button again, and a stale error above a fresh attempt reads as
            // the attempt failing.
            verify(Model.resultSticky(matchReply()));
            verify(!Model.resultSticky(noMatchReply()));
            verify(!Model.resultSticky(silenceReply()));
            verify(!Model.resultSticky(errorReply()));
            verify(!Model.resultSticky(null));
        }
    }

    TestCase {
        name: "ModelParseReply"

        function test_a_json_object_parses() {
            var reply = Model.parseReply('{"ok": true, "matched": false}');
            verify(reply !== null);
            compare(reply.ok, true);
        }

        function test_empty_output_is_no_reply() {
            // The helper always prints something, so empty stdout means it never ran —
            // a missing file, a bad interpreter, a chmod. Distinct from every error the
            // helper itself would have reported as data.
            compare(Model.parseReply(""), null);
            compare(Model.parseReply(null), null);
        }

        function test_garbage_is_no_reply() {
            compare(Model.parseReply("Traceback (most recent call last):"), null);
            compare(Model.parseReply("{unterminated"), null);
        }

        function test_a_bare_array_is_no_reply() {
            // The contract is one JSON *object*. An array parses fine and then answers
            // `undefined` to every field, which would read as a successful listen with
            // nothing in it.
            compare(Model.parseReply("[1, 2, 3]"), null);
            compare(Model.parseReply('"a string"'), null);
        }
    }

    TestCase {
        name: "ModelNotify"

        function test_every_background_outcome_notifies() {
            var replies = [matchReply(), noMatchReply(), silenceReply(), errorReply(), null];
            for (var i = 0; i < replies.length; i++)
                compare(Model.notifyArgs(replies[i])[0], "omarchy-notification-send");
        }

        function test_the_notification_carries_the_track() {
            var argv = Model.notifyArgs(matchReply());
            compare(argv[0], "omarchy-notification-send");
            compare(argv[argv.length - 2], "Airbag");
            verify(argv[argv.length - 1].indexOf("Radiohead") === 0);
            verify(argv.indexOf("--exec") > 0);
        }

        function test_the_body_says_where_the_answer_came_from() {
            // MPRIS and Shazam are not equally trustworthy — a stream whose metadata is
            // the station name is a confident wrong answer — so the source is on the
            // notification too, not just in the panel.
            var argv = Model.notifyArgs(matchReply({
                title: "Airbag",
                artist: "Radiohead",
                source: "mpris",
                player: "spotify"
            }));
            verify(argv[argv.length - 1].indexOf("from spotify") >= 0);
        }

        function test_failures_are_actionable() {
            var argv = Model.notifyArgs(errorReply());
            verify(argv.indexOf("-g") > 0);
            compare(argv[argv.length - 2], "Could not listen");
            verify(argv[argv.length - 1].length > 0);
        }
    }
}
