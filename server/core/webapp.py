"""Serves the Flutter web build (settings.WEB_DIR) at the site root.

Controlled by SiteConfig.web_enabled. Unknown paths fall back to index.html
(client-side routing); API and admin URLs are matched before this view.
"""

import mimetypes
from pathlib import Path

from django.conf import settings
from django.http import FileResponse, Http404, HttpResponse
from django.shortcuts import render

from .models import SiteConfig

mimetypes.add_type("application/wasm", ".wasm")
mimetypes.add_type("text/javascript", ".mjs")

# Files whose names do not change between builds must be revalidated.
_NO_CACHE = {"index.html", "flutter_bootstrap.js", "flutter_service_worker.js", "version.json", "manifest.json"}


def _isolation_headers(resp: HttpResponse) -> HttpResponse:
    # Lets the Wasm build use SharedArrayBuffer (multi-threaded renderer).
    resp["Cross-Origin-Opener-Policy"] = "same-origin"
    resp["Cross-Origin-Embedder-Policy"] = "credentialless"
    return resp


def serve(request, path: str = ""):
    if path.startswith(("api/", "admin/", "static/")):
        raise Http404
    if not SiteConfig.get().web_enabled:
        return render(request, "core/web_disabled.html", {"reason": "disabled"}, status=404)

    root: Path = settings.WEB_DIR.resolve()
    index = root / "index.html"
    if not index.exists():
        return render(request, "core/web_disabled.html", {"reason": "missing"}, status=503)

    target = (root / path).resolve() if path else index
    if root not in target.parents and target != root:
        raise Http404
    if target.is_dir():
        target = target / "index.html"
    if not target.is_file():
        if "." in Path(path).name:  # a missing asset, not a route
            raise Http404
        target = index

    ctype, _ = mimetypes.guess_type(target.name)
    resp = FileResponse(open(target, "rb"), content_type=ctype or "application/octet-stream")
    if target.name in _NO_CACHE:
        resp["Cache-Control"] = "no-cache"
    else:
        resp["Cache-Control"] = "public, max-age=3600"
    return _isolation_headers(resp)
