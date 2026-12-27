from __future__ import annotations

import subprocess
import shutil
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import server


class AudioConversionTests(unittest.TestCase):
    def test_audio_download_converts_single_file_m4a_to_mp3(self):
        info = {
            "title": "test-audio",
            "url": "https://cdn.example/test-audio.m4a",
            "ext": "m4a",
            "vcodec": "none",
            "acodec": "mp4a.40.2",
        }

        with tempfile.TemporaryDirectory() as work_dir:
            job = server.Job(
                id="audio-job",
                kind="audio",
                source="https://media.example/manifest.mpd",
            )

            def fake_run(command, **_kwargs):
                self.assertIn("-x", command)
                self.assertEqual(command[command.index("--audio-format") + 1], "mp3")
                self.assertEqual(command[command.index("--audio-quality") + 1], "0")
                output = Path(work_dir, "audio-job.mp3")
                output.write_bytes(b"ID3 test audio")
                return subprocess.CompletedProcess(command, 0, "", "")

            with (
                patch.object(server, "_run_json", return_value=info),
                patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                patch.object(server, "WORK_DIR", work_dir),
                patch.object(server.subprocess, "run", side_effect=fake_run),
                patch.object(server.firebase_storage, "upload_media", return_value="vidsave-downloads/audio-job.mp3"),
                patch.object(server.firebase_storage, "signed_url", return_value="https://signed.example"),
            ):
                server._work(job)

        self.assertEqual(job.status, "ready")
        self.assertEqual(job.ext, "mp3")
        self.assertEqual(job.mime, "audio/mpeg")
        self.assertEqual(job.filename, "test-audio.mp3")
        self.assertIsNone(job.filepath)
        self.assertEqual(job.storage_object, "vidsave-downloads/audio-job.mp3")

    def test_selected_bitrates_are_passed_to_ytdlp(self):
        for bitrate in (128, 192, 320):
            with self.subTest(bitrate=bitrate), tempfile.TemporaryDirectory() as work_dir:
                job = server.Job(
                    id="selected-audio", kind="audio", height=bitrate,
                    source="https://media.example/audio",
                )

                def fake_execute(command, **_kwargs):
                    self.assertEqual(
                        command[command.index("--audio-quality") + 1], f"{bitrate}K"
                    )
                    Path(work_dir, "selected-audio.mp3").write_bytes(b"ID3 sample")
                    return subprocess.CompletedProcess(command, 0, "", "")

                with (
                    patch.object(server, "FFMPEG_PATH", "ffmpeg"),
                    patch.object(server, "WORK_DIR", work_dir),
                    patch.object(server, "_execute_ytdlp", side_effect=fake_execute),
                ):
                    server._download_job_to_disk(job)

    def test_selected_bitrate_requires_ffmpeg(self):
        job = server.Job(id="no-ffmpeg", kind="audio", source="https://media.example/a", height=128)
        with patch.object(server, "FFMPEG_PATH", None):
            with self.assertRaisesRegex(RuntimeError, "ffmpeg"):
                server._download_job_to_disk(job)

    def test_selected_bitrate_rejects_non_mp3_output(self):
        job = server.Job(id="wrong-format", kind="audio", source="https://media.example/a", height=128)
        with (
            patch.object(server, "_run_json", return_value={"title": "sample"}),
            patch.object(server, "_download_job_to_disk", return_value="sample.m4a"),
            patch.object(server, "_update_job_in_db"),
        ):
            server._work(job)
        self.assertEqual(job.status, "error")
        self.assertIn("MP3", job.error)

    @unittest.skipUnless(server.FFMPEG_PATH and server.FFPROBE_PATH, "ffmpeg and ffprobe required")
    def test_selected_bitrates_reencode_already_mp3_sources_and_effects(self):
        with tempfile.TemporaryDirectory() as work_dir:
            wav = Path(work_dir, "source.wav")
            original_mp3 = Path(work_dir, "original.mp3")
            with wave.open(str(wav), "wb") as stream:
                stream.setnchannels(1)
                stream.setsampwidth(2)
                stream.setframerate(44100)
                stream.writeframes(b"\0\0" * 88200)
            subprocess.run(
                [server.FFMPEG_PATH, "-y", "-i", str(wav), "-b:a", "192k", str(original_mp3)],
                check=True, capture_output=True,
            )
            for bitrate in (128, 192, 320):
                with self.subTest(bitrate=bitrate):
                    input_mp3 = Path(work_dir, f"source-{bitrate}.mp3")
                    shutil.copyfile(original_mp3, input_mp3)
                    job = server.Job(
                        id=f"audio-{bitrate}", kind="audio",
                        source="https://media.example/audio", height=bitrate,
                        audio_effect="bassboost" if bitrate == 320 else "normal",
                    )
                    verified_mp3 = Path(work_dir, f"verified-{bitrate}.mp3")

                    def upload(path, *_args):
                        shutil.copyfile(path, verified_mp3)
                        return "vidsave-downloads/test.mp3"

                    with (
                        patch.object(server, "_run_json", return_value={"title": "sample"}),
                        patch.object(server, "_download_job_to_disk", return_value=str(input_mp3)),
                        patch.object(server, "_update_job_in_db"),
                        patch.object(server, "_fetch_lyrics_online", return_value=None),
                        patch.object(server, "WORK_DIR", work_dir),
                        patch.object(server.firebase_storage, "upload_media", side_effect=upload),
                        patch.object(server.firebase_storage, "signed_url", return_value="https://signed.example"),
                    ):
                        server._work(job)
                    self.assertEqual(job.status, "ready", job.error)
                    result = subprocess.run(
                        [server.FFPROBE_PATH, "-v", "error", "-select_streams", "a:0",
                         "-show_entries", "stream=bit_rate", "-of", "default=nw=1:nk=1",
                         str(verified_mp3)],
                        check=True, capture_output=True, text=True,
                    )
                    self.assertEqual(int(result.stdout.strip()), bitrate * 1000)


if __name__ == "__main__":
    unittest.main()
