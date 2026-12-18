#!/usr/bin/python3
"""Check the voice picker against fixtures and the silent macOS voice listing."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class LocalVoiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory(prefix="inkfall-voices-")
        cls.addClassCleanup(temp.cleanup)
        main = Path(temp.name) / "main.swift"
        main.write_text(r"""
import Foundation

let voices = CommandLine.arguments.count > 1
    ? LocalVoice.installed()
    : LocalVoice.parse(String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))
for voice in voices {
    precondition(voice.id == voice.name)
    print("\(voice.name)\t\(voice.locale)")
}
""")
        cls.binary = Path(temp.name) / "voices"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors",
            str(ROOT / "menu/LocalVoice.swift"), str(main), "-o", str(cls.binary)
        ], check=True, env=dict(os.environ, MACOSX_DEPLOYMENT_TARGET="14.0"))

    def voices(self, listing=None):
        command = [str(self.binary)]
        if listing is None:
            command.append("--installed")
        output = subprocess.check_output(command, input=listing, text=True, timeout=10)
        return [tuple(line.split("\t")) for line in output.splitlines()]

    def test_preserves_full_names_and_deduplicates_menu_ids(self):
        rows = self.voices(
            "  Majed     ar_001    # مرحبا\n"
            "Bad News   en_US     # Hello! # More\n"
            "Eddy (English (UK)) en_GB  # Hello\n"
            "Eddy (English (US)) en_US  # Hello\n"
            "Eddy (English (UK)) en_GB  # Hello\n"
            "Léa-Marie (Premium)\tfr-CA\t# Bonjour\n"
            "小美 zh_Hant_TW # 你好\n"
            "missing locale # Hello\n"
            "en_US # missing name\n"
            "\n"
        )
        self.assertCountEqual(rows, [
            ("Majed", "ar_001"), ("Bad News", "en_US"),
            ("Eddy (English (UK))", "en_GB"), ("Eddy (English (US))", "en_US"),
            ("Léa-Marie (Premium)", "fr-CA"), ("小美", "zh_Hant_TW"),
        ])

    def test_installed_matches_say_listing(self):
        listing = subprocess.check_output(["/usr/bin/say", "-v", "?"], text=True, timeout=10, env={})
        expected = {}
        for line in listing.splitlines():
            name, locale = line.partition("#")[0].rsplit(None, 1)
            expected.setdefault(name.strip(), locale)
        self.assertTrue(expected)
        self.assertCountEqual(self.voices(), expected.items())


if __name__ == "__main__":
    unittest.main()
