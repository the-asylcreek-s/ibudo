import argparse
import importlib.util
import os
import unittest
from pathlib import Path
from unittest.mock import mock_open, patch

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


if __name__ == "__main__":
    unittest.main()
