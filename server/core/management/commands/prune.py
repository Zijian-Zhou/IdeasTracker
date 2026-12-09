from datetime import timedelta

from django.conf import settings
from django.core.management.base import BaseCommand
from django.utils import timezone

from core.models import ChangeLog, RefreshToken


class Command(BaseCommand):
    help = "Drop changelog entries past retention and expired refresh tokens."

    def handle(self, *args, **opts):
        now = timezone.now()
        days = settings.IT["CHANGELOG_RETENTION_DAYS"]
        n1, _ = ChangeLog.objects.filter(created_at__lt=now - timedelta(days=days)).delete()
        n2, _ = RefreshToken.objects.filter(expires_at__lt=now).delete()
        self.stdout.write(f"pruned {n1} changelog entries, {n2} refresh tokens")
