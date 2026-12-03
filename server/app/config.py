from functools import lru_cache
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_prefix="IT_", extra="ignore")

    # e.g. sqlite:///./data/app.db  or  postgresql+psycopg://user:pass@db:5432/ideas
    database_url: str = "sqlite:///./data/app.db"
    data_dir: Path = Path("./data")

    # MUST be overridden in production (at least 32 random bytes).
    secret_key: str = "dev-insecure-change-me-dev-insecure-change-me"

    access_token_ttl_seconds: int = 15 * 60
    refresh_token_ttl_days: int = 60

    allow_registration: bool = True

    max_value_bytes: int = 1 * 1024 * 1024          # one encrypted field value
    max_push_changes: int = 1000                     # changes per push request
    max_blob_bytes: int = 50 * 1024 * 1024           # one encrypted attachment
    max_user_storage_bytes: int = 2 * 1024 * 1024 * 1024

    # Allowed client clock skew for HLC timestamps (ms). Changes stamped further
    # in the future are rejected so one bad clock cannot win every conflict forever.
    max_clock_skew_ms: int = 60 * 60 * 1000

    changelog_retention_days: int = 180

    login_max_failures: int = 10
    login_window_seconds: int = 15 * 60


@lru_cache
def get_settings() -> Settings:
    return Settings()
