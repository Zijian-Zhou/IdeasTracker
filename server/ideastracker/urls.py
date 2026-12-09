from django.contrib import admin
from django.urls import include, path, re_path

from core import webapp

admin.site.site_header = "IdeasTracker 管理后台"
admin.site.site_title = "IdeasTracker"
admin.site.index_title = "概览"

urlpatterns = [
    path("admin/", admin.site.urls),
    path("api/v1/", include("core.urls")),
    # Everything else is the Flutter web app (when enabled in the admin).
    re_path(r"^(?P<path>.*)$", webapp.serve),
]
