from datetime import timedelta

from django.contrib import admin
from django.db.models import Count, Q, Sum
from django.utils import timezone


def human_size(n: int | None) -> str:
    n = n or 0
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n} B"


class ITAdminSite(admin.AdminSite):
    site_header = "IdeasTracker 管理后台"
    site_title = "IdeasTracker"
    index_title = "概览"
    index_template = "core/admin_index.html"

    def index(self, request, extra_context=None):
        from .models import Account, Blob, FieldValue, InviteCode, SiteConfig

        now = timezone.now()
        accounts = Account.objects.aggregate(
            total=Count("id"),
            active=Count("id", filter=Q(is_active=True)),
            seen_7d=Count("id", filter=Q(last_seen_at__gte=now - timedelta(days=7))),
            storage=Sum("storage_bytes"),
        )
        invites = InviteCode.objects.aggregate(
            unused=Count("id", filter=Q(used_at__isnull=True) & (Q(expires_at__isnull=True) | Q(expires_at__gt=now))),
            used=Count("id", filter=Q(used_at__isnull=False)),
        )
        site = SiteConfig.get()
        stats = [
            ("用户", accounts["total"], f"启用 {accounts['active']}"),
            ("近 7 天活跃", accounts["seen_7d"], "有过同步的用户"),
            ("加密记录", FieldValue.objects.filter(field="created_at").count(), "条目和项目（含回收站）"),
            ("附件", Blob.objects.count(), human_size(accounts["storage"])),
            ("可用注册码", invites["unused"], f"已使用 {invites['used']}"),
        ]
        ctx = {
            "it_stats": stats,
            "it_site": site,
            **(extra_context or {}),
        }
        return super().index(request, ctx)
