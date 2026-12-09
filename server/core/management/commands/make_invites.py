from datetime import timedelta

from django.core.management.base import BaseCommand
from django.utils import timezone

from core.models import InviteCode


class Command(BaseCommand):
    help = "Generate single-use registration codes."

    def add_arguments(self, parser):
        parser.add_argument("count", type=int, nargs="?", default=1)
        parser.add_argument("--note", default="")
        parser.add_argument("--days", type=int, default=None, help="valid for N days (default: no expiry)")

    def handle(self, *args, count, note, days, **opts):
        expires = timezone.now() + timedelta(days=days) if days else None
        for _ in range(count):
            self.stdout.write(InviteCode.objects.create(note=note, expires_at=expires).code)
