import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

from PyQt5.QtCore import Qt
from PyQt5.QtTest import QTest
from PyQt5.QtWidgets import QApplication, QLabel

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
sys.dont_write_bytecode = True

HELPER = Path(__file__).resolve().parent.parent / "sandbox" / "nono" / "nono-approval"
_loader = importlib.machinery.SourceFileLoader("nono_approval", str(HELPER))
approval = importlib.util.module_from_spec(importlib.util.spec_from_loader(_loader.name, _loader))
_loader.exec_module(approval)

NETWORK = {"request": {"capability_type": "network", "host": "example.com", "port": 443}}


def http_request(body, headers=None, method="POST", length=None):
    payload = body if isinstance(body, bytes) else json.dumps(body).encode()
    lines = [f"{method} /approve HTTP/1.1", f"Content-Length: {len(payload) if length is None else length}"]
    lines += [f"{name}: {value}" for name, value in (headers or {}).items()]
    return io.BytesIO(("\r\n".join(lines) + "\r\n\r\n").encode() + payload)


def respond(stream):
    head, _, payload = approval.respond(stream).partition(b"\r\n\r\n")
    return head.split(b"\r\n")[0].decode(), json.loads(payload)


class RespondTest(unittest.TestCase):
    def test_bad_requests_are_denied_without_a_dialog(self):
        cases = {
            "GET": http_request(NETWORK, method="GET"),
            "no body": http_request(b""),
            "negative length": http_request(b"{}", length=-1),
            "length over the limit": http_request(b"{}", length=approval.MAX_BODY_BYTES + 1),
            "length not a number": http_request(b"{}", length="ten"),
            "bad json": http_request(b"{"),
            "bad utf-8": http_request(b"\xff"),
            "list body": http_request([]),
            "string body": http_request("network"),
            "null request": http_request({"request": None}),
            "string request": http_request({"request": "network"}),
            "missing host": http_request({"request": {"capability_type": "network", "port": 443}}),
            "bad port": http_request({"request": {"capability_type": "network", "host": "h", "port": "x"}}),
            "bad timeout": http_request(NETWORK, {"X-Nono-Timeout-Secs": "soon"}),
        }
        with mock.patch.object(approval, "ask") as ask:
            for name, stream in cases.items():
                with self.subTest(name):
                    status, body = respond(stream)

                    self.assertEqual(status, "HTTP/1.1 400 Bad Request")
                    self.assertEqual(body["decision"], "denied")
        ask.assert_not_called()

    def test_non_network_request_is_denied_without_a_dialog(self):
        with mock.patch.object(approval, "ask") as ask:
            status, body = respond(http_request({"request": {"capability_type": "filesystem"}}))

        self.assertEqual(status, "HTTP/1.1 200 OK")
        self.assertEqual(body["decision"], "denied")
        ask.assert_not_called()

    def test_network_request_returns_the_dialog_answer(self):
        timeouts = {None: 58, "30": 28, "1": 1, "100000": approval.MAX_TIMEOUT_SECS}
        for header, timeout in timeouts.items():
            with self.subTest(header=header):
                headers = {} if header is None else {"X-Nono-Timeout-Secs": header}
                with mock.patch.object(approval, "ask", return_value={"decision": "granted"}) as ask:
                    status, body = respond(http_request(NETWORK, headers))

                self.assertEqual(status, "HTTP/1.1 200 OK")
                self.assertEqual(body, {"decision": "granted"})
                ask.assert_called_once_with("example.com", 443, timeout)


class DialogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])

    def setUp(self):
        self.dialog = approval.ApprovalDialog("<b>example.com</b>", 443, 60)
        self.dialog.show()

    def tearDown(self):
        self.dialog.close()

    def test_clicks_count_only_after_arming(self):
        QTest.mouseClick(self.dialog.buttons["granted"], Qt.LeftButton)
        self.assertEqual(self.dialog.decision, "denied")
        self.assertTrue(self.dialog.isVisible())

        self.dialog.arm()
        QTest.mouseClick(self.dialog.buttons["granted"], Qt.LeftButton)
        self.assertEqual(self.dialog.decision, "granted")

    def test_enter_before_arming_does_nothing(self):
        QTest.keyClick(self.dialog, Qt.Key_Return)

        self.assertFalse(self.dialog.keyboard_enabled)
        self.assertTrue(self.dialog.isVisible())

    def test_first_enter_only_enables_the_keyboard(self):
        self.dialog.arm()

        QTest.keyClick(self.dialog, Qt.Key_Return)

        self.assertTrue(self.dialog.keyboard_enabled)
        self.assertTrue(self.dialog.isVisible())
        self.assertEqual(self.dialog.decision, "denied")

    def test_escape_denies(self):
        QTest.keyClick(self.dialog, Qt.Key_Escape)

        self.assertFalse(self.dialog.isVisible())
        self.assertEqual(self.dialog.decision, "denied")

    def test_host_is_shown_as_plain_text(self):
        question = self.dialog.findChildren(QLabel)[0]

        self.assertEqual(question.textFormat(), Qt.PlainText)
        self.assertIn("<b>example.com</b>", question.text())


if __name__ == "__main__":
    unittest.main()
