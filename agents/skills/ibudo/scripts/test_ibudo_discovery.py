import argparse
import importlib.util
import io
import json
import os
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import MagicMock, mock_open, patch

spec = importlib.util.spec_from_file_location("ibudo", Path(__file__).with_name("ibudo.py"))
ibudo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ibudo)


class LocalControlDiscoveryTest(unittest.TestCase):
    def test_debug_pane_without_socket_uses_only_debug_discovery(self):
        debug_record = f"/tmp/ibudo-{os.getuid()}/IbudoDebug/endpoint.json"
        with (
            patch.dict(os.environ, {"IBUDO_NAMESPACE": "IbudoDebug"}, clear=True),
            patch.object(ibudo.os.path, "exists", return_value=True) as exists,
            patch("builtins.open", mock_open(read_data='{"socket_path":"/fixture/debug.sock"}')) as read,
        ):
            self.assertEqual(ibudo.resolve_lc_socket(argparse.Namespace()), "/fixture/debug.sock")
            exists.assert_called_once_with(debug_record)
            read.assert_called_once_with(debug_record, "r", encoding="utf-8")

        with (
            patch.dict(os.environ, {"IBUDO_NAMESPACE": "IbudoDebug"}, clear=True),
            patch.object(ibudo.os.path, "exists", side_effect=lambda path: "/Ibudo/" in path) as exists,
        ):
            with self.assertRaises(ibudo.IbudoError):
                ibudo.resolve_lc_socket(argparse.Namespace())
            exists.assert_called_once_with(debug_record)




class ScopedPaneIDTest(unittest.TestCase):
    PANE = "pane:7C5E4E7A-2F0B-4E8D-9A51-0C7E1B3D2A11"

    def parse(self, *argv):
        args = ibudo.build_parser().parse_args(list(argv))
        ibudo.apply_pane_scope(args)
        return args

    def test_scoped_terminal_id_routes_to_owning_server(self):
        args = self.parse("read", f"abc123/{self.PANE}")
        self.assertEqual((args.terminal_id, args.server), (self.PANE, "abc123"))

    def test_scoped_panes_filter_routes_and_matches_the_uuid(self):
        args = self.parse("panes", "--filter", f"abc123/{self.PANE}")
        self.assertEqual((args.filter, args.server), (self.PANE, "abc123"))
        self.assertEqual(self.parse("panes", "--filter", "pane:").filter, "pane:")
        args = self.parse("actions", "--filter", f"abc123/{self.PANE}")
        self.assertEqual((args.filter, args.server), (f"abc123/{self.PANE}", None))

    def test_scoped_selectors_are_not_pane_ids(self):
        args = self.parse("read", "abc123/pane:focused")
        self.assertEqual((args.terminal_id, args.server), ("abc123/pane:focused", None))

    def test_activity_pane_id_takes_the_bare_id_from_any_form(self):
        args = self.parse("activity", "--pane-id", f"abc123/{self.PANE}")
        self.assertEqual((args.pane_id, args.server), (self.PANE.removeprefix("pane:"), "abc123"))
        self.assertEqual(self.parse("activity", "--pane-id", self.PANE).pane_id, self.PANE.removeprefix("pane:"))

    def test_explicit_server_wins_and_bare_ids_are_unchanged(self):
        args = self.parse("read", f"abc123/{self.PANE}", "--server", "mini")
        self.assertEqual((args.terminal_id, args.server), (self.PANE, "mini"))
        args = self.parse("read", self.PANE)
        self.assertEqual((args.terminal_id, args.server), (self.PANE, None))

    def test_local_installation_id_uses_local_socket(self):
        args = argparse.Namespace(socket=None, server="ABC123", namespace=None, timeout=1.0)
        with (
            patch.object(ibudo.os.path, "exists", return_value=True),
            patch.object(ibudo, "ts_service", return_value={"identity": {"serverID": "abc123"}}) as call,
        ):
            self.assertEqual(ibudo.resolve_daemon_socket(args), ibudo.default_server_socket(ibudo.default_namespace(args)))
            call.assert_called_once()


class ScopedReplyTest(unittest.TestCase):
    def test_reply_pane_handles_are_scoped_and_selectors_are_not(self):
        reply = {"data": {"handle": "pane:A1", "selected": "pane:focused", "index": "pane:#2", "tab": "tab:T"}}
        self.assertEqual(
            ibudo.scope_pane_handles(reply, "abc123"),
            {"data": {"handle": "abc123/pane:A1", "selected": "pane:focused", "index": "pane:#2", "tab": "tab:T"}},
        )

    def lc_reply(self, server_id, address):
        reply = json.dumps({"ok": True, "server_id": server_id, "data": {"handle": "pane:A1"}}).encode()
        sock = MagicMock()
        sock.__enter__.return_value = sock
        sock.recv.side_effect = [reply, b""]
        with patch.object(ibudo.socket, "socket", return_value=sock):
            result = ibudo.lc_call("/fixture.sock", {"kind": "app.identify"}, address=address)
        sent = json.loads(sock.sendall.call_args[0][0])
        return result, sent

    def test_scoped_address_is_sent_bare_and_reply_is_scoped(self):
        result, sent = self.lc_reply("abc123", {"pane": "abc123/pane:A1"})
        self.assertEqual(sent["address"], {"pane": "pane:A1"})
        self.assertEqual(result["data"]["handle"], "abc123/pane:A1")

    def test_pane_resolved_on_another_server_fails(self):
        with self.assertRaises(ibudo.IbudoError):
            self.lc_reply("other", {"pane": "abc123/pane:A1"})

    def test_scoped_pane_without_answering_server_fails(self):
        with self.assertRaises(ibudo.IbudoError):
            self.lc_reply(None, {"pane": "abc123/pane:A1"})

    def test_origin_pane_scope_is_only_a_hint(self):
        result, sent = self.lc_reply("other", {"pane": "pane:focused", "origin_pane": "abc123/pane:A1"})
        self.assertEqual(sent["address"]["origin_pane"], "pane:A1")
        self.assertEqual(result["data"]["handle"], "other/pane:A1")


class ActionTargetTest(unittest.TestCase):
    """`action` acts on the pane it runs in, not on the pane the user focused."""

    IDENTIFY = {
        "data": {
            "app_boot_id": "boot",
            "context_generation": 1,
            "selected_workspace": {"handle": "workspace:W2"},
            "selected_tab": {"handle": "tab:T2"},
            "selected_pane": {"handle": "pane:FOCUSED"},
        }
    }
    CALLER = {"target": {"workspace": "workspace:W1", "workspace_tab": "tab:T1", "pane": "pane:CALLER"}}

    def run_action(self, *argv, env=None):
        calls = []

        def fake_lc_call(sock, intent, address=None, **_):
            calls.append((intent["kind"], address))
            if intent["kind"] == "app.identify":
                return self.IDENTIFY
            if intent["kind"] == "context.current":
                return self.CALLER
            return {"ok": True, "data": {}}

        args = ibudo.build_parser().parse_args(["action", "pane.rename", '{"title":"t"}', *argv])
        with (
            patch.dict(os.environ, env or {}, clear=True),
            patch.object(ibudo, "resolve_lc_socket", return_value="/fixture.sock"),
            patch.object(ibudo, "lc_call", side_effect=fake_lc_call),
            patch.object(ibudo, "emit"),
        ):
            args.func(args)
        return calls

    def action_address(self, calls):
        return next(address for kind, address in calls if kind == "action.run")

    def test_caller_pane_from_environment_wins_over_focus(self):
        calls = self.run_action(env={"IBUDO_PANE_ID": "CALLER"})
        self.assertIn(("context.current", {"pane": "pane:CALLER"}), calls)
        address = self.action_address(calls)
        self.assertEqual(
            (address["workspace"], address["workspace_tab"], address["pane"]),
            ("workspace:W1", "tab:T1", "pane:CALLER"),
        )

    def test_explicit_pane_wins_over_environment(self):
        calls = self.run_action("--pane", "OTHER", env={"IBUDO_PANE_ID": "CALLER"})
        self.assertIn(("context.current", {"pane": "pane:OTHER"}), calls)

    def test_focused_selector_still_targets_focus(self):
        calls = self.run_action("--pane", "pane:focused", env={"IBUDO_PANE_ID": "CALLER"})
        self.assertNotIn("context.current", [kind for kind, _ in calls])
        address = self.action_address(calls)
        self.assertEqual((address["pane"], address["origin_pane"]), ("pane:focused", "pane:FOCUSED"))

    def test_outside_a_pane_focus_is_used(self):
        address = self.action_address(self.run_action())
        self.assertEqual((address["workspace_tab"], address["pane"]), ("tab:T2", "pane:FOCUSED"))

    def test_explicit_tab_without_pane_keeps_that_tabs_focus(self):
        calls = self.run_action("--tab", "tab:active", env={"IBUDO_PANE_ID": "CALLER"})
        self.assertNotIn("context.current", [kind for kind, _ in calls])

    def test_another_apps_socket_ignores_this_pane(self):
        env = {"IBUDO_PANE_ID": "CALLER", "IBUDO_SOCKET_PATH": "/this-app.sock"}
        calls = self.run_action(env=env)
        self.assertNotIn("context.current", [kind for kind, _ in calls])

    def tmux_reply(self, stdout, returncode=0):
        return patch.object(
            ibudo.subprocess, "run", return_value=MagicMock(returncode=returncode, stdout=stdout)
        )

    def test_tmux_session_pane_wins_over_the_shells_stale_copy(self):
        with self.tmux_reply("IBUDO_PANE_ID=FRESH\n"):
            calls = self.run_action(env={"IBUDO_PANE_ID": "STALE", "TMUX": "/tmp/tmux,1,0"})
        self.assertIn(("context.current", {"pane": "pane:FRESH"}), calls)

    def test_tmux_attached_outside_ibudo_uses_focus(self):
        with self.tmux_reply("-IBUDO_PANE_ID\n"):
            calls = self.run_action(env={"IBUDO_PANE_ID": "STALE", "TMUX": "/tmp/tmux,1,0"})
        self.assertNotIn("context.current", [kind for kind, _ in calls])

    def test_tmux_without_the_variable_keeps_the_shells_copy(self):
        with self.tmux_reply("", returncode=1):
            calls = self.run_action(env={"IBUDO_PANE_ID": "CALLER", "TMUX": "/tmp/tmux,1,0"})
        self.assertIn(("context.current", {"pane": "pane:CALLER"}), calls)

    def test_gone_caller_pane_says_how_to_target_focus(self):
        def fail_context(sock, intent, address=None, **_):
            if intent["kind"] == "context.current":
                raise ibudo.IbudoError("Local control failed [stale_target:pane_stale]")
            return self.IDENTIFY

        args = ibudo.build_parser().parse_args(["action", "pane.rename"])
        with (
            patch.dict(os.environ, {"IBUDO_PANE_ID": "GONE"}, clear=True),
            patch.object(ibudo, "resolve_lc_socket", return_value="/fixture.sock"),
            patch.object(ibudo, "lc_call", side_effect=fail_context),
        ):
            with self.assertRaisesRegex(ibudo.IbudoError, "pane_stale.*--pane pane:focused"):
                args.func(args)


class ScrollbackTextTest(unittest.TestCase):
    def test_snapshot_escapes_are_removed(self):
        snapshot = (
            b"\x1bc\x1b[?2026h\x1b]112\x07\x1b]4;0;rgb:1d/1f/21\x1b\\"
            b"\x1b[31mline 1\x1b[0m\r\n\x1b_Ga=T,f=100;iVBORw0KGgo=\x1b\\line 2\x1b(B\r\n"
            b"\x1b[3g\x1b[9G\x1bH\x1b]7;kitty-shell-cwd://host/tmp\x1b\\\x1b[24;5H\x1b[2 q\x1b[?2026l"
        )
        self.assertEqual(ibudo.clean_pty_text(snapshot), "line 1\nline 2\n")

    def test_blank_cell_runs_become_spaces(self):
        # Snapshot rows for `printf 'a\tb'`, a background-coloured gap, and a pending wrap.
        snapshot = b"a\x1b[7Cb\r\nx\x1b[5X\x1b[5Cy\r\nz\x1b[C \x1b7\x1b[X\x1b8\x1b[0Cw"
        self.assertEqual(ibudo.clean_pty_text(snapshot, snapshot=True), "a       b\nx     y\nz   w")
        # Live output keeps cursor moves out of the text.
        self.assertEqual(ibudo.clean_pty_text(b"$ ls\x1b[999C"), "$ ls")

    def test_tail_drops_trailing_blank_rows_and_padding(self):
        self.assertEqual(ibudo.scrollback_tail("a\nb  \nc\n\n  \n", 2), ["b", "c"])
        self.assertEqual(ibudo.scrollback_tail("a\nb", 10), ["a", "b"])


class SendExitCodeTest(unittest.TestCase):
    def test_last_exit_code(self):
        start, bare = b"\x1b]133;C\x07", b"\x1b]133;D\x07"
        done = lambda code: b"\x1b]133;D;%d\x07" % code
        for name, raw, expected in [
            ("no marks", b"output", None),
            ("success", start + done(0), 0),
            ("failure", start + b"out" + done(7), 7),
            ("ST terminator", start + b"\x1b]133;D;9\x1b\\", 9),
            ("extra parameters", start + b"\x1b]133;D;5;aid=1\x07", 5),
            ("only the start is marked", start + b"out", None),
            ("nothing ran", bare, None),
            ("bash repeats the last code when nothing ran", done(1), None),
            ("bash repeats the code after an empty line", start + done(1) + done(1), 1),
            ("trailing empty line keeps the code", start + done(1) + bare, 1),
            ("last command wins", start + done(1) + start + done(0), 0),
            ("later command still running", start + done(0) + start, None),
            ("mark printed by the program", start + done(42) + done(1), 1),
            ("malformed code", start + b"\x1b]133;D;1x\x07", None),
            ("unfinished sequence", start + b"\x1b]133;D;1", None),
        ]:
            with self.subTest(name):
                self.assertEqual(ibudo.last_exit_code(raw), expected)

    def send(self, *flags, text="cmd", at_prompt=True, captured=b"", timed_out=False):
        """Run cmd_send against a fake terminal; return (process exit code, JSON, stderr)."""
        event = {"busy": not at_prompt, "context": {"atPrompt": at_prompt, "text": "screen"}}
        args = ibudo.build_parser().parse_args(["send", "t1", text, "--enter", "--json", *flags])
        out, err, code = io.StringIO(), io.StringIO(), 0
        with (
            patch.object(ibudo, "DaemonConn"),
            patch.object(ibudo, "resolve_daemon_socket", return_value="/fixture"),
            patch.object(ibudo, "ts_attach_existing", return_value=("t1", {}, {"cols": 80, "rows": 24})),
            patch.object(ibudo, "ts_request_context", return_value=event),
            patch.object(ibudo, "_drain_output_until", return_value=(bytearray(captured), event, timed_out)),
            redirect_stdout(out),
            redirect_stderr(err),
        ):
            try:
                ibudo.cmd_send(args)
            except SystemExit as exc:
                code = exc.code
        return code, json.loads(out.getvalue()), err.getvalue()

    def test_send_exits_with_the_command_code(self):
        code, data, _ = self.send("--wait-prompt", captured=b"\x1b]133;C\x07\x1b]133;D;7\x07")
        self.assertEqual((code, data["exitCode"]), (7, 7))
        code, data, _ = self.send("--wait-prompt", captured=b"\x1b]133;C\x07\x1b]133;D;0\x07")
        self.assertEqual((code, data["exitCode"]), (0, 0))

    def test_unreported_code_is_null(self):
        code, data, _ = self.send("--wait-prompt", captured=b"\x1b]133;C\x07out")
        self.assertEqual((code, data["exitCode"]), (0, None))

    def test_several_lines_report_failure_but_never_success(self):
        for text, status, expected in [("a\nb", 0, None), ("a\nb", 4, 4), ("a\n", 0, 0)]:
            with self.subTest(text=text, status=status):
                code, data, _ = self.send("--wait-prompt", text=text, captured=b"\x1b]133;C\x07\x1b]133;D;%d\x07" % status)
                self.assertEqual((code, data["exitCode"]), (expected or 0, expected))

    def test_code_is_not_claimed_when_typed_over_a_running_command(self):
        code, data, _ = self.send("--wait-prompt", at_prompt=False, captured=b"\x1b]133;C\x07\x1b]133;D;1\x07")
        self.assertEqual((code, data["exitCode"]), (0, None))

    def test_timeout_exits_124_without_a_code(self):
        code, data, _ = self.send("--wait-prompt", captured=b"\x1b]133;C\x07\x1b]133;D;0\x07", timed_out=True)
        self.assertEqual((code, data["exitCode"], data["timedOut"]), (124, None, True))

    def test_no_code_without_wait_prompt(self):
        for flags in ([], ["--wait", "1"]):
            code, data, _ = self.send(*flags, captured=b"\x1b]133;D;1\x07")
            self.assertEqual(code, 0)
            self.assertNotIn("exitCode", data)


if __name__ == "__main__":
    unittest.main()
