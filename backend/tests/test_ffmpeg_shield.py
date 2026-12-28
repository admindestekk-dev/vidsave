"""Test FFmpeg and Bot Shield Configuration."""
from pathlib import Path
import unittest
from unittest.mock import patch

import app as root_app
import backend.app as backend_app
import backend.server as server
import yt_dlp


class FfmpegShieldTests(unittest.TestCase):
    def test_app_ydl_opts_configuration(self):
        for app_mod in (root_app, backend_app):
            opts = app_mod.ydl_opts
            self.assertEqual(opts.get("format"), "bestaudio/best")
            self.assertTrue(opts.get("extract_audio"))
            self.assertEqual(opts.get("audio_format"), "mp3")
            self.assertEqual(opts.get("outtmpl"), "%(title)s.%(ext)s")
            self.assertTrue(opts.get("no_warnings"))
            self.assertTrue(opts.get("quiet"))
            self.assertIsNone(opts.get("cookiesfrombrowser"))

            headers = opts.get("http_headers", {})
            self.assertIn("Chrome/126.0.0.0", headers.get("User-Agent", ""))
            self.assertEqual(headers.get("Accept-Language"), "tr-TR,tr;q=0.9,en-US;q=0.8")

    def test_requirements_txt_pinning(self):
        root_dir = Path(__file__).resolve().parent.parent.parent
        for req_path in (root_dir / "requirements.txt", root_dir / "backend" / "requirements.txt"):
            lines = [line.strip().lower() for line in req_path.read_text(encoding="utf-8").splitlines() if line.strip()]
            # curl-cffi backs yt-dlp's --impersonate flag; without it every
            # extraction is retried without impersonation.
            self.assertEqual(
                lines,
                [
                    "flask",
                    "flask-cors",
                    "flask-limiter",
                    "python-dotenv>=1.0,<2",
                    "requests",
                    "yt-dlp",
                    "curl-cffi>=0.17.0",
                    "gunicorn",
                    "firebase-admin>=6.5,<8",
                    "google-auth>=2.29,<3",
                ],
            )

    def test_audio_format_selector_uses_bestaudio(self):
        selector = server._format_selector("audio")
        self.assertIn("bestaudio", selector)

    def test_ffmpeg_location_is_passed_to_ytdlp(self):
        with patch.object(server, "FFMPEG_PATH", "/usr/bin/ffmpeg"):
            args = server._base_args()
        options = yt_dlp.parse_options(args[len(server._ytdlp_prefix()):]).ydl_opts
        self.assertEqual(options["ffmpeg_location"], "/usr/bin/ffmpeg")

        with patch.object(server, "FFMPEG_PATH", None):
            self.assertNotIn("--ffmpeg-location", server._base_args())

    def test_ffmpeg_prefers_system_path_and_falls_back_to_path(self):
        with patch.object(server.shutil, "which", return_value="/usr/bin/ffmpeg") as which:
            self.assertEqual(server._find_ffmpeg(), "/usr/bin/ffmpeg")
            which.assert_called_once_with("/usr/bin/ffmpeg")
        with patch.object(server.shutil, "which", side_effect=[None, "local-ffmpeg"]):
            self.assertEqual(server._find_ffmpeg(), "local-ffmpeg")
        with patch.object(server.shutil, "which", return_value=None):
            self.assertIsNone(server._find_ffmpeg())


if __name__ == "__main__":
    unittest.main()
