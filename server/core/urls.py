from django.urls import path

from . import api_auth, api_blobs, api_sync
from .errors import api


@api(("GET",))
def health(request):
    return {"status": "ok"}


urlpatterns = [
    path("health", health),
    path("config", api_auth.config),
    path("auth/register", api_auth.register),
    path("auth/prelogin", api_auth.prelogin),
    path("auth/login", api_auth.login),
    path("auth/refresh", api_auth.refresh),
    path("auth/logout", api_auth.logout),
    path("auth/change-password", api_auth.change_password),
    path("auth/recovery-key", api_auth.recovery_key),
    path("auth/recovery-material", api_auth.recovery_material),
    path("auth/recover", api_auth.recover),
    path("auth/delete-account", api_auth.delete_account),
    path("sync/state", api_sync.state),
    path("sync/push", api_sync.push),
    path("sync/changes", api_sync.changes),
    path("sync/records/<str:record_id>/history", api_sync.history),
    path("blobs/<str:blob_id>", api_blobs.blob),
]
