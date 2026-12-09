import os

from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand


class Command(BaseCommand):
    help = "Create the admin-site superuser from IT_ADMIN_USERNAME / IT_ADMIN_PASSWORD if it does not exist."

    def handle(self, *args, **opts):
        username = os.environ.get("IT_ADMIN_USERNAME", "").strip()
        password = os.environ.get("IT_ADMIN_PASSWORD", "")
        if not username or not password:
            self.stdout.write("IT_ADMIN_USERNAME / IT_ADMIN_PASSWORD not set; skipping.")
            return
        User = get_user_model()
        if User.objects.filter(username=username).exists():
            self.stdout.write(f"Admin user '{username}' already exists.")
            return
        User.objects.create_superuser(username=username, password=password, email="")
        self.stdout.write(self.style.SUCCESS(f"Created admin user '{username}'."))
