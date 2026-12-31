"""Serve the LifeShield Vue bundle and proxy its API to the existing Azure app."""
import base64
import json
import mimetypes
import os
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import unquote
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parent
DIST = ROOT / "dist"
AZURE_ORIGIN = os.environ["AZURE_ORIGIN"].rstrip("/")
SECURITY_HEADERS = {
    "strict-transport-security": "max-age=31536000; includeSubDomains",
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "referrer-policy": "strict-origin-when-cross-origin",
    "permissions-policy": "camera=(), microphone=(), geolocation=()",
    "content-security-policy": (
        "default-src 'self'; base-uri 'self'; frame-ancestors 'none'; object-src 'none'; "
        "script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; "
        "font-src 'self' https://fonts.gstatic.com; img-src 'self' data:; connect-src 'self'"
    ),
}


def _response(status, body, content_type="application/json", extra_headers=None, encoded=False):
    headers = {"content-type": content_type, **SECURITY_HEADERS}
    if extra_headers:
        headers.update(extra_headers)
    if isinstance(body, bytes):
        body = base64.b64encode(body).decode("ascii") if encoded else body.decode("utf-8", "replace")
    return {"statusCode": status, "headers": headers, "body": body, "isBase64Encoded": encoded}


def _proxy_api(event, path, query):
    http = event.get("requestContext", {}).get("http", {})
    method = http.get("method", "GET").upper()
    body_text = event.get("body") or ""
    body = base64.b64decode(body_text) if event.get("isBase64Encoded") else body_text.encode("utf-8")
    if len(body) > 5_500_000:
        return _response(413, json.dumps({"detail": "Request too large for this PoC endpoint."}))

    input_headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    headers = {}
    for name in ("accept", "content-type", "authorization", "range"):
        if name in input_headers:
            headers[name] = input_headers[name]
    source_ip = http.get("sourceIp")
    if source_ip:
        headers["x-forwarded-for"] = source_ip
    headers["x-forwarded-proto"] = "https"

    url = AZURE_ORIGIN + path + ("?" + query if query else "")
    request = Request(url, data=body if method not in ("GET", "HEAD") else None, headers=headers, method=method)
    try:
        with urlopen(request, timeout=115) as upstream:
            response_body = upstream.read()
            response_headers = {
                "content-type": upstream.headers.get("content-type", "application/octet-stream"),
            }
            for name in ("retry-after", "cache-control"):
                value = upstream.headers.get(name)
                if value:
                    response_headers[name] = value
            content_type = response_headers["content-type"]
            encoded = not (content_type.startswith("text/") or "json" in content_type or "xml" in content_type)
            return _response(upstream.status, response_body, content_type, response_headers, encoded)
    except HTTPError as error:
        response_body = error.read()
        content_type = error.headers.get("content-type", "application/json")
        encoded = not (content_type.startswith("text/") or "json" in content_type or "xml" in content_type)
        return _response(error.code, response_body, content_type, {"retry-after": error.headers.get("retry-after", "")}, encoded)
    except (URLError, TimeoutError, OSError):
        return _response(502, json.dumps({"detail": "The Azure AI service is temporarily unavailable."}))


def handler(event, context):
    raw_path = event.get("rawPath") or event.get("path") or "/"
    path = unquote(raw_path)
    query = event.get("rawQueryString") or ""
    if path.startswith("/api/"):
        return _proxy_api(event, path, query)

    requested = "index.html" if path == "/" else path.lstrip("/")
    candidate = (DIST / requested).resolve()
    if not candidate.is_relative_to(DIST.resolve()) or not candidate.is_file():
        candidate = DIST / "index.html"
    try:
        content = candidate.read_bytes()
    except OSError:
        return _response(404, json.dumps({"detail": "Not found"}))
    content_type = mimetypes.guess_type(candidate.name)[0] or "application/octet-stream"
    if content_type.startswith("text/") or content_type in ("application/javascript", "application/json", "image/svg+xml"):
        content_type += "; charset=utf-8"
    cache_control = "no-cache, no-store, must-revalidate" if candidate.name == "index.html" else "public, max-age=31536000, immutable"
    return _response(200, content, content_type, {"cache-control": cache_control}, encoded=not content_type.startswith("text/"))
