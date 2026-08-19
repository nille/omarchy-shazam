// Track formatting, relative times, and the listening state machine.
//
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/qml
import QtQuick
import QtTest
import "../../Model.js" as Model

Item {
    TestCase {
        name: "ModelTrack"

        function test_the_title_is_the_title() {
            compare(Model.trackTitle({
                title: "Airbag"
            }), "Airbag");
        }

        function test_a_track_without_a_title_still_has_a_label() {
            // Never reached through the panel — resultKind rejects a titleless match — but
            // the history is written by the helper and read back, so a hand-edited or
            // half-written history.json must not produce an empty row.
            compare(Model.trackTitle(null), "Unknown track");
            compare(Model.trackTitle({}), "Unknown track");
        }

        function test_the_subtitle_joins_what_is_there() {
            compare(Model.trackSubtitle({
                title: "Airbag",
                artist: "Radiohead",
                album: "OK Computer",
                year: 1997
            }), "Radiohead · OK Computer · 1997");
        }

        function test_missing_fields_leave_no_separators_behind() {
            // MPRIS routinely supplies a title and nothing else, and SongRec omits the
            // album for singles. A join that assumed all four gives " ·  · " and looks
            // like a rendering fault.
            compare(Model.trackSubtitle({
                title: "Airbag"
            }), "");
            compare(Model.trackSubtitle({
                title: "Airbag",
                artist: "Radiohead"
            }), "Radiohead");
            compare(Model.trackSubtitle({
                title: "Airbag",
                year: 1997
            }), "1997");
        }

        function test_an_album_named_after_the_track_is_dropped() {
            // Singles are published with album == title constantly, and "Airbag · Airbag"
            // reads as a bug rather than as a fact about the release.
            compare(Model.trackSubtitle({
                title: "Airbag",
                artist: "Radiohead",
                album: "Airbag"
            }), "Radiohead");
        }

        function test_the_source_is_named() {
            compare(Model.trackVia({
                title: "x",
                source: "mpris",
                player: "spotify"
            }), "from spotify");
            compare(Model.trackVia({
                title: "x",
                source: "mpris"
            }), "from your player");
            compare(Model.trackVia({
                title: "x",
                source: "shazam"
            }), "via Shazam");
            compare(Model.trackVia(null), "");
        }

        function test_only_remote_art_counts_as_art() {
            // Browsers publish `mpris:artUrl` as a file:// path into /tmp, which is gone
            // by the time anyone scrolls back to it. An Image bound to a deleted temp file
            // draws nothing and logs nothing, which is worse than drawing no art on
            // purpose.
            verify(Model.trackHasArt({
                art: "https://is1-ssl.mzstatic.com/image/cover.jpg"
            }));
            verify(!Model.trackHasArt({
                art: "file:///tmp/.org.chromium.Chromium.z8Q922"
            }));
            verify(!Model.trackHasArt({
                art: "https://127.0.0.1/cover.jpg"
            }));
            verify(!Model.trackHasArt({}));
            verify(!Model.trackHasArt(null));
        }

        function test_the_link_prefers_the_real_url() {
            compare(Model.searchUrl({
                title: "Airbag",
                url: "https://www.shazam.com/track/123"
            }), "https://www.shazam.com/track/123");
        }

        function test_a_track_without_a_url_gets_a_search() {
            // MPRIS never supplies one, so half the history would otherwise have a dead
            // row. A search for the title and artist is always answerable.
            var url = Model.searchUrl({
                title: "Airbag",
                artist: "Radiohead"
            });
            verify(url.indexOf("https://www.shazam.com/search?q=") === 0);
            verify(url.indexOf("Airbag") > 0);
        }

        function test_an_untrusted_track_url_gets_a_search() {
            var url = Model.searchUrl({
                title: "Airbag",
                url: "file:///etc/passwd"
            });
            verify(url.indexOf("https://www.shazam.com/search?q=") === 0);
        }

        function test_the_search_query_is_escaped() {
            // Titles contain &, ?, # and spaces as a matter of course.
            var url = Model.searchUrl({
                title: "Q & A",
                artist: "#1 Band"
            });
            compare(url.indexOf(" "), -1);
            compare(url.indexOf("&", url.indexOf("?q=")), -1);
        }
    }

    TestCase {
        name: "ModelSourceLabel"

        function test_the_aliases_read_as_words() {
            compare(Model.sourceLabel("desktop"), "this computer");
            compare(Model.sourceLabel("mic"), "the microphone");
        }

        function test_a_monitor_node_is_this_computer() {
            // The only thing worth saying about a PipeWire node name in a 340px panel is
            // which end of the machine it is, and `.monitor` is exactly that distinction:
            // a monitor source carries what a sink is playing.
            compare(Model.sourceLabel("alsa_output.usb-Other_World_Computing_OWC_Thunderbolt_3_Audio_Device-00.analog-stereo.monitor"), "this computer");
        }

        function test_anything_else_is_a_microphone() {
            compare(Model.sourceLabel("alsa_input.usb-EMEET_HD_Webcam_eMeet_C960-02.analog-stereo"), "the microphone");
        }

        function test_an_empty_name_does_not_produce_an_empty_sentence() {
            // resultDetail concatenates this into "Nothing was audible on …", which would
            // otherwise trail off mid-sentence when the helper reported no source.
            compare(Model.sourceLabel(""), "this computer");
            compare(Model.sourceLabel(undefined), "this computer");
        }
    }

    TestCase {
        name: "ModelHistory"

        function test_rows_come_from_entries() {
            var rows = Model.historyRows({
                ok: true,
                entries: [
                    {
                        title: "a"
                    },
                    {
                        title: "b"
                    }
                ]
            });
            compare(rows.length, 2);
        }

        function test_a_missing_or_failed_reply_is_an_empty_list() {
            // A Repeater bound to undefined warns on every change; bound to null it
            // silently keeps the last model, so a failed read would leave the previous
            // history on screen.
            compare(Model.historyRows(null).length, 0);
            compare(Model.historyRows({
                ok: false,
                error: "boom"
            }).length, 0);
            compare(Model.historyRows({
                ok: true
            }).length, 0);
        }

        function test_a_row_shows_the_track_and_the_time() {
            var line = Model.historySubtitle({
                title: "Airbag",
                artist: "Radiohead",
                at: Math.floor(Date.now() / 1000)
            });
            compare(line, "Radiohead · just now");
        }

        function test_a_row_without_a_timestamp_still_reads() {
            compare(Model.historySubtitle({
                title: "Airbag",
                artist: "Radiohead"
            }), "Radiohead");
        }
    }

    TestCase {
        name: "ModelRelativeTime"

        // `now` is passed explicitly throughout: a test that reads the clock is a test
        // that fails at some later hour for reasons unrelated to the code.
        readonly property int now: 1770000000

        function test_the_recent_past() {
            compare(Model.relativeTime(now, now), "just now");
            compare(Model.relativeTime(now - 44, now), "just now");
            compare(Model.relativeTime(now - 60, now), "a minute ago");
            compare(Model.relativeTime(now - 300, now), "5 min ago");
            compare(Model.relativeTime(now - 3600, now), "an hour ago");
            compare(Model.relativeTime(now - 7200, now), "2 hours ago");
        }

        function test_the_older_past() {
            compare(Model.relativeTime(now - 86400, now), "yesterday");
            compare(Model.relativeTime(now - 86400 * 3, now), "3 days ago");
            compare(Model.relativeTime(now - 86400 * 7, now), "a week ago");
            compare(Model.relativeTime(now - 86400 * 21, now), "3 weeks ago");
        }

        function test_a_missing_timestamp_says_nothing() {
            // Rather than "56 years ago", which is what a 0 stamp means literally and is
            // what a half-written history entry would show.
            compare(Model.relativeTime(0, now), "");
            compare(Model.relativeTime(undefined, now), "");
            compare(Model.relativeTime("nonsense", now), "");
        }

        function test_a_future_timestamp_does_not_count_backwards() {
            // Clock changes and a suspended laptop both produce these. "in -3 min" is the
            // giveaway that nothing guarded it.
            compare(Model.relativeTime(now + 500, now), "just now");
        }
    }

    TestCase {
        name: "ModelListenState"

        function test_the_bar_fills_across_the_clip() {
            compare(Model.progressFraction(0, 12), 0);
            compare(Model.progressFraction(6000, 12), 0.5);
            compare(Model.progressFraction(12000, 12), 1);
        }

        function test_the_bar_holds_at_full_rather_than_overflowing() {
            // Everything after the clip is the network round trip, whose length is not
            // knowable. A bar that kept growing would be inventing a deadline.
            compare(Model.progressFraction(30000, 12), 1);
            compare(Model.listenPhase(30000, 12), "asking");
            compare(Model.listenPhase(1000, 12), "recording");
        }

        function test_the_phase_has_words() {
            compare(Model.phaseLabel("recording"), "Listening…");
            compare(Model.phaseLabel("asking"), "Asking Shazam…");
        }

        function test_a_listen_eventually_gives_up() {
            // The escape hatch for a helper killed outright, which prints nothing and so
            // never clears the listening flag. Without it the panel says "Listening…"
            // until the shell restarts.
            verify(!Model.listenExpired(0));
            verify(!Model.listenExpired(30000));
            verify(Model.listenExpired(Model.LISTEN_TIMEOUT_MS + 1));
        }

        function test_the_timeout_outlasts_the_longest_possible_listen() {
            // 30s clip + SongRec's 30s network timeout is the helper's own ceiling. A
            // panel timeout shorter than that would report a failure over a listen that
            // was still going to succeed.
            verify(Model.LISTEN_TIMEOUT_MS >= 60000);
        }

        function test_the_bar_glyph_tracks_the_state_that_matters() {
            var listening = Model.barIcon(true, false);
            var found = Model.barIcon(false, true);
            var idle = Model.barIcon(false, false);
            compare(listening, "\u{F036C}");
            compare(found, "\u{F05E0}");
            compare(idle, "\u{F0387}");
            verify(listening !== idle);
            verify(found !== idle);
            compare(Model.barIcon(true, true), listening);
        }

        function test_the_button_says_what_it_is_doing() {
            compare(Model.buttonLabel(false), "Identify");
            compare(Model.buttonLabel(true), "Cancel");
            verify(Model.buttonIcon(true) !== Model.buttonIcon(false));
        }
    }

    TestCase {
        name: "ModelDefaultSource"

        function test_the_default_flag_wins() {
            compare(Model.defaultSourceName({
                sources: [
                    {
                        name: "a.monitor",
                        monitor: true,
                        "default": false
                    },
                    {
                        name: "b.monitor",
                        monitor: true,
                        "default": true
                    }
                ]
            }), "b.monitor");
        }

        function test_a_monitor_is_the_fallback() {
            // No default flagged happens when the default sink has no monitor exposed.
            // Any monitor beats a microphone, because the panel's own default is desktop
            // audio and a silent listen on a mic looks identical to a broken one.
            compare(Model.defaultSourceName({
                sources: [
                    {
                        name: "mic",
                        monitor: false,
                        "default": false
                    },
                    {
                        name: "b.monitor",
                        monitor: true,
                        "default": false
                    }
                ]
            }), "b.monitor");
        }

        function test_no_sources_is_an_empty_name() {
            compare(Model.defaultSourceName(null), "");
            compare(Model.defaultSourceName({
                sources: []
            }), "");
        }
    }
}
