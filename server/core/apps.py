from django.apps import AppConfig
from django.contrib.admin.apps import AdminConfig


class CoreConfig(AppConfig):
    name = "core"
    verbose_name = "IdeasTracker"


class ITAdminConfig(AdminConfig):
    default_site = "core.admin_site.ITAdminSite"
