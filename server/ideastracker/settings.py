"""Django settings. Everything deployment-specific comes from IT_* environment variables."""

import os
from pathlib import Path

import dj_database_url
from django.core.exceptions import ImproperlyConfigured

BASE_DIR = Path(__file__).resolve().parent.parent


def env(name: str, default: str = "") -> str:
    return os.environ.get(f"IT_{name}", default)


def env_bool(name: str, default: bool) -> bool:
    v = os.environ.get(f"IT_{name}")
    return default if v is None else v.strip().lower() in {"1", "true", "yes", "on"}


def env_int(name: str, default: int) -> int:
    v = os.environ.get(f"IT_{name}")
    return default if not v else int(v)


DEBUG = env_bool("DEBUG", False)
SECRET_KEY = env("SECRET_KEY")
if not SECRET_KEY:
    if not DEBUG:
        raise ImproperlyConfigured("IT_SECRET_KEY must be set outside DEBUG mode")
    SECRET_KEY = "local-development-only-not-for-production"
if not DEBUG and len(SECRET_KEY.encode()) < 32:
    raise ImproperlyConfigured("IT_SECRET_KEY must contain at least 32 bytes")

ALLOWED_HOSTS = [h.strip() for h in env("ALLOWED_HOSTS", "localhost,127.0.0.1,testserver").split(",") if h.strip()]
if not DEBUG and "*" in ALLOWED_HOSTS:
    raise ImproperlyConfigured("IT_ALLOWED_HOSTS must not contain '*' outside DEBUG mode")
CSRF_TRUSTED_ORIGINS = [o.strip() for o in env("CSRF_TRUSTED_ORIGINS", "").split(",") if o.strip()]
# Behind Caddy / another TLS-terminating proxy.
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
USE_X_FORWARDED_HOST = False
SESSION_COOKIE_SECURE = env_bool("SECURE_COOKIES", not DEBUG)
CSRF_COOKIE_SECURE = env_bool("SECURE_COOKIES", not DEBUG)
SECURE_SSL_REDIRECT = env_bool("SECURE_SSL_REDIRECT", not DEBUG)
SECURE_HSTS_SECONDS = env_int("HSTS_SECONDS", 31_536_000 if not DEBUG else 0)
SECURE_HSTS_INCLUDE_SUBDOMAINS = env_bool("HSTS_INCLUDE_SUBDOMAINS", False)
SECURE_CONTENT_TYPE_NOSNIFF = True
SECURE_REFERRER_POLICY = "strict-origin-when-cross-origin"

DATA_DIR = Path(env("DATA_DIR", str(BASE_DIR / "data")))
DATA_DIR.mkdir(parents=True, exist_ok=True)
# Flutter web build (index.html, main.dart.wasm, ...). Served at / when the web app is enabled.
WEB_DIR = Path(env("WEB_DIR", str(BASE_DIR / "webapp")))

INSTALLED_APPS = [
    "core.apps.ITAdminConfig",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "core.apps.CoreConfig",
]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "core.middleware.SecurityHeadersMiddleware",
    "whitenoise.middleware.WhiteNoiseMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.locale.LocaleMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

ROOT_URLCONF = "ideastracker.urls"
WSGI_APPLICATION = "ideastracker.wsgi.application"

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
            ],
        },
    },
]

# sqlite:///path/app.db  or  postgresql://user:pass@db:5432/ideas
_db_url = env("DATABASE_URL", f"sqlite:///{(DATA_DIR / 'app.db').as_posix()}")
_db_url = _db_url.replace("postgresql+psycopg://", "postgresql://")  # old FastAPI-style URLs
DATABASES = {"default": dj_database_url.parse(_db_url, conn_max_age=60)}
if DATABASES["default"]["ENGINE"].endswith("sqlite3"):
    DATABASES["default"]["OPTIONS"] = {
        "init_command": "PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;",
        "transaction_mode": "IMMEDIATE",
    }
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation.MinimumLengthValidator"},
    {"NAME": "django.contrib.auth.password_validation.CommonPasswordValidator"},
]

LANGUAGE_CODE = "zh-hans"
TIME_ZONE = env("TIME_ZONE", "Asia/Shanghai")
USE_I18N = True
USE_TZ = True

STATIC_URL = "/static/"
STATIC_ROOT = BASE_DIR / "staticfiles"
STORAGES = {
    "default": {"BACKEND": "django.core.files.storage.FileSystemStorage"},
    "staticfiles": {"BACKEND": "whitenoise.storage.CompressedStaticFilesStorage"},
}

# Encrypted push batches can be large; blob uploads are streamed separately.
DATA_UPLOAD_MAX_MEMORY_SIZE = 64 * 1024 * 1024

CACHES = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "handlers": {"console": {"class": "logging.StreamHandler"}},
    "root": {"handlers": ["console"], "level": "INFO"},
}

# ------------------------------------------------------------ IdeasTracker
IT = {
    "ACCESS_TOKEN_TTL_SECONDS": env_int("ACCESS_TOKEN_TTL_SECONDS", 15 * 60),
    "REFRESH_TOKEN_TTL_DAYS": env_int("REFRESH_TOKEN_TTL_DAYS", 60),
    "MAX_VALUE_BYTES": env_int("MAX_VALUE_BYTES", 1 * 1024 * 1024),
    "MAX_PUSH_CHANGES": env_int("MAX_PUSH_CHANGES", 1000),
    "MAX_BLOB_BYTES": env_int("MAX_BLOB_BYTES", 50 * 1024 * 1024),
    "MAX_USER_STORAGE_BYTES": env_int("MAX_USER_STORAGE_BYTES", 2 * 1024 * 1024 * 1024),
    # Changes stamped further in the future are rejected so one bad clock
    # cannot win every conflict forever.
    "MAX_CLOCK_SKEW_MS": env_int("MAX_CLOCK_SKEW_MS", 60 * 60 * 1000),
    "CHANGELOG_RETENTION_DAYS": env_int("CHANGELOG_RETENTION_DAYS", 180),
    "LOGIN_MAX_FAILURES": env_int("LOGIN_MAX_FAILURES", 10),
    "LOGIN_WINDOW_SECONDS": env_int("LOGIN_WINDOW_SECONDS", 15 * 60),
}
