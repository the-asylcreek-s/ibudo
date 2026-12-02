import argparse
import importlib.util
import json
import os
import unittest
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


if __name__ == "__main__":
    unittest.main()
