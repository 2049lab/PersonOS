ARG PYTHON_IMAGE=python:3.12-slim-bookworm
FROM ${PYTHON_IMAGE}
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PERSONOS_RELAY_DIR=/var/lib/personos
WORKDIR /srv
COPY requirements.txt /srv/requirements.txt
RUN python -m pip install --no-cache-dir --disable-pip-version-check -r /srv/requirements.txt && \
    mkdir -p /var/lib/personos && chown 10001:10001 /var/lib/personos && chmod 700 /var/lib/personos
COPY __init__.py app.py store.py push.py /srv/Relay/
USER 10001:10001
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=4s CMD python -c "from urllib.request import urlopen; urlopen('http://127.0.0.1:8787/livez',timeout=2)"
CMD ["python","-m","uvicorn","Relay.app:app","--host","0.0.0.0","--port","8787","--no-access-log","--no-proxy-headers"]
