FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN groupadd -r appuser && useradd -r -g appuser -s /sbin/nologin appuser

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py .
# Layer 1: the payment scripts are baked into the image, owned by root and read-only.
COPY pay/ /app/pay/
# Layer 2: the trusted SHA-384 manifest is computed at build time (root-owned, read-only).
RUN python3 -c "import base64,hashlib,json,pathlib; d=pathlib.Path('/app/pay'); print(json.dumps({p.name: base64.b64encode(hashlib.sha384(p.read_bytes()).digest()).decode() for p in sorted(d.iterdir()) if p.is_file()}))" > /app/pay.manifest.json \
 && chown -R root:root /app \
 && chmod 0555 /app /app/pay \
 && chmod 0444 /app/pay/* /app/pay.manifest.json /app/main.py
# Shop notices are the only files the app may write (separate directory and volume).
COPY assets/content/ /srv/content/
RUN chown -R appuser:appuser /srv/content

USER appuser
EXPOSE 8000
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
