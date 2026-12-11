FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN groupadd -r appuser && useradd -r -g appuser -s /sbin/nologin appuser

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py .
# Layer 1 (vulnerable): the payment scripts (pay/) and the shop notices (content/) share one
# directory, and the app user owns all of it (it is also mounted as a writable volume).
COPY pay/ /srv/assets/pay/
COPY assets/content/ /srv/assets/content/
RUN chown -R appuser:appuser /app /srv/assets

USER appuser
EXPOSE 8000
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
