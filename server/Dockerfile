FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 \
    DJANGO_SETTINGS_MODULE=ideastracker.settings
WORKDIR /srv

COPY requirements.txt .
RUN pip install -r requirements.txt

COPY manage.py ./
COPY ideastracker ./ideastracker
COPY core ./core
# Flutter web build (optional): buildenv/build.ps1 web puts it here.
COPY webapp ./webapp
COPY docker-entrypoint.sh /usr/local/bin/
RUN sed -i 's/\r$//' /usr/local/bin/docker-entrypoint.sh && chmod +x /usr/local/bin/docker-entrypoint.sh \
 && IT_SECRET_KEY="$(python -c 'import secrets; print(secrets.token_urlsafe(48))')" python manage.py collectstatic --noinput \
 && useradd --system --uid 10001 ideas && mkdir -p /data && chown ideas /data
USER ideas

ENV IT_DATA_DIR=/data IT_WEB_DIR=/srv/webapp
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD python -c "import urllib.request; r=urllib.request.Request('http://127.0.0.1:8000/api/v1/health', headers={'X-Forwarded-Proto':'https'}); urllib.request.urlopen(r)" || exit 1

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["gunicorn", "ideastracker.wsgi", "--bind", "0.0.0.0:8000", "--workers", "3", "--timeout", "120", "--forwarded-allow-ips", "*"]
