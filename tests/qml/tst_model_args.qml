// The argv the panel hands to the helper and to the shell.
//
// Worth testing above the rest because these fail silently. A wrong flag produces a
// helper that runs, exits 0, prints valid JSON and answers a slightly different
// question — and the two setting writes are parsed as JSON by `omarchy-shell`, where
// a quoted "12" or a bare mic is the difference between a setting that persists and
// one that is dropped without a word.
//
//   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests/qml
import QtQuick
import QtTest
import "../../Model.js" as Model

Item {
    readonly property string helper: "/home/someone/.config/omarchy/plugins/nille.listen/scripts/listen"

    TestCase {
        name: "ModelIdentifyArgs"

        function test_the_subcommand_comes_first() {
            var argv = Model.identifyArgs(helper, "desktop", 12, false);
            compare(argv[0], helper);
            compare(argv[1], "identify");
        }

        function test_the_source_and_length_are_flags() {
            compare(Model.identifyArgs(helper, "mic", 6, false).join(" "), helper + " identify --source mic --seconds 6");
        }

        function test_no_mpris_is_only_added_when_asked() {
            var plain = Model.identifyArgs(helper, "desktop", 12, false);
            compare(plain.indexOf("--no-mpris"), -1);
            var skipped = Model.identifyArgs(helper, "desktop", 12, true);
            verify(skipped.indexOf("--no-mpris") > 0);
        }

        function test_streaming_is_only_added_when_asked() {
            var plain = Model.identifyArgs(helper, "desktop", 12, false, false);
            compare(plain.indexOf("--stream"), -1);
            var live = Model.identifyArgs(helper, "desktop", 12, false, true);
            verify(live.indexOf("--stream") > 0);
        }

        function test_an_empty_source_is_omitted_rather_than_passed_empty() {
            // `--source ""` reaches the helper as a request for a node named "", which
            // resolve_source answers with "unknown source: " rather than the default.
            // Leaving the flag off is what selects the default.
            var argv = Model.identifyArgs(helper, "", 12, false);
            compare(argv.indexOf("--source"), -1);
        }

        function test_the_length_is_always_a_string() {
            // Process.command is a string list. A number reaching it is a type error at
            // the QML boundary, not a coercion.
            var argv = Model.identifyArgs(helper, "mic", 12, false);
            compare(typeof argv[argv.length - 1], "string");
        }

        function test_the_length_is_clamped_before_it_is_sent() {
            // The helper clamps too, so this is belt and braces — but the panel's chips
            // and the persisted setting both feed this, and a stored 0 would otherwise
            // travel all the way to the helper to be silently corrected there, leaving
            // the panel's progress bar computing against a length nothing used.
            verify(Model.identifyArgs(helper, "mic", 0, false).indexOf("3") > 0);
            verify(Model.identifyArgs(helper, "mic", 999, false).indexOf("30") > 0);
        }
    }

    TestCase {
        name: "ModelClampSeconds"

        function test_the_range_is_three_to_thirty() {
            compare(Model.clampSeconds(0), 3);
            compare(Model.clampSeconds(1), 3);
            compare(Model.clampSeconds(3), 3);
            compare(Model.clampSeconds(12), 12);
            compare(Model.clampSeconds(30), 30);
            compare(Model.clampSeconds(999), 30);
            compare(Model.clampSeconds(-5), 3);
        }

        function test_a_missing_setting_falls_back_to_the_default() {
            // `setting()` returns its fallback for a missing key, but a shell.json
            // hand-edited to `"clipSeconds": null` or a string reaches here as NaN. The
            // clamp would otherwise pass NaN through Math.max/min unchanged, and the
            // progress bar would divide by it.
            compare(Model.clampSeconds(undefined), Model.DEFAULT_SECONDS);
            compare(Model.clampSeconds(null), 3);   // Number(null) is 0, which clamps
            compare(Model.clampSeconds("nonsense"), Model.DEFAULT_SECONDS);
        }

        function test_a_numeric_string_is_accepted() {
            // Every IPC argument arrives as a string, and so does a ButtonGroup value.
            compare(Model.clampSeconds("6"), 6);
        }

        function test_every_offered_length_survives_the_clamp() {
            // A chip whose value the clamp moves would leave the group with no selected
            // option — the chips would all read unselected while the setting was in fact
            // set.
            for (var i = 0; i < Model.CLIP_SECONDS.length; i++)
                compare(Model.clampSeconds(Model.CLIP_SECONDS[i]), Model.CLIP_SECONDS[i]);
            verify(Model.CLIP_SECONDS.indexOf(Model.DEFAULT_SECONDS) >= 0);
        }
    }

    TestCase {
        name: "ModelForgetArgs"

        function test_an_id_forgets_one_entry() {
            compare(Model.forgetArgs(helper, "abc123").join(" "), helper + " forget --id abc123");
        }

        function test_no_id_clears_everything() {
            // The helper refuses `forget` with neither flag — deliberately, since a bare
            // "forget" is ambiguous — so the panel has to choose one. An empty id means
            // the caller asked to clear the list.
            compare(Model.forgetArgs(helper, "").join(" "), helper + " forget --all");
            compare(Model.forgetArgs(helper, null).join(" "), helper + " forget --all");
        }
    }

    TestCase {
        name: "ModelSettingArgs"

        // Both of these go through `omarchy-shell shell setBarWidget`, which parses the
        // value argument as JSON. That is the trap: the write succeeds either way, so
        // getting the quoting wrong shows up as a setting that will not stick, with
        // nothing in any log to say why.

        function test_a_number_is_written_bare() {
            var argv = Model.secondsSettingArgs("nille.listen", 6);
            compare(argv[0], "omarchy-shell");
            compare(argv[argv.length - 3], "clipSeconds");
            // Bare 6, not "6": a quoted value stores the string, and while Number("6")
            // happens to work everywhere the panel reads it, the schema says integer and
            // the settings dialog would render a text field's worth of confusion.
            compare(argv[argv.length - 2], "6");
        }

        function test_a_string_is_written_quoted() {
            var argv = Model.sourceSettingArgs("nille.listen", true);
            compare(argv[argv.length - 3], "captureSource");
            // `mic` unquoted is not valid JSON, and the write is rejected outright — the
            // chip moves, the override times out two seconds later, and the source is
            // still whatever it was.
            compare(argv[argv.length - 2], '"mic"');
        }

        function test_a_microphone_node_is_written_quoted() {
            var argv = Model.microphoneSettingArgs("nille.listen", "bluez_input.04:C8:B0:2F:83:FB");
            compare(argv[argv.length - 3], Model.MICROPHONE_KEY);
            compare(argv[argv.length - 2], '"bluez_input.04:C8:B0:2F:83:FB"');
        }

        function test_a_notification_value_is_written_as_a_boolean() {
            var enabled = Model.notificationSettingArgs("nille.listen", true);
            compare(enabled[enabled.length - 3], Model.NOTIFICATIONS_KEY);
            compare(enabled[enabled.length - 2], "true");

            var disabled = Model.notificationSettingArgs("nille.listen", false);
            compare(disabled[disabled.length - 2], "false");
        }

        function test_the_key_is_not_one_the_bar_reserves() {
            // The literal reason this key is not called "source". BarModel.js's
            // customModuleType returns "qml" for any widget whose settings carry
            // `source`, `exec` or `type`, and customModulePath then loads that value as
            // a file path — so persisting source:"mic" replaced this panel with a
            // Loader pointed at `file://mic`. The widget disappeared from the bar,
            // taking its IpcHandler with it, and the only trace was a single
            // "file://mic: No such file or directory" WARN.
            //
            // This is a shell-wide namespace with no prefixing, so the test is on the
            // name and not on behavior no unit test here can reach.
            var reserved = ["source", "exec", "type"];
            var argv = Model.sourceSettingArgs("nille.listen", true);
            var key = argv[argv.length - 3];
            compare(reserved.indexOf(key), -1);
            compare(key, Model.SOURCE_KEY);
        }

        function test_the_selector_is_last_and_empty() {
            // `{}` means every instance of this widget, which is right because there is
            // one pair of ears. An omitted selector is a different arity and the call
            // fails.
            var argv = Model.sourceSettingArgs("nille.listen", false);
            compare(argv[argv.length - 1], "{}");
            compare(argv[argv.length - 2], '"desktop"');
        }

        function test_the_written_length_is_clamped() {
            // Otherwise h/l past the end of the chip row, or an IPC caller, could persist
            // a value the schema rejects — and the widget settings dialog refuses to open
            // on a value outside its own min/max.
            // Indexed from the end, like the tests above: the fixed prefix has grown a
            // flag before (`-q`), and a positional index counts from the wrong side of it.
            var argv = Model.secondsSettingArgs("nille.listen", 999);
            compare(argv[argv.length - 2], "30");
        }
    }

    TestCase {
        name: "ModelSourceOptions"

        function test_every_option_carries_a_value() {
            // ButtonGroup reads `value`, and an option object without one stringifies to
            // "undefined" — so every chip reports "undefined" on click and the panel sets
            // its source to nothing. This exact bug shipped in the PIXY plugin's tab bar
            // once; naming the field what the consumer reads is the fix that cannot come
            // back, and this test is what says so.
            var all = Model.sourceOptions().concat(Model.clipOptions());
            for (var i = 0; i < all.length; i++) {
                verify(all[i].value !== undefined);
                compare(typeof all[i].value, "string");
                verify(all[i].label !== undefined);
            }
        }

        function test_the_source_values_are_the_helpers_aliases() {
            // The chip value goes straight to `--source`, so these two strings are the
            // helper's vocabulary and not labels chosen here.
            var options = Model.sourceOptions();
            compare(options[0].value, Model.sourceAlias(false));
            compare(options[1].value, Model.sourceAlias(true));
        }

        function test_the_clip_values_round_trip_through_the_group() {
            // ButtonGroup hands back a string, which the panel turns into a number. Both
            // directions have to agree or the selected chip is never the set one.
            var options = Model.clipOptions();
            for (var i = 0; i < options.length; i++)
                compare(String(Model.clampSeconds(Number(options[i].value))), options[i].value);
        }

        function test_a_custom_manifest_value_still_has_a_selected_chip() {
            var options = Model.clipOptions(9);
            var values = options.map(function (option) {
                return option.value;
            });
            verify(values.indexOf("9") >= 0);
        }

        function test_microphone_options_use_descriptions_and_mark_the_default() {
            var rows = [
                {
                    name: "sink.monitor",
                    description: "Speakers",
                    monitor: true,
                    "default": true
                },
                {
                    name: "mic.one",
                    description: "Laptop microphone",
                    monitor: false,
                    "default": true
                },
                {
                    name: "mic.two",
                    description: "Headset",
                    monitor: false,
                    "default": false
                }
            ];
            var options = Model.microphoneOptions(rows);
            compare(options.length, 2);
            compare(options[0].value, "mic.one");
            compare(options[0].label, "Laptop microphone (system default)");
            compare(options[1].label, "Headset");
        }

        function test_configured_microphone_wins_then_falls_back_to_default() {
            var rows = [
                {
                    name: "mic.one",
                    monitor: false,
                    "default": true
                },
                {
                    name: "mic.two",
                    monitor: false,
                    "default": false
                }
            ];
            compare(Model.selectedMicrophone(rows, "mic.two"), "mic.two");
            compare(Model.selectedMicrophone(rows, "unplugged"), "mic.one");
            compare(Model.selectedMicrophone([], "unplugged"), "unplugged");
            compare(Model.selectedMicrophone([], ""), "mic");
        }

        function test_microphone_label_hides_the_pipewire_node_name() {
            var rows = [
                {
                    name: "mic.one",
                    description: "Pixel Buds",
                    monitor: false,
                    "default": false
                }
            ];
            compare(Model.microphoneLabel(rows, "mic.one"), "Pixel Buds");
        }

        function test_horizontal_steps_move_from_custom_values_to_presets() {
            compare(Model.nextClipSeconds(9, 1), 12);
            compare(Model.nextClipSeconds(9, -1), 6);
            compare(Model.nextClipSeconds(20, 1), 6);
            compare(Model.nextClipSeconds(6, -1), 20);
        }
    }
}
