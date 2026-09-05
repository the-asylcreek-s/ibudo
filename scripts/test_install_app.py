import errno
import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock


spec = importlib.util.spec_from_file_location(
    "install_app", Path(__file__).with_name("install-app.py")
)
install_app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(install_app)


class InstallAppTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.source = self.root / "build/Ibudo.app"
        self.destination = self.root / "Applications/Ibudo.app"
        self.destination.parent.mkdir()
        self.make_app(self.source, b"new")

    def make_app(self, bundle, content):
        binary = bundle / "Contents/MacOS/Ibudo"
        binary.parent.mkdir(parents=True)
        binary.write_bytes(content)
        binary.chmod(0o755)
        with (bundle / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundlePackageType": "APPL", "CFBundleExecutable": "Ibudo"}, stream)

    def assert_installed(self, content):
        self.assertEqual((self.destination / "Contents/MacOS/Ibudo").read_bytes(), content)
        self.assertEqual(list(self.destination.parent.iterdir()), [self.destination])
        self.assertEqual((self.source / "Contents/MacOS/Ibudo").read_bytes(), b"new")

    def test_first_install_uses_real_copy_and_rename(self):
        install_app.install_app(self.source, self.destination)
        self.assert_installed(b"new")

    def test_replacement_exchanges_complete_bundles_and_cleans_old_copy(self):
        self.make_app(self.destination, b"old")
        (self.destination / "old-only").touch()
        install_app.install_app(self.source, self.destination)
        self.assert_installed(b"new")
        self.assertFalse((self.destination / "old-only").exists())

    def test_partial_copy_failure_preserves_existing_app_and_cleans_stage(self):
        self.make_app(self.destination, b"old")

        def fail_copy(command, **kwargs):
            Path(command[-1]).mkdir()
            (Path(command[-1]) / "partial").touch()
            raise subprocess.CalledProcessError(1, command)

        with mock.patch.object(install_app.subprocess, "run", side_effect=fail_copy):
            with self.assertRaises(subprocess.CalledProcessError):
                install_app.install_app(self.source, self.destination)
        self.assert_installed(b"old")

    def test_swap_error_preserves_existing_app_and_cleans_stage(self):
        self.make_app(self.destination, b"old")
        library = mock.Mock()
        library.renamex_np.return_value = -1
        with mock.patch.object(install_app.ctypes, "CDLL", return_value=library):
            with mock.patch.object(install_app.ctypes, "get_errno", return_value=errno.EACCES):
                with self.assertRaises(PermissionError):
                    install_app.install_app(self.source, self.destination)
        self.assertEqual(library.renamex_np.call_args.args[-1], 0x00000002)
        self.assert_installed(b"old")

    def test_invalid_staged_bundle_preserves_existing_app(self):
        self.make_app(self.destination, b"old")

        def incomplete_copy(command, **kwargs):
            self.make_app(Path(command[-1]), b"partial")
            (Path(command[-1]) / "Contents/MacOS/Ibudo").unlink()

        with mock.patch.object(install_app.subprocess, "run", side_effect=incomplete_copy):
            with self.assertRaises(ValueError):
                install_app.install_app(self.source, self.destination)
        self.assert_installed(b"old")

    def test_first_install_rename_error_leaves_no_partial_destination(self):
        library = mock.Mock()
        library.renamex_np.return_value = -1
        with mock.patch.object(install_app.ctypes, "CDLL", return_value=library):
            with mock.patch.object(install_app.ctypes, "get_errno", return_value=errno.EACCES):
                with self.assertRaises(PermissionError):
                    install_app.install_app(self.source, self.destination)
        self.assertEqual(library.renamex_np.call_args.args[-1], install_app.RENAME_EXCL)
        self.assertEqual(list(self.destination.parent.iterdir()), [])

    def test_symlink_destination_is_rejected_without_touching_target(self):
        target = self.root / "other/Ibudo.app"
        self.make_app(target, b"old")
        self.destination.symlink_to(target, target_is_directory=True)
        with self.assertRaises(ValueError):
            install_app.install_app(self.source, self.destination)
        self.assertEqual((target / "Contents/MacOS/Ibudo").read_bytes(), b"old")
        self.assertTrue(self.destination.is_symlink())
        self.assertEqual(list(self.destination.parent.iterdir()), [self.destination])


if __name__ == "__main__":
    unittest.main()
