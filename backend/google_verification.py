"""Server-side Firebase identity verification."""

import json
import os

class VerificationError(Exception):
    def __init__(self, code, status):
        self.code = code
        self.status = status
        super().__init__(code)


def _service_account():
    raw = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS_JSON", "")
    try:
        info = json.loads(raw)
        if not isinstance(info, dict) or info.get("type") != "service_account":
            raise ValueError()
        if not all(info.get(key) for key in ("project_id", "client_email", "private_key", "token_uri")):
            raise ValueError()
        return info
    except (ValueError, TypeError):
        raise VerificationError("google.config_unavailable", 503) from None


def verify_firebase_token(token):
    import firebase_admin
    from firebase_admin import auth, credentials

    if os.environ.get("FIREBASE_AUTH_EMULATOR_HOST"):
        raise VerificationError("google.config_unavailable", 503)
    info = _service_account()
    project_id = os.environ.get("FIREBASE_PROJECT_ID", "").strip() or info["project_id"]
    try:
        # A separate app avoids coupling to any default Firebase app in the host.
        app_name = "vidsave-" + project_id
        try:
            app = firebase_admin.get_app(app_name)
        except ValueError:
            try:
                app = firebase_admin.initialize_app(
                    credentials.Certificate(info), {"projectId": project_id}, name=app_name
                )
            except ValueError:
                app = firebase_admin.get_app(app_name)
    except Exception:
        raise VerificationError("google.config_unavailable", 503) from None
    try:
        claims = auth.verify_id_token(token, app=app)
    except auth.CertificateFetchError:
        raise VerificationError("google.upstream_unavailable", 502) from None
    except auth.InvalidIdTokenError:
        raise VerificationError("auth.google_token_invalid", 401) from None
    except Exception:
        raise VerificationError("google.upstream_unavailable", 502) from None
    return claims


