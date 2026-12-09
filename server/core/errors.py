import functools
import json

from django.http import HttpResponse, JsonResponse
from django.http.response import HttpResponseBase
from django.views.decorators.csrf import csrf_exempt


class ApiError(Exception):
    def __init__(self, status: int, detail: str) -> None:
        super().__init__(detail)
        self.status = status
        self.detail = detail


def api(methods: tuple[str, ...]):
    """JSON API view: method check, ApiError -> {"detail": ...}, dict -> JSON, None -> 204."""

    def deco(fn):
        @csrf_exempt
        @functools.wraps(fn)
        def wrapper(request, *args, **kwargs):
            if request.method not in methods:
                return JsonResponse({"detail": "method not allowed"}, status=405)
            try:
                result = fn(request, *args, **kwargs)
            except ApiError as e:
                return JsonResponse({"detail": e.detail}, status=e.status)
            if result is None:
                return HttpResponse(status=204)
            if isinstance(result, HttpResponseBase):
                return result
            if isinstance(result, tuple):
                body, status = result
                return JsonResponse(body, status=status)
            return JsonResponse(result)

        return wrapper

    return deco


def json_body(request) -> dict:
    try:
        data = json.loads(request.body or b"{}")
    except (ValueError, UnicodeDecodeError) as exc:
        raise ApiError(400, "invalid JSON") from exc
    if not isinstance(data, dict):
        raise ApiError(400, "invalid JSON")
    return data
