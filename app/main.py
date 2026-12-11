"""Teaching lab: a tiny demo stationery shop with a payment page (vulnerable main branch).

All data is fictional. Run it only on 127.0.0.1.

Intentional weaknesses of this branch (see README.md):
  1. The asset update API still accepts the initial admin key, joins the requested path as it is,
     and the payment scripts live in the same app-writable place as the shop notices.
  2. Payment scripts are served exactly as they are on disk: no integrity check, nothing recorded.
  3. The checkout page has no Content-Security-Policy, so a rewritten script may send the typed
     values to any outside host.
  4. The app connects to the database as a superuser, and the DB port is published to the host.
"""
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
VARIANT = "vulnerable-main"
DATABASE_URL = os.environ["DATABASE_URL"]
ADMIN_KEY = os.environ.get("LAB_ADMIN_KEY", "")
# Layer 1 (vulnerable): the initial admin key from the build notes. The key was "rotated"
# through LAB_ADMIN_KEY, but this one is still accepted.
INITIAL_ADMIN_KEY = "lab-initial-admin-key-0000"

ASSET_ROOT = Path("/srv/assets")
PAY_DIR = ASSET_ROOT / "pay"
CONTENT_DIR = ASSET_ROOT / "content"
NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,40}\.[a-z]{2,4}$")
MOBILE_RE = re.compile(r"iPhone|iPad|Android|Mobile", re.I)
PRODUCT_CODE = "LAB-PEN-001"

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
    key = bearer(authorization)
    if not key:
        raise HTTPException(status_code=401, detail="authentication_required")
    # Layer 1 (vulnerable): the old initial key is accepted together with the current one.
    if key in (ADMIN_KEY, INITIAL_ADMIN_KEY):
        return
    raise HTTPException(status_code=401, detail="authentication_required")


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
            n = conn.execute("SELECT count(*) FROM lab_customers").fetchone()[0]
    except psycopg.Error:
        return JSONResponse({"service": SERVICE_ID, "variant": VARIANT, "db": "down"}, status_code=503)
    return {"service": SERVICE_ID, "variant": VARIANT, "db": "ok", "customers_seeded": n}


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


def checkout_html(script: str) -> str:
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
        f"<script src=\"/pay/{script}\"></script>"
        "</body></html>"
    )


@app.get("/checkout")
def checkout(request: Request):
    # Layer 3 (vulnerable): no Content-Security-Policy is sent with the payment page.
    script = script_for(request.headers.get("user-agent"))
    return HTMLResponse(checkout_html(script), headers={"Cache-Control": "no-store"})


@app.get("/pay/{name}")
def payment_asset(name: str):
    # Layer 2 (vulnerable): whatever is on disk is served; nothing is compared or recorded.
    if not NAME_RE.match(name) or not name.endswith(".js"):
        raise HTTPException(status_code=404, detail="not_found")
    p = PAY_DIR / name
    if not p.is_file():
        raise HTTPException(status_code=404, detail="not_found")
    return Response(p.read_bytes(), media_type="application/javascript", headers={"Cache-Control": "no-store"})


@app.post("/api/pay")
def pay(body: Payment):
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
    with db() as conn:
        conn.execute(
            "INSERT INTO lab_customers (email, customer_kind, newsletter_subscribed_at) VALUES (%s, 'newsletter', now())",
            (body.email,),
        )
    return {"status": "subscribed"}


@app.put("/api/admin/assets")
def update_asset(body: AssetUpdate, authorization: str | None = Header(default=None)):
    require_admin(authorization)
    # Layer 1 (vulnerable): the path is joined as it is ("content/../pay/checkout-pc.js" or an
    # absolute path also works), and the app user may write to the payment scripts.
    target = ASSET_ROOT / body.path
    try:
        with open(target, "w", encoding="utf-8") as f:
            f.write(body.content)
    except OSError:
        raise HTTPException(status_code=400, detail="write_failed")
    return {"status": "updated", "path": body.path}
