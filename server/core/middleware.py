class SecurityHeadersMiddleware:
    """Adds restrictive browser policies and prevents API data from being cached."""

    _web_csp = "; ".join(
        (
            "default-src 'self'",
            "base-uri 'self'",
            "object-src 'none'",
            "frame-ancestors 'none'",
            "form-action 'self'",
            "script-src 'self' 'wasm-unsafe-eval'",
            "style-src 'self' 'unsafe-inline'",
            "img-src 'self' data: blob:",
            "font-src 'self' data:",
            "connect-src 'self'",
            "worker-src 'self' blob:",
            "manifest-src 'self'",
        )
    )

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        response = self.get_response(request)
        for header, value in (
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "strict-origin-when-cross-origin"),
            ("Permissions-Policy", "camera=(), microphone=(), geolocation=()"),
        ):
            if header not in response:
                response[header] = value

        if request.path.startswith("/api/v1/"):
            response["Cache-Control"] = "no-store"
        elif not request.path.startswith(("/admin/", "/static/")):
            if "Content-Security-Policy" not in response:
                response["Content-Security-Policy"] = self._web_csp

        return response
