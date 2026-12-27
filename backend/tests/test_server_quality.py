import json
import unittest
from unittest.mock import MagicMock, patch

import yt_dlp

from backend import server


class ServerQualityTests(unittest.TestCase):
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

    @patch("backend.server._run_json")
    def test_info_probe_returns_available_qualities(self, mock_run_json):
        mock_run_json.return_value = {
            "title": "Sample 4K Nature Video",
            "duration": 120,
            "uploader": "NatureChannel",
            "formats": [
                {"height": 1080, "filesize": 50000000, "vcodec": "avc1"},
                {"height": 720, "filesize": 25000000, "vcodec": "avc1"},
                {"height": 480, "filesize": 12000000, "vcodec": "avc1"},
                {"height": None, "filesize": 5000000, "vcodec": "none"},  # audio only, ignored
            ],
        }

        response = self.client.post(
            "/api/resolve",
            json={
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "kind": "video",
                "info": True,
            },
        )
        self.assertEqual(response.status_code, 200)
        data = response.get_json()
        self.assertEqual(data["status"], "info")
        self.assertEqual(data["title"], "Sample 4K Nature Video")
        self.assertEqual(data["duration"], 120)
        self.assertEqual(data["uploader"], "NatureChannel")
        qualities = data["qualities"]
        self.assertEqual(len(qualities), 3)
        self.assertEqual(qualities[0]["height"], 1080)
        self.assertEqual(qualities[0]["label"], "1080p")
        self.assertEqual(qualities[1]["height"], 720)
        self.assertEqual(qualities[2]["height"], 480)

    @patch("backend.server.validate_public_http_url")
    @patch("backend.server._run_json")
    @patch("backend.server._pick_direct_format")
    @patch("backend.server._is_direct_url_accessible", return_value=True)
    @patch("backend.server._work")
    def test_height_is_passed_to_format_selector(
        self, mock_work, mock_is_direct, mock_pick_direct, mock_run_json, mock_validate
    ):
        mock_work.side_effect = lambda job: setattr(job, "status", "ready")
        mock_run_json.return_value = {
            "title": "Short Clip",
            "url": "https://cdn.example/video_720.mp4",
            "ext": "mp4",
        }
        mock_pick_direct.return_value = {
            "url": "https://cdn.example/video_720.mp4",
            "ext": "mp4",
            "height": 720,
        }

        response = self.client.post(
            "/api/resolve",
            json={
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "kind": "video",
                "height": 720,
            },
        )
        self.assertEqual(response.status_code, 200)
        data = response.get_json()
        self.assertEqual(data["status"], "ready")
        self.assertEqual(data["height"], 720)

    @patch("backend.server.validate_public_http_url")
    @patch("backend.server._run_json")
    @patch("backend.server._pick_direct_format")
    @patch("backend.server._is_direct_url_accessible", return_value=True)
    @patch("backend.server._work")
    def test_polling_with_height_and_job_id_reuses_existing_job(
        self, mock_work, mock_is_direct, mock_pick_direct, mock_run_json, mock_validate
    ):
        mock_work.side_effect = lambda job: setattr(job, "status", "ready")
        mock_run_json.return_value = {
            "title": "Short Clip",
            "url": "https://cdn.example/video_720.mp4",
            "ext": "mp4",
        }
        mock_pick_direct.return_value = {
            "url": "https://cdn.example/video_720.mp4",
            "ext": "mp4",
            "height": 720,
        }

        # First request creates the job
        res1 = self.client.post(
            "/api/resolve",
            json={
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "kind": "video",
                "height": 720,
            },
        )
        self.assertEqual(res1.status_code, 200)
        job_id = res1.get_json()["job"]

        # Second poll request carries url + height + job: must return same job!
        res2 = self.client.post(
            "/api/resolve",
            json={
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "kind": "video",
                "height": 720,
                "job": job_id,
            },
        )
        self.assertEqual(res2.status_code, 200)
        data2 = res2.get_json()
        self.assertEqual(data2["job"], job_id)
        self.assertEqual(data2["status"], "ready")

    def test_invalid_height_returns_bad_request(self):
        response = self.client.post(
            "/api/resolve",
            json={
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "height": "not-a-number",
            },
        )
        self.assertEqual(response.status_code, 400)
        data = response.get_json()
        self.assertEqual(data["error"]["code"], "quality.invalid")

    def test_quality_aliases_and_invalid_audio_bitrates(self):
        source = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        for kind, field, value, expected in (
            ("video", "maxHeight", 720, 720),
            ("video", "height", 480, 480),
            ("audio", "audioBitrate", "128K", 128),
            ("audio", "audioBitrate", "192K", 192),
            ("audio", "audioBitrate", "320K", 320),
            ("audio", "height", 192, 192),
        ):
            with self.subTest(field=field, value=value):
                job = server.Job(id="test", kind=kind, source=source, status="ready")
                with (
                    patch("backend.server._new_job", return_value=job) as new_job,
                    patch("backend.server.threading.Thread"),
                ):
                    response = self.client.post(
                        "/api/resolve",
                        json={"url": source, "kind": kind, field: value},
                    )
                self.assertEqual(response.status_code, 200)
                self.assertEqual(new_job.call_args.kwargs["height"], expected)

        for value in ("999K", "0", "abc", True):
            with self.subTest(invalid=value):
                response = self.client.post(
                    "/api/resolve",
                    json={"url": source, "kind": "audio", "audioBitrate": value},
                )
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.get_json()["error"]["code"], "quality.invalid")

    def test_selector_chooses_nearest_lower_quality_without_uncapped_fallback(self):
        formats = [
            {"format_id": str(height), "ext": "mp4", "vcodec": "avc1",
             "acodec": "none", "height": height, "url": "https://cdn.example/video"}
            for height in (360, 480, 1080)
        ]
        audio = {"format_id": "audio", "ext": "m4a", "vcodec": "none",
                 "acodec": "aac", "url": "https://cdn.example/audio"}
        with yt_dlp.YoutubeDL({"quiet": True}) as ydl:
            selector = ydl.build_format_selector(server._format_selector("video", 720))
            chosen = list(selector({"formats": formats + [audio], "incomplete_formats": False}))
            self.assertEqual(chosen[0]["format_id"], "480+audio")
            progressive = [
                {**item, "acodec": "aac"} for item in formats
            ]
            chosen = list(selector({"formats": progressive, "incomplete_formats": False}))
            self.assertEqual(chosen[0]["format_id"], "480")
            chosen = list(selector({"formats": [formats[-1], audio], "incomplete_formats": False}))
            self.assertEqual(chosen, [])

    def test_unverified_or_over_cap_direct_stream_is_not_returned(self):
        for direct_height in (None, 1080):
            with self.subTest(height=direct_height):
                job = server.Job(
                    id="selected", kind="video",
                    source="https://youtube.com/watch?v=test", height=720,
                )
                info = {"title": "clip", "url": "https://cdn.example/video.mp4",
                        "ext": "mp4", "height": direct_height}
                with (
                    patch.object(server, "_run_json", return_value=info),
                    patch.object(server, "_pick_direct_format", return_value=info),
                    patch.object(server, "_download_job_to_disk", side_effect=RuntimeError("checked")),
                    patch.object(server, "_update_job_in_db"),
                ):
                    server._work(job)
                self.assertEqual(job.status, "error")
                self.assertIsNone(job.direct_url)

    @patch("backend.server._run_json")
    def test_search_query_like_blok3_resolves_and_probes(self, mock_run_json):
        mock_run_json.return_value = {
            "title": "BLOK3 - BAYBAY (Official Video)",
            "duration": 154,
            "uploader": "BLOK3",
            "webpage_url": "https://www.youtube.com/watch?v=mock123",
            "formats": [
                {"height": 1080, "filesize": 40000000, "vcodec": "avc1"},
                {"height": 720, "filesize": 20000000, "vcodec": "avc1"},
            ],
        }

        # User types search phrase "blok3 indir" instead of a raw URL
        response = self.client.post(
            "/api/resolve",
            json={
                "url": "blok3 indir",
                "kind": "video",
                "info": True,
            },
        )
        self.assertEqual(response.status_code, 200)
        data = response.get_json()
        self.assertEqual(data["status"], "info")
        self.assertEqual(data["inputMode"], "search")
        self.assertEqual(data["title"], "BLOK3 - BAYBAY (Official Video)")
        self.assertEqual(len(data["qualities"]), 2)
        self.assertEqual(data["qualities"][0]["height"], 1080)
        self.assertEqual(data["qualities"][1]["height"], 720)


if __name__ == "__main__":
    unittest.main()
