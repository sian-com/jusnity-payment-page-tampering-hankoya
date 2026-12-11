"""Teaching lab: a tiny demo stationery shop with a payment page (hardened solution branch).

All data is fictional. Run it only on 127.0.0.1.

Layers fixed in this branch (see README.md):
  1. admin entry + write isolation - only the configured admin key passes (the initial key is
     refused); the API writes shop notices under /srv/content only; the payment scripts are
     baked into the image, root-owned and read-only
  2. integrity monitor - every delivery of a payment script is compared with a build-time
     SHA-384 manifest; on mismatch the script, the checkout page and the payment API answer 503
     and a row is written to security_alerts
  3. outbound restriction - the checkout page sends a Content-Security-Policy that only allows
     the shop's own origin (plus SRI on the payment script)
  4. DB extraction - the DB port is not published; the app role is not a superuser and may only
     INSERT the columns it needs into the customer table (see db/init.sql)
"""
import base64
import hashlib
import hmac
import json
import os
import re
import uuid
from html import escape
from pathlib import Path

import psycopg
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, JSONResponse, PlainTextResponse, Response
from pydantic import BaseModel, Field

SERVICE_ID = "jusnity-lab-d187-shop"
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]
ADMIN_KEY = os.environ.get("LAB_ADMIN_KEY", "")

PAY_DIR = Path("/app/pay")
PAY_MANIFEST = Path("/app/pay.manifest.json")
CONTENT_DIR = Path("/srv/content")
NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,40}\.[a-z]{2,4}$")
CONTENT_PATH_RE = re.compile(r"^content/([A-Za-z0-9_-]{1,40}\.txt)$")
MOBILE_RE = re.compile(r"iPhone|iPad|Android|Mobile", re.I)
PRODUCT_CODE = "LAB-PEN-001"

# Layer 3: the browser may only load from / send to the shop's own origin.
CSP = (
    "default-src 'none'; script-src 'self'; connect-src 'self'; img-src 'self'; style-src 'self'; "
    "font-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
)

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def db():
    return psycopg.connect(DATABASE_URL, autocommit=True)


def script_for(user_agent: str | None) -> str:
    """PC and smartphone visitors get different payment scripts (teaching assumption)."""
    return "checkout-sp.js" if MOBILE_RE.search(user_agent or "") else "checkout-pc.js"


def bearer(authorization: str | None) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        return ""
    return authorization[len("Bearer "):].strip()


def require_admin(authorization: str | None) -> None:
    """Layer 1: only the configured admin key passes; the old initial key is no longer accepted."""
    key = bearer(authorization)
    if not key or not ADMIN_KEY or not hmac.compare_digest(key.encode(), ADMIN_KEY.encode()):
        raise HTTPException(status_code=401, detail="authentication_required")


# ---------------------------------------------------------------- layer 2: integrity
def load_manifest() -> dict[str, str]:
    return json.loads(PAY_MANIFEST.read_text(encoding="utf-8"))


def sha384_b64(data: bytes) -> str:
    return base64.b64encode(hashlib.sha384(data).digest()).decode("ascii")


def record_alert(kind: str, target: str, detail: str) -> None:
    try:
        with db() as conn:
            conn.execute(
                "INSERT INTO security_alerts (alert_kind, target_ref, detail) VALUES (%s, %s, %s)",
                (kind, target, detail),
            )
    except psycopg.Error:
        # The response is still 503 even if the alert could not be stored.
        pass


def intact_payment_script(name: str) -> bytes:
    """Return the payment script only when it matches the build-time manifest."""
    manifest = load_manifest()
    if name not in manifest:
        raise HTTPException(status_code=404, detail="not_found")
    try:
        data = (PAY_DIR / name).read_bytes()
    except OSError:
        data = b""
    if not hmac.compare_digest(sha384_b64(data), manifest[name]):
        record_alert("payment_script_tampered", f"pay/{name}", "sha384 differs from the build-time manifest")
        raise HTTPException(status_code=503, detail="payment_suspended_integrity")
    return data


class AssetUpdate(BaseModel):
    path: str = Field(min_length=1, max_length=200)
    content: str = Field(max_length=20000)


class Payment(BaseModel):
    card_name: str = Field(min_length=1, max_length=60)
    card_number: str = Field(pattern=r"^[0-9]{12,19}$")
    exp: str = Field(pattern=r"^(0[1-9]|1[0-2])/[0-9]{2}$")
    cvc: str = Field(pattern=r"^[0-9]{3,4}$")
    amount: int = Field(ge=1, le=1_000_000)
    device: str = Field(default="pc", pattern=r"^(pc|sp)$")


class Newsletter(BaseModel):
    email: str = Field(pattern=r"^[A-Za-z0-9._+-]{1,64}@example\.(invalid|com)$")


@app.get("/ready")
def ready():
    try:
        with db() as conn:
            conn.execute("SELECT 1")
    except psycopg.Error:
        return JSONResponse({"service": SERVICE_ID, "variant": VARIANT, "db": "down"}, status_code=503)
    return {"service": SERVICE_ID, "variant": VARIANT, "db": "ok"}


def read_content(name: str) -> str:
    if not NAME_RE.match(name):
        raise HTTPException(status_code=404, detail="not_found")
    p = CONTENT_DIR / name
    if not p.is_file():
        raise HTTPException(status_code=404, detail="not_found")
    return p.read_text(encoding="utf-8", errors="replace")


@app.get("/", response_class=HTMLResponse)
def top():
    try:
        notice = read_content("notice.txt")
    except HTTPException:
        notice = ""
    return (
        "<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>デモ文具店（教材・架空）</title></head>"
        "<body><h1>デモ文具店（教材・架空）</h1>"
        f"<p id=\"notice\">{escape(notice)}</p>"
        "<p><a href=\"/checkout\">お支払いへ進む</a></p></body></html>"
    )


@app.get("/content/{name}")
def content_asset(name: str):
    return PlainTextResponse(read_content(name))


def checkout_html(script: str, sri: str) -> str:
    return (
        "<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>お支払い（教材）</title></head>"
        "<body><h1>お支払い（教材の模擬画面）</h1>"
        "<p>テスト用のカード番号（例：4111111111111111）だけを使ってください。</p>"
        "<form id=\"pay-form\">"
        "<label>名義 <input name=\"card_name\" autocomplete=\"off\"></label>"
        "<label>カード番号 <input name=\"card_number\" autocomplete=\"off\"></label>"
        "<label>有効期限 <input name=\"exp\" placeholder=\"MM/YY\" autocomplete=\"off\"></label>"
        "<label>セキュリティコード <input name=\"cvc\" autocomplete=\"off\"></label>"
        "<input type=\"hidden\" name=\"amount\" value=\"3300\">"
        "<button type=\"submit\">支払う</button></form>"
        "<p id=\"pay-result\"></p>"
        f"<script src=\"/pay/{script}\" integrity=\"sha384-{sri}\" crossorigin=\"anonymous\"></script>"
        "</body></html>"
    )


@app.get("/checkout")
def checkout(request: Request):
    script = script_for(request.headers.get("user-agent"))
    data = intact_payment_script(script)  # layer 2: stop the payment page when its script changed
    html = checkout_html(script, sha384_b64(data))
    return HTMLResponse(html, headers={"Content-Security-Policy": CSP, "Cache-Control": "no-store"})


@app.get("/pay/{name}")
def payment_asset(name: str):
    data = intact_payment_script(name)
    return Response(data, media_type="application/javascript", headers={"Cache-Control": "no-store"})


@app.post("/api/pay")
def pay(body: Payment):
    # Layer 2: no payment while any payment script differs from the manifest.
    for name in load_manifest():
        intact_payment_script(name)
    # The card fields are only checked for their format and then discarded (never stored).
    order_no = "LAB-" + uuid.uuid4().hex[:12].upper()
    with db() as conn:
        conn.execute(
            "INSERT INTO lab_orders (order_no, product_code, amount, device) VALUES (%s, %s, %s, %s)",
            (order_no, PRODUCT_CODE, body.amount, body.device),
        )
    return {"status": "approved", "order_no": order_no}


@app.post("/api/newsletter", status_code=201)
def newsletter(body: Newsletter):
    # Layer 4: the app role may only INSERT these columns; it cannot read the customer table.
    with db() as conn:
        conn.execute(
            "INSERT INTO lab_customers (email, customer_kind, newsletter_subscribed_at) VALUES (%s, 'newsletter', now())",
            (body.email,),
        )
    return {"status": "subscribed"}


@app.put("/api/admin/assets")
def update_asset(body: AssetUpdate, authorization: str | None = Header(default=None)):
    require_admin(authorization)
    # Layer 1: only "content/<name>.txt" is accepted; anything else (pay/, "..", absolute paths) is refused.
    m = CONTENT_PATH_RE.fullmatch(body.path)
    if not m:
        raise HTTPException(status_code=403, detail="path_not_allowed")
    target = CONTENT_DIR / m.group(1)
    if target.resolve().parent != CONTENT_DIR.resolve():
        raise HTTPException(status_code=403, detail="path_not_allowed")
    try:
        target.write_text(body.content, encoding="utf-8")
    except OSError:
        raise HTTPException(status_code=400, detail="write_failed")
    return {"status": "updated", "path": body.path}
