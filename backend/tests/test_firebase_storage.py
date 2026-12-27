import os
import datetime
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from backend import firebase_storage, server


class FirebaseStorageTests(unittest.TestCase):
    def test_default_bucket_matches_firebase_configuration(self):
        config_path = Path(__file__).resolve().parents[2] / "android" / "app" / "google-services.json"
        project = json.loads(config_path.read_text(encoding="utf-8"))["project_info"]
        bucket = MagicMock()
        bucket.name = project["storage_bucket"]
        bucket.lifecycle_rules = [{
            "action": {"type": "Delete"},
            "condition": {"age": 1, "matchesPrefix": ["vidsave-downloads/"]},
        }]
        with (
            patch.dict(os.environ, {}, clear=True),
            patch.object(firebase_storage, "_verified_bucket", None),
            patch.object(firebase_storage.firebase_admin, "get_app", return_value=object()),
            patch.object(firebase_storage.storage, "bucket", return_value=bucket) as get_bucket,
        ):
            self.assertIs(firebase_storage._bucket(), bucket)
        self.assertEqual(get_bucket.call_args.args[0], project["storage_bucket"])

    def test_empty_bucket_override_fails_explicitly(self):
        with patch.dict(os.environ, {"FIREBASE_STORAGE_BUCKET": " "}):
            with self.assertRaisesRegex(RuntimeError, "FIREBASE_STORAGE_BUCKET"):
                firebase_storage._bucket()

    def test_upload_and_sign_use_private_object_and_one_hour_expiry(self):
        blob = MagicMock()
        blob.generate_signed_url.return_value = "https://signed.example"
        bucket = MagicMock()
        bucket.blob.return_value = blob
        credential = MagicMock(spec=firebase_storage.Signing)
        app = MagicMock()
        app.credential.get_credential.return_value = credential
        with (
            patch.object(firebase_storage, "_bucket", return_value=bucket),
            patch.object(firebase_storage.firebase_admin, "get_app", return_value=app),
        ):
            name = firebase_storage.upload_media("local.mp4", "job", "mp4", "video/mp4")
            url = firebase_storage.signed_url(name)
        self.assertEqual(name, "vidsave-downloads/job.mp4")
        blob.upload_from_filename.assert_called_once_with(
            "local.mp4", content_type="video/mp4", if_generation_match=0,
        )
        blob.generate_signed_url.assert_called_once_with(
            version="v4", expiration=datetime.timedelta(hours=1),
            method="GET", credentials=credential,
        )
        self.assertEqual(url, "https://signed.example")

    def test_requires_matching_lifecycle_rule_without_changing_bucket(self):
        bucket = MagicMock(name="bucket")
        bucket.name = "example.appspot.com"
        bucket.lifecycle_rules = []
        with (
            patch.dict(os.environ, {"FIREBASE_STORAGE_BUCKET": bucket.name}),
            patch.object(firebase_storage, "_verified_bucket", None),
            patch.object(firebase_storage.firebase_admin, "get_app", return_value=object()),
            patch.object(firebase_storage.storage, "bucket", return_value=bucket) as get_bucket,
        ):
            with self.assertRaisesRegex(RuntimeError, "yaşam döngüsü"):
                firebase_storage._bucket()
            bucket.patch.assert_not_called()
            bucket.lifecycle_rules = [{
                "action": {"type": "Delete"},
                "condition": {"age": 1, "matchesPrefix": ["vidsave-downloads/"]},
            }]
            self.assertIs(firebase_storage._bucket(), bucket)
            self.assertEqual(get_bucket.call_args.args[0], "example.appspot.com")

    def test_cloud_run_credentials_use_iam_signing(self):
        blob = MagicMock()
        bucket = MagicMock()
        bucket.blob.return_value = blob
        credential = MagicMock()
        credential.service_account_email = "worker@example.iam.gserviceaccount.com"
        credential.token = "access-token"
        app = MagicMock()
        app.credential.get_credential.return_value = credential
        with (
            patch.object(firebase_storage, "_bucket", return_value=bucket),
            patch.object(firebase_storage.firebase_admin, "get_app", return_value=app),
            patch.object(firebase_storage, "Request") as request,
        ):
            firebase_storage.signed_url("vidsave-downloads/job.mp4")
        credential.refresh.assert_called_once_with(request.return_value)
        self.assertEqual(
            blob.generate_signed_url.call_args.kwargs["service_account_email"],
            credential.service_account_email,
        )
        self.assertEqual(blob.generate_signed_url.call_args.kwargs["access_token"], "access-token")

    def test_completed_media_is_uploaded_then_removed(self):
        for kind, ext, contents in (
            ("video", "mp4", b"video"),
            ("audio", "mp3", b"ID3 audio"),
        ):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as work:
                path = Path(work, f"job.{ext}")
                path.write_bytes(contents)
                job = server.Job(id="job", kind=kind, source="https://example.com/media")

                def upload(filename, job_id, extension, mime):
                    self.assertEqual(Path(filename).read_bytes(), contents)
                    self.assertEqual((job_id, extension), ("job", ext))
                    return f"vidsave-downloads/job.{ext}"

                with (
                    patch.object(server, "WORK_DIR", work),
                    patch.object(server, "_run_json", return_value={"title": "test"}),
                    patch.object(server, "_download_job_to_disk", return_value=str(path)),
                    patch.object(server, "_stream_types", return_value={"video", "audio"}),
                    patch.object(server, "_is_mp3_file", return_value=True),
                    patch.object(server, "_fetch_lyrics_online", return_value=None),
                    patch.object(server, "_update_job_in_db"),
                    patch.object(firebase_storage, "upload_media", side_effect=upload),
                    patch.object(firebase_storage, "signed_url", return_value="https://signed.example"),
                ):
                    server._work(job)
                    payload = server._job_payload(job)
                self.assertEqual(job.status, "ready", job.error)
                self.assertIsNone(job.filepath)
                self.assertFalse(path.exists())
                self.assertEqual(payload["url"], "https://signed.example")
                self.assertEqual(payload["fileSizeInBytes"], len(contents))

    def test_upload_failure_removes_local_file_and_fails_job(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work, "job.mp4")
            path.write_bytes(b"video")
            job = server.Job(id="job", kind="video", source="https://example.com")
            with (
                patch.object(server, "WORK_DIR", work),
                patch.object(server, "_run_json", return_value={"title": "test"}),
                patch.object(server, "_download_job_to_disk", return_value=str(path)),
                patch.object(server, "_stream_types", return_value={"video", "audio"}),
                patch.object(server, "_update_job_in_db"),
                patch.object(firebase_storage, "upload_media", side_effect=RuntimeError("upload failed")),
            ):
                server._work(job)
            self.assertEqual(job.status, "error")
            self.assertIn("upload failed", job.error)
            self.assertFalse(path.exists())

    def test_signing_failure_removes_local_file_and_fails_job(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work, "job.mp4")
            path.write_bytes(b"video")
            job = server.Job(id="job", kind="video", source="https://example.com")
            with (
                patch.object(server, "WORK_DIR", work),
                patch.object(server, "_run_json", return_value={"title": "test"}),
                patch.object(server, "_download_job_to_disk", return_value=str(path)),
                patch.object(server, "_stream_types", return_value={"video", "audio"}),
                patch.object(server, "_update_job_in_db"),
                patch.object(firebase_storage, "upload_media", return_value="vidsave-downloads/job.mp4"),
                patch.object(firebase_storage, "signed_url", side_effect=RuntimeError("signing failed")),
            ):
                server._work(job)
            self.assertEqual(job.status, "error")
            self.assertIn("signing failed", job.error)
            self.assertFalse(path.exists())

    def test_job_storage_metadata_survives_database_reload(self):
        with tempfile.TemporaryDirectory() as work:
            with patch.object(server, "DB_PATH", str(Path(work, "test.db"))):
                server._init_db()
                job = server.Job(
                    id="job", kind="video", source="https://example.com",
                    status="ready", storage_object="vidsave-downloads/job.mp4",
                    file_size=123,
                )
                server._save_job_to_db(job)
                loaded = server._load_job_from_db("job")
                self.assertEqual(loaded.storage_object, job.storage_object)
                self.assertEqual(loaded.file_size, 123)

    def test_completed_job_returns_signed_link_from_resolve(self):
        job = server.Job(
            id="job", kind="video", source="https://example.com/video",
            status="ready", storage_object="vidsave-downloads/job.mp4",
            filename="video.mp4", file_size=123,
        )
        with (
            patch.object(server, "API_KEY", "test-key"),
            patch.object(server.limiter, "enabled", False),
            patch.dict(server._JOBS, {"job": job}),
            patch.object(firebase_storage, "signed_url", return_value="https://signed.example"),
        ):
            response = server.app.test_client().post(
                "/api/resolve", json={"job": "job"},
                headers={"X-Api-Key": "test-key"},
            )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json["url"], "https://signed.example")
        self.assertEqual(response.json["mode"], "storage")
        self.assertEqual(response.json["fileSizeInBytes"], 123)

    def test_analyze_returns_pending_job_without_waiting_for_upload(self):
        job = server.Job(
            id="pending-job", kind="video", source="https://example.com/video",
            status="running",
        )
        with (
            patch.object(server, "API_KEY", "test-key"),
            patch.object(server.limiter, "enabled", False),
            patch.object(server, "_unshorten_redirects", side_effect=lambda url: url),
            patch.object(server, "_run_json", return_value={"title": "test", "url": "https://example.com/video.mp4"}),
            patch.object(server, "_new_job", return_value=job),
            patch.object(server.threading, "Thread"),
        ):
            response = server.app.test_client().post(
                "/api/analyze", json={"url": "https://example.com/video"},
                headers={"X-Api-Key": "test-key"},
            )
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json, {"status": "running", "job": "pending-job"})


if __name__ == "__main__":
    unittest.main()
