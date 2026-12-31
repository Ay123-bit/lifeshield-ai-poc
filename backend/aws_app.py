"""Single-container entry point for the AWS PoC."""
import threading
import time
from collections import OrderedDict

from fastapi.responses import JSONResponse
from backend.main import app

_requests = OrderedDict()
_lock = threading.Lock()


@app.middleware("http")
async def protect_public_endpoint(request, call_next):
    if request.url.path == "/api/ask" or request.url.path == "/api/extract":
        # ALB appends the client address to X-Forwarded-For.
        client = request.headers.get("x-forwarded-for", "").split(",")[-1].strip()
        client = client or (request.client.host if request.client else "unknown")
        now = time.monotonic()
        with _lock:
            times = _requests.pop(client, [])
            times = [t for t in times if now - t < 60]
            allowed = len(times) < 10
            if allowed:
                times.append(now)
            _requests[client] = times
            while len(_requests) > 10000:
                _requests.popitem(last=False)
        if not allowed:
            return JSONResponse({"detail": "Too many requests"}, status_code=429,
                                headers={"Retry-After": "60"})
    response = await call_next(request)
    response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
    response.headers["Permissions-Policy"] = "camera=(), microphone=(), geolocation=()"
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; base-uri 'self'; frame-ancestors 'none'; object-src 'none'; "
        "script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; "
        "font-src 'self' https://fonts.gstatic.com; img-src 'self' data:; connect-src 'self'"
    )
    return response
