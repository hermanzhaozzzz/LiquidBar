import os
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fan_service_admin


class LoginUIDTests(unittest.TestCase):
    def test_authorization_services_zero_sudo_uid_uses_console_user(self):
        with patch.object(
            fan_service_admin.os, "stat", return_value=SimpleNamespace(st_uid=501)
        ), patch.dict(os.environ, {"SUDO_UID": "0"}):
            self.assertEqual(fan_service_admin.login_uid(), 501)

    def test_console_user_is_used_when_sudo_uid_is_absent(self):
        environment = {key: value for key, value in os.environ.items() if key != "SUDO_UID"}
        with patch.object(
            fan_service_admin.os, "stat", return_value=SimpleNamespace(st_uid=501)
        ), patch.dict(os.environ, environment, clear=True):
            self.assertEqual(fan_service_admin.login_uid(), 501)

    def test_a_different_invoking_user_is_rejected(self):
        with patch.object(
            fan_service_admin.os, "stat", return_value=SimpleNamespace(st_uid=501)
        ), patch.dict(os.environ, {"SUDO_UID": "502"}):
            with self.assertRaises(RuntimeError):
                fan_service_admin.login_uid()

    def test_non_user_console_is_rejected(self):
        with patch.object(
            fan_service_admin.os, "stat", return_value=SimpleNamespace(st_uid=0)
        ), patch.dict(os.environ, {"SUDO_UID": "0"}):
            with self.assertRaises(RuntimeError):
                fan_service_admin.login_uid()


if __name__ == "__main__":
    unittest.main()
