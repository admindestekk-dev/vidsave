from __future__ import annotations

import unittest
import os
import json
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import MagicMock, patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import server
import yt_dlp


class AnalyzeEndpointTests(unittest.TestCase):
    def setUp(self):
        redirect_patcher = patch.object(
            server, "_resolve_instagram_url", side_effect=lambda url, cookiefile: url
        )
        redirect_patcher.start()
        self.addCleanup(redirect_patcher.stop)
        self.original_api_key = server.API_KEY
        self.original_limiter_enabled = server.limiter.enabled
        server.API_KEY = "test-api-key"
        server.limiter.enabled = False
        self.client = server.app.test_client()
        self.client.environ_base["HTTP_X_API_KEY"] = server.API_KEY
        server.limiter.reset()

    def tearDown(self):
        server.API_KEY = self.original_api_key
        server.limiter.enabled = self.original_limiter_enabled
        server.limiter.reset()

    def test_options_preflight_returns_204(self):
        res = self.client.options("/api/analyze")
        self.assertEqual(res.status_code, 204)
        self.assertIn("Access-Control-Allow-Origin", res.headers)

    def test_instagram_fallback_checks_later_bridges_for_video(self):
        cover = '<meta property="og:image" content="https://cdn.example/cover.jpg">'
        video = '<meta property="og:video" content="https://cdn.example/video.mp4">'

        def get(url, **kwargs):
            html = video if "vxinstagram.com" in url else cover
            return MagicMock(status_code=200, text=html, headers={})

        with patch.object(server.requests, "get", side_effect=get):
            source = "https://instagram.com/reel/abc/"
            self.assertEqual(server._fallback_regex_scrape(source, "video")["ext"], "mp4")
            self.assertEqual(server._fallback_regex_scrape(source, "photo")["ext"], "jpg")

    def test_pinterest_fallback_does_not_use_cover_as_video(self):
        response = MagicMock(
            status_code=200,
            text='<meta property="og:image" content="https://i.pinimg.com/originals/cover.jpg">',
        )
        with patch.object(server.requests, "get", return_value=response):
            source = "https://www.pinterest.com/pin/123/"
            self.assertIsNone(server._fallback_regex_scrape(source, "video"))
            self.assertEqual(server._fallback_regex_scrape(source, "photo")["ext"], "jpg")

    @patch("server._direct_proxy_job", return_value="https://vidsave.test/download?job=photo")
    @patch("server._run_json", return_value={})
    @patch("server._unshorten_redirects", side_effect=lambda url: url)
    def test_photo_analyze_requests_photo_fallback(self, _, __, proxy):
        with patch.object(server, "_fallback_regex_scrape", return_value={
            "url": "https://example.com/image.jpg", "title": "Photo", "ext": "jpg",
        }) as fallback:
            res = self.client.post("/api/analyze", json={
                "url": "https://pinterest.com/pin/123/", "type": "photo",
            })
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.get_json()["ext"], "jpg")
        fallback.assert_called_once_with("https://pinterest.com/pin/123/", "photo")
        self.assertEqual(proxy.call_args.kwargs["direct_url"], "https://example.com/image.jpg")

    @patch("server._direct_proxy_job")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json", return_value={})
    @patch("server._unshorten_redirects", side_effect=lambda url: url)
    def test_video_analyze_rejects_image_and_tries_job(self, _, __, new_job, thread, proxy):
        new_job.return_value.status = "error"
        new_job.return_value.error = "download failed"
        with patch.object(server, "_fallback_regex_scrape", return_value={
            "url": "https://example.com/cover.jpg", "ext": "jpg",
        }):
            res = self.client.post("/api/analyze", json={
                "url": "https://example.com/post/123", "type": "video",
            })
        self.assertEqual(res.status_code, 502)
        proxy.assert_not_called()
        thread.assert_called_once()

    def test_missing_url_returns_400(self):
        res = self.client.post("/api/analyze", json={})
        self.assertEqual(res.status_code, 400)
        data = res.get_json()
        self.assertEqual(data["status"], "error")

    def test_instagram_without_cookies_returns_login_code(self):
        with (
            patch.object(server, "INSTAGRAM_COOKIE_FILE", None),
            patch.object(server, "_get_platform_cookie_file", return_value=None),
            patch.object(server, "_unshorten_redirects", side_effect=lambda url: url),
        ):
            res = self.client.post(
                "/api/analyze",
                json={"url": "https://www.instagram.com/reel/abc/"},
            )
        self.assertEqual(res.status_code, 403)
        self.assertEqual(res.get_json()["error"]["code"], "INSTAGRAM_LOGIN_REQUIRED")

    def test_cookie_environment_content_is_written_with_newlines(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "instagram_cookies.txt"
            content = "# Netscape HTTP Cookie File\\n# comment\n.instagram.com\tTRUE\t/\tTRUE\t0\tsessionid\tvalue"
            with (
                patch.dict(os.environ, {"INSTAGRAM_COOKIES_TXT": content}),
                patch.object(server, "INSTAGRAM_COOKIE_PATH", str(cookie_path)),
            ):
                self.assertEqual(server._configure_instagram_cookies(), str(cookie_path))
            self.assertEqual(cookie_path.read_bytes(), content.replace("\\n", "\n").encode() + b"\n")
            from yt_dlp.cookies import load_cookies
            jar = load_cookies(str(cookie_path), None, None)
            self.assertEqual([(cookie.name, cookie.value) for cookie in jar], [("sessionid", "value")])

    def test_instagram_uses_database_cookie_when_environment_is_unset(self):
        with (
            patch.object(server, "INSTAGRAM_COOKIE_FILE", None),
            patch.object(server, "_get_platform_cookie_file", return_value="db-cookie.txt"),
            patch.object(server, "_secret_cookie_file", return_value="secret-cookie.txt"),
        ):
            with server._instagram_cookie_file("https://instagram.com/reel/abc/") as path:
                self.assertEqual(path, "db-cookie.txt")

    def test_secret_cookie_is_used_for_instagram_and_tiktok_operations(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "secret.txt"
            writable_path = Path(directory) / "cookies.txt"
            cookie_path.write_text("# Netscape HTTP Cookie File\n", encoding="utf-8")
            commands = []

            def execute(cmd, **kwargs):
                commands.append(cmd)
                if "-o" in cmd:
                    (Path(directory) / "job.mp4").write_bytes(b"video")
                    return subprocess.CompletedProcess(cmd, 0, "", "")
                return subprocess.CompletedProcess(cmd, 0, '{"id":"video123"}', "")

            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", None),
                patch.object(server, "SECRET_COOKIE_PATH", cookie_path),
                patch.object(server, "WRITABLE_COOKIE_PATH", writable_path),
                patch.object(server, "_get_platform_cookie_file", return_value=None),
                patch.object(server, "WORK_DIR", directory),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server, "_execute_ytdlp", side_effect=execute),
            ):
                for url in (
                    "https://instagram.com/reel/abc/",
                    "https://www.tiktok.com/@user/video/123",
                ):
                    with self.subTest(url=url):
                        server._run_json(url, "video")
                        server._download_job_to_disk(server.Job(
                            id="job", kind="video", source=url,
                        ))
                other_args = server._base_args(source_url="https://example.com/video")

            self.assertEqual(len(commands), 4)
            for args in commands:
                options = yt_dlp.parse_options(args[len(server._ytdlp_prefix()):]).ydl_opts
                self.assertEqual(options["cookiefile"], str(writable_path))
            self.assertEqual(cookie_path.read_bytes(), writable_path.read_bytes())
            self.assertNotIn("--cookies", other_args)

    def test_secret_cookie_copy_failure_is_explicit(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "secret.txt"
            cookie_path.write_text("cookies", encoding="utf-8")
            with (
                patch.object(server, "SECRET_COOKIE_PATH", cookie_path),
                patch.object(server, "WRITABLE_COOKIE_PATH", Path(directory) / "cookies.txt"),
                patch.object(server.shutil, "copyfile", side_effect=OSError("denied")),
            ):
                with self.assertRaisesRegex(RuntimeError, "çerez dosyası kopyalanamadı"):
                    server._secret_cookie_file()
            self.assertEqual(sorted(p.name for p in Path(directory).iterdir()), ["secret.txt"])

    def test_missing_secret_cookie_preserves_existing_fallbacks(self):
        with tempfile.TemporaryDirectory() as directory:
            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", None),
                patch.object(server, "SECRET_COOKIE_PATH", Path(directory) / "missing.txt"),
                patch.object(server, "_get_platform_cookie_file", return_value=None),
                patch.object(server, "COOKIES_BROWSER", None),
            ):
                with self.assertRaises(server.InstagramLoginRequired):
                    with server._instagram_cookie_file("https://instagram.com/reel/abc/"):
                        pass
                args = server._base_args(source_url="https://tiktok.com/@user/video/123")
                self.assertNotIn("--cookies", args)

    def test_empty_cookie_environment_does_not_use_existing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "instagram_cookies.txt"
            cookie_path.write_text("existing", encoding="utf-8")
            for content in ("", " \n "):
                with (
                    patch.dict(os.environ, {"INSTAGRAM_COOKIES_TXT": content}),
                    patch.object(server, "INSTAGRAM_COOKIE_PATH", str(cookie_path)),
                ):
                    self.assertIsNone(server._configure_instagram_cookies())
            self.assertEqual(cookie_path.read_text(encoding="utf-8"), "existing")

    def test_cookie_file_write_failure_is_explicit(self):
        with (
            patch.dict(os.environ, {"INSTAGRAM_COOKIES_TXT": "cookies"}),
            patch.object(server.tempfile, "NamedTemporaryFile", side_effect=OSError("denied")),
        ):
            with self.assertRaisesRegex(RuntimeError, "çerez dosyası oluşturulamadı"):
                server._configure_instagram_cookies()

    def test_configured_cookies_are_used_for_metadata_and_download(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_path = str(Path(directory) / "instagram_cookies.txt")
            commands = []

            def extracted(cmd, **kwargs):
                commands.append(cmd)
                if "-o" in cmd:
                    (Path(directory) / "job.mp4").write_bytes(b"video")
                    return subprocess.CompletedProcess(cmd, 0, "", "")
                return subprocess.CompletedProcess(cmd, 0, '{"id":"reel123"}', "")

            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", cookie_path),
                patch.object(server, "WORK_DIR", directory),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server, "_execute_ytdlp", side_effect=extracted),
            ):
                info = server._run_json("https://instagram.com/reel/abc/", "video")
                server._download_job_to_disk(server.Job(
                    id="job", kind="video", source="https://example.com/video",
                ))
                search_args = server._base_args(allow_playlist_items=True)
            self.assertEqual(info["id"], "reel123")
            for args in [*commands, search_args]:
                self.assertEqual(args[args.index("--cookies") + 1], cookie_path)

    def test_short_instagram_dash_video_uses_merge_path_without_size_or_duration_rejection(self):
        source = "https://instagram.com/reel/abc/"
        selector = "bestvideo[ext=mp4]+bestaudio[ext=m4a]/best[ext=mp4]/best"
        commands = []
        with tempfile.TemporaryDirectory() as directory:
            job = server.Job(id="short", kind="video", source=source)

            def execute(cmd, **kwargs):
                commands.append(cmd)
                if "-o" in cmd:
                    self.assertEqual(cmd[cmd.index("--merge-output-format") + 1], "mp4")
                    (Path(directory) / "short.mp4").write_bytes(b"x" * (12 * 1024))
                    return subprocess.CompletedProcess(cmd, 0, "", "")
                info = {
                    "title": "Short reel", "duration": 5,
                    "requested_formats": [
                        {"url": "https://cdn.example/video", "vcodec": "avc1", "acodec": "none"},
                        {"url": "https://cdn.example/audio", "vcodec": "none", "acodec": "aac"},
                    ],
                }
                return subprocess.CompletedProcess(cmd, 0, json.dumps(info), "")

            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", "cookies.txt"),
                patch.object(server, "WORK_DIR", directory),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server, "_execute_ytdlp", side_effect=execute),
                patch.object(server, "_stream_types", return_value={"video", "audio"}),
                patch.object(server, "_update_job_in_db"),
                patch.object(server.firebase_storage, "upload_media", return_value="vidsave-downloads/short.mp4"),
                patch.object(server.firebase_storage, "signed_url", return_value="https://signed.example"),
            ):
                server._work(job)
                self.assertEqual(job.status, "ready")
                self.assertEqual(job.duration, 5)
                self.assertEqual(job.file_size, 12 * 1024)
                self.assertFalse(Path(directory, "short.mp4").exists())
            self.assertEqual(len(commands), 2)
            for cmd in commands:
                self.assertEqual(cmd[cmd.index("-f") + 1], selector)

    def test_instagram_selected_quality_and_audio_keep_their_constraints(self):
        source = "https://instagram.com/reel/abc/"
        selector = server._format_selector("video", 720, source_url=source)
        self.assertEqual(
            selector, "bestvideo[height<=720]+bestaudio/best[height<=720]"
        )
        self.assertEqual(
            server._format_selector("audio", source_url=source),
            server._format_selector("audio"),
        )

    def test_instagram_selector_chooses_dash_or_progressive_fallback(self):
        source = "https://instagram.com/reel/abc/"
        video = {
            "format_id": "video", "ext": "mp4", "vcodec": "avc1",
            "acodec": "none", "height": 720, "url": "https://cdn.example/video",
        }
        audio = {
            "format_id": "audio", "ext": "m4a", "vcodec": "none",
            "acodec": "aac", "url": "https://cdn.example/audio",
        }
        progressive = {
            "format_id": "progressive", "ext": "mp4", "vcodec": "avc1",
            "acodec": "aac", "height": 720, "url": "https://cdn.example/file",
        }
        with yt_dlp.YoutubeDL({"quiet": True}) as ydl:
            select = ydl.build_format_selector(
                server._format_selector("video", source_url=source)
            )
            for formats, expected in (
                ([video, audio, progressive], "video+audio"),
                ([progressive], "progressive"),
            ):
                with self.subTest(expected=expected):
                    result = list(select({
                        "formats": formats, "incomplete_formats": False,
                        "has_merged_format": False,
                    }))
                    self.assertEqual(result[0]["format_id"], expected)

    def test_instagram_ip_block_with_configured_cookies_returns_login_code(self):
        with (
            patch.object(server, "INSTAGRAM_COOKIE_FILE", "configured-cookies.txt"),
            patch.object(server, "_unshorten_redirects", side_effect=lambda url: url),
            patch.object(server, "_execute_ytdlp", return_value=subprocess.CompletedProcess(
                [], 1, "", "ERROR: HTTP Error 403: Forbidden",
            )),
        ):
            res = self.client.post(
                "/api/analyze", json={"url": "https://www.instagram.com/reel/abc/"},
            )
        self.assertEqual(res.status_code, 403)
        self.assertEqual(res.get_json()["error"]["code"], "INSTAGRAM_LOGIN_REQUIRED")

    def test_instagram_job_preserves_login_code(self):
        job = server.Job(id="ig-test", kind="video", source="https://instagram.com/reel/abc/")
        with (
            patch.object(server, "_run_json", side_effect=server.InstagramLoginRequired()),
            patch.object(server, "_update_job_in_db"),
        ):
            server._work(job)
        payload = server._job_payload(job)
        self.assertEqual(payload["error_code"], "INSTAGRAM_LOGIN_REQUIRED")
        self.assertEqual(payload["status"], "error")

    def test_resolve_reports_instagram_login_code(self):
        job = server.Job(id="ig-test", kind="video", source="https://instagram.com/reel/abc/")
        thread = MagicMock()
        thread.start.side_effect = lambda: server._work(job)
        with (
            patch.object(server, "validate_public_http_url"),
            patch.object(server, "_new_job", return_value=job),
            patch.object(server, "_run_json", side_effect=server.InstagramLoginRequired()),
            patch.object(server, "_update_job_in_db"),
            patch.object(server.threading, "Thread", return_value=thread),
        ):
            res = self.client.post(
                "/api/resolve",
                json={"url": "https://instagram.com/reel/abc/", "kind": "video"},
            )
        self.assertEqual(res.status_code, 422)
        self.assertEqual(res.get_json()["error_code"], "INSTAGRAM_LOGIN_REQUIRED")

    @patch("server.firebase_storage.signed_url", return_value="https://signed.example/video")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json")
    def test_successful_video_analyze_returns_storage_url(
        self, mock_run_json, mock_new_job, mock_thread, mock_signed_url
    ):
        mock_run_json.return_value = {
            "title": "Sample Nature Video",
            "duration": 45,
            "thumbnail": "https://example.com/thumb.jpg",
            "formats": [
                {
                    "format_id": "18",
                    "vcodec": "avc1",
                    "acodec": "mp4a",
                    "height": 720,
                    "ext": "mp4",
                    "url": "https://example.com/stream_720p.mp4",
                }
            ],
        }
        mock_new_job.return_value = server.Job(
            id="abc123", kind="video", source="https://example.com/video/123",
            status="ready", storage_object="vidsave-downloads/abc123.mp4",
            title="Sample Nature Video", ext="mp4", duration=45,
        )

        res = self.client.post(
            "/api/analyze",
            json={"url": "https://example.com/video/123", "type": "video"},
        )
        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        self.assertEqual(data["status"], "success")
        self.assertEqual(data["download_url"], "https://signed.example/video")
        self.assertEqual(data["headers"], {})
        mock_signed_url.assert_called_once_with("vidsave-downloads/abc123.mp4")
        self.assertEqual(data["title"], "Sample Nature Video")
        self.assertEqual(data["ext"], "mp4")
        self.assertEqual(data["filename"], "Sample Nature Video.mp4")

    @patch("server.firebase_storage.signed_url", return_value="https://signed.example/audio")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json")
    def test_successful_mp3_analyze_returns_audio_download_url(
        self, mock_run_json, mock_new_job, mock_thread, mock_signed_url
    ):
        mock_run_json.return_value = {
            "title": "Chill Acoustic Song",
            "duration": 180,
            "thumbnail": "https://example.com/audio_thumb.jpg",
            "formats": [
                {
                    "format_id": "140",
                    "vcodec": "none",
                    "acodec": "mp3",
                    "abr": 128,
                    "ext": "mp3",
                    "url": "https://example.com/audio_stream.mp3",
                }
            ],
        }
        mock_new_job.return_value = server.Job(
            id="audio1", kind="audio", source="https://example.com/music/456",
            status="ready", storage_object="vidsave-downloads/audio1.mp3",
            title="Chill Acoustic Song", ext="mp3", duration=180,
        )

        res = self.client.post(
            "/api/analyze",
            json={"url": "https://example.com/music/456", "type": "mp3"},
        )
        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        self.assertEqual(data["status"], "success")
        self.assertEqual(data["download_url"], "https://signed.example/audio")
        mock_signed_url.assert_called_once_with("vidsave-downloads/audio1.mp3")
        self.assertEqual(data["title"], "Chill Acoustic Song")
        self.assertEqual(data["type"], "mp3")
        self.assertEqual(data["ext"], "mp3")

    @patch("server._direct_proxy_job")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json")
    def test_m4a_audio_stream_is_not_mislabelled_as_mp3(
        self, mock_run_json, mock_new_job, mock_thread, mock_proxy_job
    ):
        """An AAC/M4A stream must be extracted into a real MP3 server-side.

        Serving those bytes under a .mp3 name is exactly why downloaded tracks
        failed to play in music apps.
        """
        mock_run_json.return_value = {
            "title": "Chill Acoustic Song",
            "duration": 180,
            "formats": [
                {
                    "format_id": "140",
                    "vcodec": "none",
                    "acodec": "mp4a.40.2",
                    "abr": 128,
                    "ext": "m4a",
                    "url": "https://example.com/audio_stream.m4a",
                }
            ],
        }
        job = MagicMock()
        job.id = "jobmp3"
        job.storage_object = None
        job.status = "ready"
        job.ext = "mp3"
        job.title = "Chill Acoustic Song"
        job.duration = 180
        mock_new_job.return_value = job

        res = self.client.post(
            "/api/analyze",
            json={"url": "https://example.com/music/456", "type": "mp3"},
        )

        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        mock_proxy_job.assert_not_called()
        self.assertEqual(data["ext"], "mp3")
        self.assertTrue(data["filename"].endswith(".mp3"))
        self.assertNotIn(".m4a", data["filename"])

    @patch("server._fallback_regex_scrape", return_value=None)
    @patch("server._direct_proxy_job")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json")
    def test_video_only_formats_are_merged_instead_of_returned_silent(
        self, mock_run_json, mock_new_job, mock_thread, mock_proxy_job, mock_fallback
    ):
        """DASH sources expose video-only streams; handing one over is silent."""
        mock_run_json.return_value = {
            "title": "Reel With Sound",
            "duration": 30,
            "formats": [
                {
                    "format_id": "v1080",
                    "vcodec": "avc1.640028",
                    "acodec": "none",
                    "height": 1080,
                    "ext": "mp4",
                    "url": "https://example.com/video_only_1080.mp4",
                },
                {
                    "format_id": "v720",
                    "vcodec": "avc1.64001f",
                    "acodec": "none",
                    "height": 720,
                    "ext": "mp4",
                    "url": "https://example.com/video_only_720.mp4",
                },
            ],
        }
        job = MagicMock()
        job.id = "jobmerged"
        job.storage_object = None
        job.status = "ready"
        job.ext = "mp4"
        job.title = "Reel With Sound"
        job.duration = 30
        mock_new_job.return_value = job

        res = self.client.post(
            "/api/analyze",
            json={"url": "https://example.com/reel/1", "type": "video"},
        )

        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        mock_proxy_job.assert_not_called()
        self.assertIn("job=jobmerged", data["download_url"])
        self.assertEqual(data["ext"], "mp4")


class StreamValidationTests(unittest.TestCase):
    def setUp(self):
        self.original_api_key = server.API_KEY
        self.original_limiter_enabled = server.limiter.enabled
        server.API_KEY = "test-api-key"
        server.limiter.enabled = False
        self.client = server.app.test_client()
        self.client.environ_base["HTTP_X_API_KEY"] = server.API_KEY
        server.limiter.reset()

    def tearDown(self):
        server.API_KEY = self.original_api_key
        server.limiter.enabled = self.original_limiter_enabled
        server.limiter.reset()

    def test_pick_direct_format_rejects_video_only_streams(self):
        video_only = {
            "vcodec": "avc1",
            "acodec": "none",
            "url": "https://example.com/v.mp4",
        }
        self.assertIsNone(server._pick_direct_format(dict(video_only), "video"))
        self.assertIsNone(
            server._pick_direct_format({"requested_formats": [video_only]}, "video")
        )

        progressive = {
            "vcodec": "avc1",
            "acodec": "mp4a.40.2",
            "url": "https://example.com/av.mp4",
        }
        self.assertEqual(
            server._pick_direct_format(progressive, "video")["url"],
            "https://example.com/av.mp4",
        )

    def test_pick_direct_format_rejects_audio_only_stream_for_video(self):
        audio_only = {
            "vcodec": "none",
            "acodec": "aac",
            "ext": "mp4",
            "url": "https://example.com/audio-in-mp4.mp4",
        }
        self.assertIsNone(
            server._pick_direct_format(
                {"requested_formats": [audio_only]}, "video"
            )
        )

    def test_video_job_rejects_file_without_video_stream(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "audio-only.mp4"
            path.write_bytes(b"audio")
            job = server.Job(
                id="audio-only",
                kind="video",
                source="https://example.com/video",
            )
            with (
                patch.object(server, "_run_json", return_value={"title": "Sample"}),
                patch.object(server, "_download_job_to_disk", return_value=str(path)),
                patch.object(server, "_stream_types", return_value={"audio"}),
                patch.object(server, "_update_job_in_db"),
            ):
                server._work(job)

        self.assertEqual(job.status, "error")
        self.assertIn("video akışı", job.error.lower())

    def test_audio_kind_rejects_progressive_video_stream(self):
        progressive = {
            "vcodec": "avc1",
            "acodec": "mp4a.40.2",
            "ext": "mp4",
            "url": "https://example.com/video.mp4",
        }
        self.assertIsNone(server._pick_direct_format(progressive, "audio"))

    def test_is_mp3_file_accepts_id3_and_mpeg_sync(self):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            id3_path = Path(tmp) / "with_id3.mp3"
            id3_path.write_bytes(b"ID3\x03\x00\x00\x00\x00\x00\x00")
            self.assertTrue(server._is_mp3_file(str(id3_path)))

            fake_mp3 = Path(tmp) / "fake.mp3"
            fake_mp3.write_bytes(b"\x00\x00\x00\x1cftypM4A ")
            self.assertFalse(server._is_mp3_file(str(fake_mp3)))

    def test_mp3_signature_accepts_raw_frame_sync(self):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            raw = Path(tmp) / "raw.mp3"
            raw.write_bytes(bytes([0xFF, 0xFB, 0x90, 0x64]))
            self.assertTrue(server._is_mp3_file(str(raw)))

    @patch("server._fallback_regex_scrape")
    @patch("server.threading.Thread")
    @patch("server._new_job")
    @patch("server._run_json")
    def test_mp3_analyze_never_falls_back_to_video_format(
        self, mock_run_json, mock_new_job, mock_thread, mock_fallback
    ):
        mock_run_json.return_value = {
            "title": "Video With Audio",
            "formats": [
                {
                    "vcodec": "avc1",
                    "acodec": "mp4a.40.2",
                    "ext": "mp4",
                    "url": "https://example.com/video_with_audio.mp4",
                }
            ],
        }
        mock_new_job.return_value.status = "error"
        mock_fallback.return_value = {
            "url": "https://example.com/video_fallback.mp4",
            "ext": "mp4",
        }

        res = self.client.post(
            "/api/analyze",
            json={"url": "https://example.com/music/789", "type": "mp3"},
        )

        self.assertEqual(res.status_code, 422)
        self.assertEqual(res.get_json()["status"], "error")
        mock_fallback.assert_not_called()
        mock_thread.assert_called_once()

    def test_impersonate_flag_requires_curl_cffi(self):
        with patch.object(server, "HAS_CURL_CFFI", False):
            args = server._base_args()
        self.assertNotIn("--impersonate", args)

        with patch.object(server, "HAS_CURL_CFFI", True):
            args = server._base_args()
        self.assertIn("--impersonate", args)


class InstagramRedirectTests(unittest.TestCase):
    @staticmethod
    def response(status, location=None):
        response = MagicMock()
        response.__enter__.return_value = response
        response.status_code = status
        response.headers = {"Location": location} if location else {}
        return response

    def test_share_link_and_writable_secret_are_used_for_both_ytdlp_paths(self):
        share_url = "https://www.instagram.com/share/reel/abc/"
        reel_url = "https://www.instagram.com/reel/actual/"
        commands = []
        with tempfile.TemporaryDirectory() as directory:
            secret = Path(directory) / "secret.txt"
            writable = Path(directory) / "cookies.txt"
            secret.write_text(
                "# Netscape HTTP Cookie File\n"
                ".instagram.com\tTRUE\t/\tTRUE\t2147483647\tsessionid\ttest\n",
                encoding="utf-8",
            )
            session = MagicMock()
            session.__enter__.return_value = session
            session.get.side_effect = [
                self.response(302, "/reel/actual/"), self.response(200),
                self.response(302, "/reel/actual/"), self.response(200),
            ]

            def execute(cmd, **kwargs):
                commands.append(cmd)
                if "-o" in cmd:
                    (Path(directory) / "job.mp4").write_bytes(b"video")
                    return subprocess.CompletedProcess(cmd, 0, "", "")
                return subprocess.CompletedProcess(cmd, 0, '{"id":"actual"}', "")

            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", None),
                patch.object(server, "SECRET_COOKIE_PATH", secret),
                patch.object(server, "WRITABLE_COOKIE_PATH", writable),
                patch.object(server, "_get_platform_cookie_file", return_value=None),
                patch.object(server, "WORK_DIR", directory),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server.requests, "Session", return_value=session),
                patch.object(server, "validate_public_http_url"),
                patch.object(server, "_execute_ytdlp", side_effect=execute),
            ):
                server._run_json(share_url, "video")
                server._download_job_to_disk(server.Job(
                    id="job", kind="video", source=share_url,
                ))
                with yt_dlp.YoutubeDL({"quiet": True, "cookiefile": str(writable)}) as ydl:
                    ydl.cookiejar
                self.assertEqual(secret.read_text(encoding="utf-8").count("sessionid"), 1)

            self.assertEqual(len(commands), 2)
            for cmd in commands:
                self.assertEqual(cmd[-1], reel_url)
                options = yt_dlp.parse_options(cmd[len(server._ytdlp_prefix()):]).ydl_opts
                self.assertEqual(options["cookiefile"], str(writable))
            self.assertEqual(session.get.call_count, 4)
            cookie_jar = session.cookies.update.call_args.args[0]
            self.assertEqual([cookie.name for cookie in cookie_jar], ["sessionid"])
            self.assertEqual(cookie_jar.filename, str(writable))
            for call in session.get.call_args_list:
                self.assertEqual(call.kwargs["headers"]["User-Agent"], server.BROWSER_UA)
            with server.requests.Session() as real_session:
                real_session.cookies.update(cookie_jar)
                prepared = real_session.prepare_request(server.requests.Request(
                    "GET", share_url, headers={"User-Agent": server.BROWSER_UA},
                ))
            self.assertIn("sessionid=test", prepared.headers["Cookie"])

    def test_redirect_to_other_host_is_rejected_without_fetching_it(self):
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.return_value = self.response(302, "http://127.0.0.1/private")
        with (
            patch.object(server.requests, "Session", return_value=session),
            patch.object(server, "validate_public_http_url"),
        ):
            with self.assertRaisesRegex(RuntimeError, "hedefi geçersiz"):
                server._resolve_instagram_url("https://instagram.com/share/abc/", None)
        session.get.assert_called_once()

    def test_unresolved_share_link_falls_back_to_original(self):
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.return_value = self.response(200)
        with (
            patch.object(server.requests, "Session", return_value=session),
            patch.object(server, "validate_public_http_url"),
        ):
            original = "https://instagram.com/share/abc/"
            self.assertEqual(server._resolve_instagram_url(original, None), original)

    def test_share_redirect_to_login_falls_back_to_original(self):
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.return_value = self.response(302, "/accounts/login/")
        with (
            patch.object(server.requests, "Session", return_value=session),
            patch.object(server, "validate_public_http_url"),
        ):
            original = "https://instagram.com/share/abc/"
            self.assertEqual(server._resolve_instagram_url(original, None), original)

    def test_share_redirect_failures_fall_back_to_original(self):
        original = "https://instagram.com/share/abc/"
        cases = (
            [self.response(302, "/share/second/"), self.response(200)],
            [self.response(403)],
            [self.response(302)],
            [server.requests.Timeout("timeout")],
            [self.response(302, "/share/loop/") for _ in range(6)],
        )
        for responses in cases:
            with self.subTest(responses=responses):
                session = MagicMock()
                session.__enter__.return_value = session
                session.get.side_effect = responses
                with (
                    patch.object(server.requests, "Session", return_value=session),
                    patch.object(server, "validate_public_http_url"),
                ):
                    self.assertEqual(server._resolve_instagram_url(original, None), original)

    def test_invalid_instagram_destination_is_not_sent_to_ytdlp(self):
        with patch.object(server, "validate_public_http_url", side_effect=ValueError("private")):
            with self.assertRaisesRegex(RuntimeError, "adresi geçersiz"):
                server._resolve_instagram_url("https://instagram.com/share/abc/", None)

    def test_non_share_login_error_is_preserved(self):
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.return_value = self.response(403)
        with (
            patch.object(server.requests, "Session", return_value=session),
            patch.object(server, "validate_public_http_url"),
        ):
            with self.assertRaises(server.InstagramLoginRequired):
                server._resolve_instagram_url("https://instagram.com/reel/abc/", None)

    def test_unresolved_share_reaches_ytdlp_for_analysis_and_download(self):
        original = "https://instagram.com/share/abc/"
        commands = []
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.side_effect = [self.response(200), self.response(200)]

        def execute(cmd, **kwargs):
            commands.append(cmd)
            if "-o" in cmd:
                (Path(directory) / "job.mp4").write_bytes(b"video")
                return subprocess.CompletedProcess(cmd, 0, "", "")
            return subprocess.CompletedProcess(cmd, 0, '{"id":"actual"}', "")

        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "cookies.txt"
            cookie_path.write_text("# Netscape HTTP Cookie File\n", encoding="utf-8")
            with (
                patch.object(server, "INSTAGRAM_COOKIE_FILE", str(cookie_path)),
                patch.object(server, "WORK_DIR", directory),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server.requests, "Session", return_value=session),
                patch.object(server, "validate_public_http_url"),
                patch.object(server, "_execute_ytdlp", side_effect=execute),
            ):
                server._run_json(original, "video")
                server._download_job_to_disk(server.Job(
                    id="job", kind="video", source=original,
                ))
            self.assertEqual([cmd[-1] for cmd in commands], [original, original])
            for cmd in commands:
                options = yt_dlp.parse_options(cmd[len(server._ytdlp_prefix()):]).ydl_opts
                self.assertEqual(options["cookiefile"], str(cookie_path))

    def test_schemeless_instagram_url_is_resolved_without_changing_searches(self):
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.side_effect = [self.response(302, "/reel/actual/"), self.response(200)]
        with (
            patch.object(server.requests, "Session", return_value=session),
            patch.object(server, "validate_public_http_url"),
        ):
            self.assertEqual(
                server._resolve_instagram_url("instagram.com/share/abc/", None),
                "https://instagram.com/reel/actual/",
            )
            search = "ytsearch1:music [live"
            self.assertEqual(server._resolve_instagram_url(search, None), search)

    def test_analyze_and_resolve_use_redirected_or_original_share_url(self):
        share_url = "https://instagram.com/share/abc/"
        reel_url = "https://instagram.com/p/actual/"
        commands = []
        job = server.Job(id="redirect-test", kind="video", source=share_url, info_only=True)
        thread = MagicMock()
        thread.start.side_effect = lambda: server._work(job)
        session = MagicMock()
        session.__enter__.return_value = session
        session.get.side_effect = [
            self.response(302, "/p/actual/"), self.response(200),
            self.response(302, "/p/actual/"), self.response(200),
            self.response(200), self.response(200),
        ]

        def execute(cmd, **kwargs):
            commands.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, '{"id":"actual","formats":[]}', "")

        with tempfile.TemporaryDirectory() as directory:
            cookie_path = Path(directory) / "cookies.txt"
            cookie_path.write_text("# Netscape HTTP Cookie File\n", encoding="utf-8")
            with (
                patch.object(server, "API_KEY", "test-api-key"),
                patch.object(server.limiter, "enabled", False),
                patch.object(server, "INSTAGRAM_COOKIE_FILE", str(cookie_path)),
                patch.object(server.requests, "Session", return_value=session),
                patch.object(server, "validate_public_http_url"),
                patch.object(server, "_unshorten_redirects", side_effect=lambda url: url),
                patch.object(server, "_execute_ytdlp", side_effect=execute),
                patch.object(server, "_fallback_regex_scrape", return_value={
                    "url": "https://cdn.example/photo.jpg", "ext": "jpg",
                }),
                patch.object(server, "_direct_proxy_job", return_value="https://vidsave.test/photo"),
                patch.object(server, "_new_job", return_value=job),
                patch.object(server, "_update_job_in_db"),
                patch.object(server.threading, "Thread", return_value=thread),
            ):
                client = server.app.test_client()
                client.environ_base["HTTP_X_API_KEY"] = "test-api-key"
                analyze = client.post("/api/analyze", json={"url": share_url, "type": "photo"})
                resolve = client.post("/api/resolve", json={"url": share_url, "info": True})
                analyze_fallback = client.post("/api/analyze", json={"url": share_url, "type": "photo"})
                resolve_fallback = client.post("/api/resolve", json={"url": share_url, "info": True})

        self.assertEqual(analyze.status_code, 200)
        self.assertEqual(resolve.status_code, 200)
        self.assertEqual(analyze_fallback.status_code, 200)
        self.assertEqual(resolve_fallback.status_code, 200)
        self.assertEqual(job.status, "info")
        self.assertEqual([cmd[-1] for cmd in commands], [reel_url, reel_url, share_url, share_url])


if __name__ == "__main__":
    unittest.main()
