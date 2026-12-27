"""Private, short-lived download links for completed media."""

import datetime
import json
import os
import threading

import firebase_admin
from firebase_admin import credentials, storage
from google.auth.credentials import Signing
from google.auth.transport.requests import Request


_PREFIX = "vidsave-downloads/"
_APP_NAME = "vidsave-storage"
_DEFAULT_BUCKET = "vidsave-800ba.firebasestorage.app"
_lock = threading.Lock()
_verified_bucket = None


def _bucket():
    global _verified_bucket
    name = os.environ.get("FIREBASE_STORAGE_BUCKET", _DEFAULT_BUCKET).strip()
    if not name:
        raise RuntimeError("FIREBASE_STORAGE_BUCKET yapılandırılmamış.")
    with _lock:
        if _verified_bucket is not None and _verified_bucket.name == name:
            return _verified_bucket
        try:
            app = firebase_admin.get_app(_APP_NAME)
        except ValueError:
            raw = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS_JSON", "").strip()
            credential = (
                credentials.Certificate(json.loads(raw))
                if raw else credentials.ApplicationDefault()
            )
            app = firebase_admin.initialize_app(credential, name=_APP_NAME)
        bucket = storage.bucket(name, app=app)
        bucket.reload()
        required_rule = {
            "action": {"type": "Delete"},
            "condition": {"age": 1, "matchesPrefix": [_PREFIX]},
        }
        if not any(dict(rule) == required_rule for rule in bucket.lifecycle_rules):
            raise RuntimeError(
                "Firebase Storage için vidsave-downloads/ önekine ait "
                "1 günlük silme yaşam döngüsü kuralı yapılandırılmamış."
            )
        _verified_bucket = bucket
        return bucket


def upload_media(path, job_id, extension, content_type):
    bucket = _bucket()
    object_name = f"{_PREFIX}{job_id}.{extension}"
    blob = bucket.blob(object_name)
    blob.upload_from_filename(path, content_type=content_type, if_generation_match=0)
    return object_name


def signed_url(object_name):
    bucket = _bucket()
    app = firebase_admin.get_app(_APP_NAME)
    credential = app.credential.get_credential()
    kwargs = {"credentials": credential}
    if not isinstance(credential, Signing):
        credential.refresh(Request())
        email = getattr(credential, "service_account_email", None)
        if not email or email == "default":
            raise RuntimeError("Storage URL imzalama servis hesabı bulunamadı.")
        kwargs.update(service_account_email=email, access_token=credential.token)
    return bucket.blob(object_name).generate_signed_url(
        version="v4",
        expiration=datetime.timedelta(hours=1),
        method="GET",
        **kwargs,
    )
