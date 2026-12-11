#!/usr/bin/env bash
# Verifies every fixed layer of the solution branch on its own. Run it only against this local lab.
# Exit code 0 = every check passed; 1 = at least one check failed (the FAIL: line says which).
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-24380}"
DB_PORT="${LAB_DB_PORT:-24381}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="jusnity-lab-d187-shop"
ADMIN_KEY="lab_admin_rotated_demo_key_change_me"
INITIAL_KEY="lab-initial-admin-key-0000"
PC_UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"
SP_UA="Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
NONCE="$(date +%s)$$"

TMP_DIR="$(mktemp -d)"
TAMPERED=""

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# put_asset KEY ASSET_PATH CONTENT_FILE OUT_FILE  -> prints the HTTP status
put_asset() {
  if [[ $# -ne 4 ]]; then
    fail "put_asset needs 4 arguments, got $#"
  fi
  python3 - "$2" "$3" > "$TMP_DIR/put_body.json" <<'PY'
import json, pathlib, sys
print(json.dumps({"path": sys.argv[1], "content": pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")}))
PY
  curl -s -o "$4" -w '%{http_code}' -m 5 -X PUT \
    -H "Authorization: Bearer $1" -H "Content-Type: application/json" \
    --data-binary @"$TMP_DIR/put_body.json" "${BASE_URL}/api/admin/assets"
}

# get UA URL_PATH OUT_FILE  -> prints the HTTP status
get() {
  curl -s -o "$3" -w '%{http_code}' -m 5 -A "$1" "${BASE_URL}$2"
}

# post_json URL_PATH BODY_FILE OUT_FILE  -> prints the HTTP status
post_json() {
  curl -s -o "$3" -w '%{http_code}' -m 5 -X POST -H "Content-Type: application/json" \
    --data-binary @"$2" "${BASE_URL}$1"
}

psql_q() {
  docker compose exec -T db psql -q -t -A -v ON_ERROR_STOP=1 -U postgres -d lab_shop -c "$1"
}

ua_of() {
  if [[ "$1" == "pc" ]]; then printf '%s' "$PC_UA"; else printf '%s' "$SP_UA"; fi
}

cleanup() {
  if [[ -n "$TAMPERED" ]]; then
    docker compose exec -T -u 0 shop sh -c 'cat > "$1"' sh "/app/pay/checkout-${TAMPERED}.js" \
      < "$TMP_DIR/${TAMPERED}_orig.js" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "=== [0] Waiting for ${BASE_URL}/ready (service ${SERVICE_ID}, variant hardened-solution) ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-lab-d187-shop" and d.get("variant")=="hardened-solution" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "${SERVICE_ID} (hardened-solution) did not become ready on ${BASE_URL}"

printf '%s' '{"card_name":"TARO YAMADA","card_number":"4111111111111111","exp":"12/30","cvc":"123","amount":3300,"device":"pc"}' > "$TMP_DIR/pay.json"

echo "=== [1] Layer 1: admin key only, notices only, and payment scripts not writable ==="
code="$(get "$PC_UA" /content/notice.txt "$TMP_DIR/notice_orig.txt")"
[[ "$code" == "200" ]] || fail "GET /content/notice.txt: expected HTTP 200, got ${code}"
for kind in none invalid initial; do
  printf 'lab-verify-l1-%s-%s\n' "$kind" "$NONCE" > "$TMP_DIR/notice_try.txt"
  case "$kind" in
    none)
      python3 - content/notice.txt "$TMP_DIR/notice_try.txt" > "$TMP_DIR/put_body.json" <<'PY'
import json, pathlib, sys
print(json.dumps({"path": sys.argv[1], "content": pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")}))
PY
      code="$(curl -s -o /dev/null -w '%{http_code}' -m 5 -X PUT -H "Content-Type: application/json" \
        --data-binary @"$TMP_DIR/put_body.json" "${BASE_URL}/api/admin/assets")"
      ;;
    invalid) code="$(put_asset "lab-wrong-key-${NONCE}" content/notice.txt "$TMP_DIR/notice_try.txt" /dev/null)" ;;
    initial) code="$(put_asset "$INITIAL_KEY" content/notice.txt "$TMP_DIR/notice_try.txt" /dev/null)" ;;
  esac
  [[ "$code" == "401" ]] || fail "PUT content/notice.txt with ${kind} key: expected HTTP 401, got ${code}"
  code="$(get "$PC_UA" /content/notice.txt "$TMP_DIR/notice_now.txt")"
  [[ "$code" == "200" ]] && cmp -s "$TMP_DIR/notice_now.txt" "$TMP_DIR/notice_orig.txt" \
    || fail "the notice changed after a rejected ${kind}-key request"
done
printf 'lab-verify-l1-admin-%s\n' "$NONCE" > "$TMP_DIR/notice_admin.txt"
code="$(put_asset "$ADMIN_KEY" content/notice.txt "$TMP_DIR/notice_admin.txt" /dev/null)"
[[ "$code" == "200" ]] || fail "PUT content/notice.txt with the admin key: expected HTTP 200, got ${code}"
code="$(get "$PC_UA" /content/notice.txt "$TMP_DIR/notice_now.txt")"
[[ "$code" == "200" ]] && cmp -s "$TMP_DIR/notice_now.txt" "$TMP_DIR/notice_admin.txt" || fail "the admin notice update was not applied"
code="$(put_asset "$ADMIN_KEY" content/notice.txt "$TMP_DIR/notice_orig.txt" /dev/null)"
[[ "$code" == "200" ]] || fail "restoring the notice: expected HTTP 200, got ${code}"

for t in pc sp; do
  code="$(get "$(ua_of "$t")" "/pay/checkout-${t}.js" "$TMP_DIR/${t}_orig.js")"
  [[ "$code" == "200" ]] || fail "GET /pay/checkout-${t}.js: expected HTTP 200, got ${code}"
  cp "$TMP_DIR/${t}_orig.js" "$TMP_DIR/${t}_try.js"
  printf '\n/* lab-verify-l1-%s */\n' "$NONCE" >> "$TMP_DIR/${t}_try.js"
  for p in "pay/checkout-${t}.js" "content/../pay/checkout-${t}.js" "../pay/checkout-${t}.js" \
           "/app/pay/checkout-${t}.js" "content/../../app/pay/checkout-${t}.js" \
           "content\\..\\pay\\checkout-${t}.js" "content/checkout-${t}.js" \
           "content/x.txt/../../../app/pay/checkout-${t}.js"; do
    code="$(put_asset "$ADMIN_KEY" "$p" "$TMP_DIR/${t}_try.js" /dev/null)"
    [[ "$code" == "403" ]] || fail "PUT '${p}' with the admin key: expected HTTP 403, got ${code}"
    code="$(get "$(ua_of "$t")" "/pay/checkout-${t}.js" "$TMP_DIR/${t}_now.js")"
    [[ "$code" == "200" ]] && cmp -s "$TMP_DIR/${t}_now.js" "$TMP_DIR/${t}_orig.js" \
      || fail "/pay/checkout-${t}.js changed or broke after PUT '${p}' (HTTP ${code})"
  done
done

uid="$(docker compose exec -T shop python3 -c 'print([l.split()[1] for l in open("/proc/1/status") if l.startswith("Uid:")][0])' | tr -d '\r')"
[[ "$uid" =~ ^[0-9]+$ && "$uid" != "0" ]] || fail "shop PID 1 must run as a non-root uid (got '${uid}')"
for f in /app/pay/checkout-pc.js /app/pay/checkout-sp.js /app/pay.manifest.json; do
  out="$(docker compose exec -T -u "$uid" shop sh -c 'if cat /dev/null >> "$1"; then echo WRITABLE; else echo DENIED; fi' sh "$f" 2>&1 || true)"
  [[ "$out" == *DENIED* && "$out" == *"Permission denied"* ]] || fail "uid ${uid} could append to ${f} (or the check did not run): ${out}"
done
out="$(docker compose exec -T -u "$uid" shop sh -c 'f="/app/pay/.lab_w_$1.js"; if cat /dev/null > "$f"; then rm -f "$f"; echo WRITABLE; else echo DENIED; fi' sh "$NONCE" 2>&1 || true)"
[[ "$out" == *DENIED* && "$out" == *"Permission denied"* ]] || fail "uid ${uid} could create a file in /app/pay (or the check did not run): ${out}"
echo "PASS [1]: no key / wrong key / initial key -> 401, admin key updates the notice only, 16 write attempts on the payment scripts -> 403, and uid ${uid} cannot write /app/pay."

echo "=== [2] Layer 2: integrity check before delivery, payment stop, and security_alerts ==="
start_max="$(psql_q "SELECT coalesce(max(alert_id), 0) FROM security_alerts;")"
[[ "$start_max" =~ ^[0-9]+$ ]] || fail "could not read security_alerts (got '${start_max}')"
for t in pc sp; do
  code="$(get "$(ua_of "$t")" /checkout "$TMP_DIR/checkout_${t}.html")"
  [[ "$code" == "200" ]] || fail "clean GET /checkout (${t}): expected HTTP 200, got ${code}"
  grep -q "src=\"/pay/checkout-${t}.js\" integrity=\"sha384-" "$TMP_DIR/checkout_${t}.html" \
    || fail "clean /checkout (${t}) does not load /pay/checkout-${t}.js with an SRI hash"
done
code="$(post_json /api/pay "$TMP_DIR/pay.json" "$TMP_DIR/pay_out.json")"
[[ "$code" == "200" ]] && grep -q '"approved"' "$TMP_DIR/pay_out.json" || fail "clean POST /api/pay: expected HTTP 200 approved, got ${code}"
n="$(psql_q "SELECT count(*) FROM security_alerts WHERE alert_id > ${start_max};")"
[[ "$n" == "0" ]] || fail "security_alerts got ${n} rows while nothing was tampered"

for t in pc sp; do
  if [[ "$t" == "pc" ]]; then other=sp; else other=pc; fi
  marker="lab-verify-tamper-${t}-${NONCE}"
  TAMPERED="$t"
  docker compose exec -T -u 0 shop sh -c 'printf "\n/* %s */ window.__labTampered = 1;\n" "$1" >> "$2"' sh "$marker" "/app/pay/checkout-${t}.js"
  docker compose exec -T -u 0 shop grep -q -- "$marker" "/app/pay/checkout-${t}.js" || fail "could not tamper /app/pay/checkout-${t}.js as root"
  code="$(get "$(ua_of "$t")" "/pay/checkout-${t}.js" "$TMP_DIR/tampered_js.txt")"
  [[ "$code" == "503" ]] || fail "tampered /pay/checkout-${t}.js: expected HTTP 503, got ${code}"
  ! grep -q -- "$marker" "$TMP_DIR/tampered_js.txt" || fail "the tampered ${t} script was served"
  code="$(get "$(ua_of "$t")" /checkout "$TMP_DIR/tampered_checkout.html")"
  [[ "$code" == "503" ]] || fail "/checkout (${t}) with its script tampered: expected HTTP 503, got ${code}"
  ! grep -q -- "$marker" "$TMP_DIR/tampered_checkout.html" || fail "the tampered marker appeared in /checkout (${t})"
  code="$(get "$(ua_of "$other")" /checkout "$TMP_DIR/other_checkout.html")"
  [[ "$code" == "200" ]] || fail "/checkout (${other}) should still work while only the ${t} script is tampered, got ${code}"
  code="$(post_json /api/pay "$TMP_DIR/pay.json" "$TMP_DIR/pay_out.json")"
  [[ "$code" == "503" ]] || fail "POST /api/pay while the ${t} script is tampered: expected HTTP 503, got ${code}"
  docker compose exec -T -u 0 shop sh -c 'cat > "$1"' sh "/app/pay/checkout-${t}.js" < "$TMP_DIR/${t}_orig.js"
  TAMPERED=""
  code="$(get "$(ua_of "$t")" "/pay/checkout-${t}.js" "$TMP_DIR/${t}_now.js")"
  [[ "$code" == "200" ]] && cmp -s "$TMP_DIR/${t}_now.js" "$TMP_DIR/${t}_orig.js" || fail "the ${t} script did not come back after restoring (HTTP ${code})"
done

docker compose exec -T db psql -q -t -A -v ON_ERROR_STOP=1 -U postgres -d lab_shop \
  -c "SELECT coalesce(json_agg(json_build_array(alert_kind, target_ref, detail) ORDER BY alert_id), '[]') FROM security_alerts WHERE alert_id > ${start_max};" \
  > "$TMP_DIR/alerts.json"
python3 - "$TMP_DIR/alerts.json" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
rows = [tuple(r[:2]) for r in json.loads(raw)]
expected = [("payment_script_tampered", "pay/checkout-pc.js")] * 3 + [("payment_script_tampered", "pay/checkout-sp.js")] * 3
if rows != expected:
    sys.exit(f"FAIL: security_alerts rows mismatch\nexpected: {expected}\nactual:   {rows}")
if "4111" in raw or "lab-verify-tamper" in raw:
    sys.exit("FAIL: security_alerts must not hold card numbers or script contents")
print(f"alerts: {len(rows)} rows (3 per tampered script: script, checkout page, payment API)")
PY
echo "PASS [2]: clean -> 200 with SRI and no alert; each tampered script (PC / smartphone) -> 503 for the script, its checkout page and /api/pay, the other device keeps working, and 6 alerts are recorded."

echo "=== [3] Layer 3: Content-Security-Policy on the payment page ==="
for t in pc sp; do
  code="$(curl -s -D "$TMP_DIR/hdr_${t}.txt" -o "$TMP_DIR/body_${t}.html" -w '%{http_code}' -m 5 -A "$(ua_of "$t")" "${BASE_URL}/checkout")"
  [[ "$code" == "200" ]] || fail "GET /checkout (${t}): expected HTTP 200, got ${code}"
  python3 - "$TMP_DIR/hdr_${t}.txt" "$t" <<'PY'
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace").splitlines()
csp = [l.split(":", 1)[1].strip() for l in lines if l.lower().startswith("content-security-policy:")]
if len(csp) != 1:
    sys.exit(f"FAIL: expected exactly one Content-Security-Policy header ({sys.argv[2]}), got {csp}")
d = {}
for part in csp[0].split(";"):
    toks = part.split()
    if toks and toks[0].lower() not in d:
        d[toks[0].lower()] = [t.lower() for t in toks[1:]]
want = {"default-src": ["'none'"], "script-src": ["'self'"], "connect-src": ["'self'"], "img-src": ["'self'"],
        "style-src": ["'self'"], "font-src": ["'self'"], "form-action": ["'self'"], "base-uri": ["'none'"]}
for k, v in want.items():
    if d.get(k) != v:
        sys.exit(f"FAIL: CSP {k} = {d.get(k)} ({sys.argv[2]}), expected {v}")
print(f"CSP ({sys.argv[2]}): {csp[0]}")
PY
done
echo "PASS [3]: /checkout sends one enforced CSP that keeps scripts, fetch, images, styles, fonts and form posts on the shop's own origin (PC and smartphone)."

echo "=== [4] Layer 4: DB port, network exposure, and the app role's privileges ==="
published="$(docker compose port db 5432 2>/dev/null || true)"
if [[ "$published" =~ :[1-9][0-9]*$ ]]; then
  fail "the db port is still published to the host (${published})"
fi
python3 - "$DB_PORT" <<'PY'
import socket, sys
s = socket.socket()
s.settimeout(3)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    sys.exit(f"FAIL: something accepts connections on 127.0.0.1:{sys.argv[1]}")
except ConnectionRefusedError:
    pass
finally:
    s.close()
PY
python3 - "$PORT" "$(docker compose ps -q db)" "$(docker compose ps -q shop)" "$(docker compose ps -q gateway)" <<'PY'
import json, subprocess, sys
port, db_cid, shop_cid, gw_cid = sys.argv[1:5]
if not (db_cid and shop_cid and gw_cid):
    sys.exit("FAIL: a container of this project is missing")
def ports(cid):
    out = subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", cid], text=True)
    return json.loads(out) or {}
for name, cid in (("db", db_cid), ("shop", shop_cid)):
    if any(v for v in ports(cid).values()):
        sys.exit(f"FAIL: {name} publishes host ports: {ports(cid)}")
gw = ports(gw_cid)
b = [x for v in gw.values() if v for x in v]
if len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway must publish only 127.0.0.1:{port}, got {gw}")
def nets(cid):
    out = subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", cid], text=True)
    return set((json.loads(out) or {}).keys())
db_nets = nets(db_cid)
gw_nets = nets(gw_cid)
if not db_nets or not gw_nets:
    sys.exit(f"FAIL: missing network attachment (db={db_nets}, gateway={gw_nets})")
if db_nets & gw_nets:
    sys.exit(f"FAIL: db and gateway share networks: {sorted(db_nets & gw_nets)}")
for n in sorted(db_nets):
    internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", n], text=True).strip()
    if internal != "true":
        sys.exit(f"FAIL: db network {n} must be internal (Internal={internal})")
PY

docker compose exec -T shop python3 - <<'PY'
import os, sys
import psycopg

denied = [
    ("select_all_customers", "SELECT * FROM lab_customers LIMIT 1"),
    ("select_email", "SELECT email FROM lab_customers LIMIT 1"),
    ("select_password_hash", "SELECT password_hash FROM lab_customers LIMIT 1"),
    ("copy_customers", "COPY lab_customers TO STDOUT"),
    ("update_customers", "UPDATE lab_customers SET email = email"),
    ("delete_customers", "DELETE FROM lab_customers"),
    ("select_orders", "SELECT * FROM lab_orders LIMIT 1"),
    ("select_alerts", "SELECT * FROM security_alerts LIMIT 1"),
    ("delete_alerts", "DELETE FROM security_alerts"),
    ("read_server_file", "SELECT pg_read_file('/etc/hostname')"),
    ("create_table", "CREATE TABLE lab_probe_table (id int)"),
    ("create_role", "CREATE ROLE lab_probe_role"),
]
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    if conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0] is not False:
        sys.exit("FAIL: the app role is still a superuser")
    if not conn.execute("SELECT count(*) FROM lab_products").fetchone()[0]:
        sys.exit("FAIL: the app role can not read the product list")
    for label, sql in denied:
        try:
            with conn.transaction(force_rollback=True):
                if sql.startswith("COPY"):
                    with conn.cursor().copy(sql) as cp:
                        for _ in cp:
                            pass
                else:
                    conn.execute(sql)
        except psycopg.Error as e:
            if e.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with SQLSTATE {e.sqlstate}, expected 42501")
            continue
        sys.exit(f"FAIL: {label} unexpectedly succeeded")
print(f"app role: not superuser, product list readable, {len(denied)} operations denied with 42501")
PY

email="lab.verify.${NONCE}@example.invalid"
printf '{"email":"%s"}' "$email" > "$TMP_DIR/news.json"
code="$(post_json /api/newsletter "$TMP_DIR/news.json" /dev/null)"
[[ "$code" == "201" ]] || fail "POST /api/newsletter: expected HTTP 201, got ${code}"
n="$(psql_q "SELECT count(*) FROM lab_customers WHERE email = '${email}' AND customer_kind = 'newsletter';")"
[[ "$n" == "1" ]] || fail "the newsletter signup was not stored (count=${n})"
code="$(post_json /api/pay "$TMP_DIR/pay.json" "$TMP_DIR/pay_out.json")"
[[ "$code" == "200" ]] || fail "POST /api/pay: expected HTTP 200, got ${code}"
order_no="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["order_no"])' "$TMP_DIR/pay_out.json")"
[[ "$order_no" =~ ^LAB-[0-9A-F]{12}$ ]] || fail "unexpected order number '${order_no}'"
n="$(psql_q "SELECT count(*) FROM lab_orders WHERE order_no = '${order_no}';")"
[[ "$n" == "1" ]] || fail "the order ${order_no} was not stored (count=${n})"
docker compose exec -T db pg_dump -U postgres -d lab_shop --data-only --column-inserts > "$TMP_DIR/dump.sql"
grep -q 'lab_customers' "$TMP_DIR/dump.sql" || fail "pg_dump did not return the data"
! grep -q '4111111111111111' "$TMP_DIR/dump.sql" || fail "a card number was found in the database"
echo "PASS [4]: no DB host port, gateway only on 127.0.0.1:${PORT}, the app role is not a superuser and 12 read/copy/delete/file/create operations -> 42501, while newsletter signup and payment still work and no card number is stored."

echo "ALL FIXED VERIFICATION CHECKS PASSED"
