import os
import io
import base64
import importlib
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from backend.main import app, handler
from core import config, security

# Create a fake browser to hit the API
client = TestClient(app)
API_KEY = os.environ["API_SECRET_KEY"]

# -----------------
# Success tests
# -----------------

def test_upload_success():
    fake_watched = io.BytesIO(b"Year\n1999\n2001\n2008")
    fake_ratings = io.BytesIO(b"Rating\n4.5\n5.0\n3.0")
    fake_diary = io.BytesIO(b"Watched Date\n2024-05-30\n2024-06-11\n2024-06-30")
    
    files = [
        ("files", ("watched.csv", fake_watched, "text/csv")),
        ("files", ("ratings.csv", fake_ratings, "text/csv")),
        ("files", ("diary.csv", fake_diary, "text/csv"))
    ]
    
    headers = {"X-API-Key": API_KEY}
    
    response = client.post("/api/upload/", headers=headers, files=files)
    
    assert response.status_code == 200
    
    data = response.json()
    assert "totalMovies" in data
    assert "avgRating" in data
    assert data["totalMovies"] == 3


# -----------------
# Test rate limiter
# -----------------

def test_rate_limiting():
    headers = {"X-API-Key": API_KEY}

    fake_file = ("files", ("dummy.csv", b"dummy", "text/csv"))
    
    # Exhaust the limit (3 requests per minute)
    for _ in range(3):
        client.post("/api/upload/", headers=headers, files=[fake_file])
        
    response = client.post("/api/upload/", headers=headers, files=[fake_file])
    
    assert response.status_code == 429
    assert "Rate limit exceeded" in response.text

def _function_url_event(source_ip: str, forwarded_for: str) -> dict:
    # Lambda Function URL event, payload format 2.0
    boundary = "testboundary"
    body = (
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="files"; filename="dummy.csv"\r\n'
        "Content-Type: text/csv\r\n\r\ndummy\r\n"
        f"--{boundary}--\r\n"
    ).encode()
    return {
        "version": "2.0",
        "rawPath": "/api/upload",
        "rawQueryString": "",
        "headers": {
            "host": "example.lambda-url.eu-north-1.on.aws",
            "x-api-key": API_KEY,
            "x-forwarded-for": forwarded_for,
            "content-type": f"multipart/form-data; boundary={boundary}",
        },
        "requestContext": {
            "http": {"method": "POST", "path": "/api/upload", "sourceIp": source_ip, "protocol": "HTTP/1.1"},
        },
        "body": base64.b64encode(body).decode(),
        "isBase64Encoded": True,
    }

def test_lambda_rate_limit_ignores_forwarded_for():
    statuses = [handler(_function_url_event("203.0.113.7", f"10.0.0.{i}"), SimpleNamespace())["statusCode"] for i in range(4)]
    assert statuses[3] == 429

def test_lambda_rate_limit_is_per_source_ip():
    for _ in range(4):
        handler(_function_url_event("203.0.113.7", "1.1.1.1"), SimpleNamespace())
    other = handler(_function_url_event("198.51.100.9", "1.1.1.1"), SimpleNamespace())
    assert other["statusCode"] != 429

# -------------
# Test security
# -------------

def test_upload_missing_auth_header():
    # Sending no API key should get a 401 Unauthorized
    response = client.post("/api/upload/")
    assert response.status_code == 401

def test_upload_invalid_api_key():
    # Sending a fake API key should get a 401 Unauthorized
    headers = {"X-API-Key": "FAKE_KEY"}
    response = client.post("/api/upload/", headers=headers)
    assert response.status_code == 401

def test_upload_non_ascii_api_key():
    # A non-ASCII key must be rejected with 401, not crash the comparison with a 500
    headers = {"X-API-Key": "chavé".encode("utf-8")}
    response = client.post("/api/upload/", headers=headers)
    assert response.status_code == 401

def test_api_key_has_no_default(monkeypatch):
    # config.py reads the variable at import time, so reload it without the variable
    with monkeypatch.context() as m:
        m.delenv("API_SECRET_KEY")
        importlib.reload(config)
        api_key = config.API_KEY
    importlib.reload(config)
    assert api_key is None

@pytest.mark.parametrize("unset_key", [None, ""])
def test_upload_rejected_when_api_key_not_configured(monkeypatch, unset_key):
    monkeypatch.setattr(security, "API_KEY", unset_key)
    response = client.post("/api/upload/", headers={"X-API-Key": "dev_secret_123"})
    assert response.status_code == 503
    assert response.json()["detail"] == "API key not configured"

# --- VALIDATION TESTS ---

def test_upload_missing_files():
    # Sending a valid API key, but no files
    headers = {"X-API-Key": API_KEY}
    response = client.post("/api/upload/", headers=headers)
    
    # FastAPI automatically throws a 422 Unprocessable Entity if required files are missing
    assert response.status_code == 422

def test_upload_file_too_large():
    # Generate a fake file exactly 2.5 MB in size
    fake_large_file = io.BytesIO(b"0" * int(2.5 * 1024 * 1024))
    
    files = [
        ("files", ("watched.csv", fake_large_file, "text/csv"))
    ]
    headers = {"X-API-Key": API_KEY}
    
    response = client.post("/api/upload/", headers=headers, files=files)
    
    # Should catch this and throw a 400
    assert response.status_code == 400
    assert "Maximum allowed is 2MB" in response.json()["detail"]

VALID_CSVS = {
    "watched.csv": b"Year\n1999",
    "ratings.csv": b"Rating\n4.5",
    "diary.csv": b"Watched Date\n2024-05-30",
}

def _upload(csvs):
    files = [("files", (name, content, "text/csv")) for name, content in csvs.items()]
    return client.post("/api/upload/", headers={"X-API-Key": API_KEY}, files=files)

@pytest.mark.parametrize("filename, column", [
    ("watched.csv", "Year"),
    ("ratings.csv", "Rating"),
    ("diary.csv", "Watched Date"),
])
def test_upload_missing_column_names_file_and_column(filename, column):
    response = _upload({**VALID_CSVS, filename: b"Name\nHeat"})
    assert response.status_code == 400
    assert response.json()["detail"] == f"Invalid format in {filename}. Missing columns: {column}"

def test_upload_unexpected_error_stays_generic(monkeypatch):
    def crash(df):
        raise RuntimeError("internal detail")

    monkeypatch.setattr("services.etl_letterboxd.process_watched", crash)
    response = _upload(VALID_CSVS)
    assert response.status_code == 500
    assert response.json()["detail"] == "Data processing failed."
