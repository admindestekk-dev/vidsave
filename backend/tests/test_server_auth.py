from __future__ import annotations

import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import server


class AuthEndpointTests(unittest.TestCase):
    def setUp(self):
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.original_db_path = server.DB_PATH
        self.original_api_key = server.API_KEY
        self.original_limiter_enabled = server.limiter.enabled
        server.DB_PATH = str(Path(self.temporary_directory.name) / "auth-test.db")
        server.API_KEY = "test-api-key"
        server.limiter.enabled = False
        server._init_db()
        self.client = server.app.test_client()
        self.client.environ_base["HTTP_X_API_KEY"] = server.API_KEY
        server.limiter.reset()

    def tearDown(self):
        server.DB_PATH = self.original_db_path
        server.API_KEY = self.original_api_key
        server.limiter.enabled = self.original_limiter_enabled
        server.limiter.reset()
        self.temporary_directory.cleanup()

    def register(self, email="person@example.com", password="correct horse battery staple"):
        return self.client.post(
            "/api/auth/register", json={"email": email, "password": password}
        )

    def test_register_hashes_password_and_returns_authenticated_session(self):
        response = self.register(" PERSON@example.com ")
        self.assertEqual(response.status_code, 201)
        data = response.get_json()
        self.assertEqual(data["user"]["email"], "person@example.com")
        self.assertTrue(data["token"])

        with closing(sqlite3.connect(server.DB_PATH)) as conn:
            stored_hash = conn.execute(
                "SELECT password_hash FROM users WHERE id = ?",
                (data["user"]["id"],),
            ).fetchone()[0]
        self.assertNotEqual(stored_hash, "correct horse battery staple")
        self.assertIn("scrypt", stored_hash)

        me = self.client.get(
            "/api/auth/me",
            headers={"Authorization": f"Bearer {data['token']}"},
        )
        self.assertEqual(me.status_code, 200)
        self.assertEqual(me.get_json()["user"], data["user"])

    def test_register_rejects_invalid_email_and_weak_password(self):
        invalid_email = self.register("not-an-email")
        self.assertEqual(invalid_email.status_code, 400)
        self.assertEqual(
            invalid_email.get_json()["error"]["code"], "auth.email_invalid"
        )

        weak_password = self.register("valid@example.com", "short")
        self.assertEqual(weak_password.status_code, 400)
        self.assertEqual(
            weak_password.get_json()["error"]["code"], "auth.password_invalid"
        )

    def test_register_rejects_duplicate_email_case_insensitively(self):
        self.assertEqual(self.register().status_code, 201)
        duplicate = self.register("PERSON@example.com")
        self.assertEqual(duplicate.status_code, 409)
        self.assertEqual(duplicate.get_json()["error"]["code"], "auth.email_in_use")

    def test_login_uses_generic_invalid_credentials_and_locks_after_five_failures(self):
        self.assertEqual(self.register().status_code, 201)

        for attempt in range(5):
            response = self.client.post(
                "/api/auth/login",
                json={"email": "person@example.com", "password": "wrong password"},
            )
            self.assertEqual(response.status_code, 401 if attempt < 4 else 429)
            expected = "auth.invalid_credentials" if attempt < 4 else "auth.rate_limited"
            self.assertEqual(response.get_json()["error"]["code"], expected)

        locked = self.client.post(
            "/api/auth/login",
            json={"email": "person@example.com", "password": "correct horse battery staple"},
        )
        self.assertEqual(locked.status_code, 429)

    def test_login_and_logout_revoke_the_session(self):
        self.assertEqual(self.register().status_code, 201)
        response = self.client.post(
            "/api/auth/login",
            json={"email": "person@example.com", "password": "correct horse battery staple"},
        )
        self.assertEqual(response.status_code, 200)
        token = response.get_json()["token"]
        headers = {"Authorization": f"Bearer {token}"}

        logged_out = self.client.post("/api/auth/logout", headers=headers)
        self.assertEqual(logged_out.status_code, 200)
        self.assertEqual(self.client.get("/api/auth/me", headers=headers).status_code, 401)

    def test_delete_account_requires_session_and_deletes_only_session_user(self):
        first = self.register("first@example.com").get_json()
        second = self.register("second@example.com").get_json()

        unauthenticated = self.client.post(
            "/api/auth/delete-account", json={"userId": first["user"]["id"]}
        )
        self.assertEqual(unauthenticated.status_code, 401)

        deleted = self.client.post(
            "/api/auth/delete-account",
            headers={"Authorization": f"Bearer {first['token']}"},
            json={"userId": second["user"]["id"]},
        )
        self.assertEqual(deleted.status_code, 200)
        self.assertEqual(
            self.client.get(
                "/api/auth/me",
                headers={"Authorization": f"Bearer {first['token']}"},
            ).status_code,
            401,
        )
        self.assertEqual(
            self.client.get(
                "/api/auth/me",
                headers={"Authorization": f"Bearer {second['token']}"},
            ).status_code,
            200,
        )
        with closing(sqlite3.connect(server.DB_PATH)) as conn:
            remaining_sessions = conn.execute(
                "SELECT user_id FROM auth_sessions"
            ).fetchall()
            remaining_users = conn.execute("SELECT id FROM users").fetchall()
        self.assertEqual(remaining_sessions, [(second["user"]["id"],)])
        self.assertEqual(remaining_users, [(second["user"]["id"],)])


if __name__ == "__main__":
    unittest.main()
