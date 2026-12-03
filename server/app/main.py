import logging
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone

from fastapi import FastAPI
from sqlalchemy import delete
from sqlalchemy.orm import Session

from .config import get_settings
from .db import get_engine, init_engine
from .models import ChangeLog, RefreshToken
from .routers import auth, blobs, sync

log = logging.getLogger("ideas_tracker")


def prune(engine) -> None:
    """Drop changelog entries past retention and expired refresh tokens."""
    s = get_settings()
    now = datetime.now(timezone.utc)
    with Session(engine) as db:
        db.execute(
            delete(ChangeLog).where(
                ChangeLog.created_at < now - timedelta(days=s.changelog_retention_days)
            )
        )
        db.execute(delete(RefreshToken).where(RefreshToken.expires_at < now))
        db.commit()


@asynccontextmanager
async def lifespan(_: FastAPI):
    settings = get_settings()
    if "dev-insecure" in settings.secret_key:
        log.warning("IT_SECRET_KEY is the insecure default - set it in production!")
    init_engine()
    prune(get_engine())
    yield


app = FastAPI(title="IdeasTracker Sync Server", version="1.0.0", lifespan=lifespan)
app.include_router(auth.router)
app.include_router(sync.router)
app.include_router(blobs.router)


@app.get("/api/v1/health")
def health() -> dict:
    return {"status": "ok"}
