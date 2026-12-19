import os

os.environ.setdefault("IT_DEBUG", "1")
os.environ.setdefault("IT_SECRET_KEY", "test-only-secret-key-for-ideastracker")

from .settings import *  # noqa: F403
