#!/usr/bin/env python3
"""Tuya cloud client for a pet feeder (category cwwsq). Python stdlib only.

Config: ~/.config/tuya-feeder/config.json
  {"access_id": "...", "access_secret": "...",
   "endpoint": "https://openapi.tuyacn.com", "device_id": "..."}

Every command prints one JSON object to stdout: {"ok": true, ...} or
{"ok": false, "error": "..."}. The menu bar app reads that output.
"""
import base64
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

CONF_DIR = os.path.expanduser("~/.config/tuya-feeder")
CONF_PATH = os.path.join(CONF_DIR, "config.json")
TOKEN_PATH = os.path.join(CONF_DIR, "token.json")
BACKUP_DIR = os.path.join(CONF_DIR, "meal_plan_backups")
HISTORY_PATH = os.path.join(CONF_DIR, "feed_history.json")

EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()


class FeederError(Exception):
    pass


# ---------------------------------------------------------------- signing
def string_to_sign(method, path, query=None, body=b"", sig_headers=None):
    """Tuya 'new signature' stringToSign: METHOD\\nSHA256(body)\\nHEADERS\\nURL."""
    content_sha = hashlib.sha256(body or b"").hexdigest()
    headers_part = "".join(f"{k}:{v}\n" for k, v in (sig_headers or []))
    url = path
    if query:
        url += "?" + "&".join(f"{k}={query[k]}" for k in sorted(query))
    return f"{method.upper()}\n{content_sha}\n{headers_part}\n{url}"


def make_sign(client_id, secret, t, nonce, sts, access_token=""):
    msg = client_id + access_token + t + nonce + sts
    return hmac.new(secret.encode(), msg.encode(), hashlib.sha256).hexdigest().upper()


def selftest():
    """Check make_sign against the worked examples in Tuya's signature doc."""
    cid, sec = "1KAD46OrT9HafiKdsXeg", "4OHBOnWOqaEC1mWXOpVL3yV50s0qGSRC"
    t, nonce = "1588925778000", "5138cc3a9033d69856923fd07b491173"
    hdrs = [("area_id", "29a33e8796834b1efa6"), ("call_id", "8afdb70ab2ed11eb85290242ac130003")]
    tok = make_sign(cid, sec, t, nonce,
                    string_to_sign("GET", "/v1.0/token", {"grant_type": "1"}, b"", hdrs))
    biz = make_sign(cid, sec, t, nonce,
                    string_to_sign("GET", "/v2.0/apps/schema/users",
                                   {"page_no": "1", "page_size": "50"}, b"", hdrs),
                    "3f4eda2bdec17232f67c0b188af3eec1")
    want_tok = "9E48A3E93B302EEECC803C7241985D0A34EB944F40FB573C7B5C2A82158AF13E"
    want_biz = "AE4481C692AA80B25F3A7E12C3A5FD9BBF6251539DD78E565A1A72A508A88784"
    return {"token_sign_ok": tok == want_tok, "business_sign_ok": biz == want_biz}


# ---------------------------------------------------------------- client
class Tuya:
    def __init__(self, conf):
        self.cid = conf["access_id"]
        self.secret = conf["access_secret"]
        self.base = conf.get("endpoint", "https://openapi.tuyacn.com").rstrip("/")
        self._token = None

    def _raw(self, method, path, query=None, body=None, token=""):
        data = json.dumps(body, separators=(",", ":")).encode() if body is not None else b""
        t = str(int(time.time() * 1000))
        nonce = uuid.uuid4().hex
        sts = string_to_sign(method, path, query, data)
        headers = {
            "client_id": self.cid,
            "sign": make_sign(self.cid, self.secret, t, nonce, sts, token),
            "sign_method": "HMAC-SHA256",
            "t": t,
            "nonce": nonce,
            "lang": "zh",
        }
        if token:
            headers["access_token"] = token
        if data:
            headers["Content-Type"] = "application/json"
        url = self.base + path
        if query:
            url += "?" + urllib.parse.urlencode(sorted(query.items()))
        req = urllib.request.Request(url, data=data or None, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:
            raise FeederError(f"HTTP {e.code}: {e.read().decode(errors='replace')[:300]}")
        except urllib.error.URLError as e:
            raise FeederError(f"网络错误: {e.reason}")

    def token(self, force=False):
        if self._token and not force:
            return self._token
        if not force:
            try:
                with open(TOKEN_PATH) as f:
                    c = json.load(f)
                if c.get("cid") == self.cid and c.get("expires", 0) > time.time() + 60:
                    self._token = c["access_token"]
                    return self._token
            except (OSError, ValueError, KeyError):
                pass
        res = self._raw("GET", "/v1.0/token", {"grant_type": "1"})
        if not res.get("success"):
            raise FeederError(f"获取 token 失败: {res.get('code')} {res.get('msg')}")
        r = res["result"]
        self._token = r["access_token"]
        os.makedirs(CONF_DIR, exist_ok=True)
        fd = os.open(TOKEN_PATH, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({"cid": self.cid, "access_token": self._token, "uid": r.get("uid"),
                       "expires": time.time() + int(r.get("expire_time", 7200))}, f)
        return self._token

    def call(self, method, path, query=None, body=None):
        """Business call; retries once with a fresh token if the token is rejected."""
        query = {k: str(v) for k, v in (query or {}).items()}
        res = self._raw(method, path, query, body, self.token())
        if not res.get("success") and res.get("code") in (1010, 1011):  # token invalid/expired
            res = self._raw(method, path, query, body, self.token(force=True))
        return res

    def first_ok(self, attempts):
        """Try (method, path, query) variants; return the first successful result."""
        errors = []
        for method, path, query in attempts:
            res = self.call(method, path, query)
            if res.get("success"):
                return res["result"]
            errors.append(f"{path}: {res.get('code')} {res.get('msg')}")
        raise FeederError("; ".join(errors))


# ---------------------------------------------------------------- meal plan
# Layout, checked against the Smart Life app on 2026-11-27:
# 5 bytes per meal: weekday bitmask, hour, minute, portions, enabled.
# Day index d (0 = Monday ... 6 = Sunday) lives in bit (6 - d):
# Monday-only reads back as 0x40.
DAYS = ["一", "二", "三", "四", "五", "六", "日"]


def _bit(d):
    return 1 << (6 - d)


def decode_plan(b64):
    raw = base64.b64decode(b64) if b64 else b""
    if len(raw) % 5:
        raise FeederError(f"meal_plan 长度 {len(raw)} 不是 5 的倍数，格式未知: {raw.hex()}")
    meals = []
    for i in range(0, len(raw), 5):
        mask, hh, mm, portions, enabled = raw[i:i + 5]
        meals.append({"days": [d for d in range(7) if mask & _bit(d)],
                      "hour": hh, "minute": mm, "portions": portions,
                      "enabled": bool(enabled)})
    return meals


def encode_plan(meals):
    out = bytearray()
    for m in meals:
        mask = sum(_bit(d) for d in set(m["days"]))
        h, mi, p = int(m["hour"]), int(m["minute"]), int(m["portions"])
        if not (0 <= h <= 23 and 0 <= mi <= 59 and 1 <= p <= 12 and mask):
            raise FeederError(f"无效的餐次: {m}")
        out += bytes([mask, h, mi, p, 1 if m.get("enabled", True) else 0])
    return base64.b64encode(bytes(out)).decode()


# ---------------------------------------------------------------- commands
def load_conf():
    try:
        with open(CONF_PATH) as f:
            conf = json.load(f)
    except FileNotFoundError:
        raise FeederError(f"找不到配置文件 {CONF_PATH}")
    for k in ("access_id", "access_secret"):
        if not conf.get(k) or conf[k].startswith("在这里"):
            raise FeederError(f"配置文件里还没填 {k}")
    return conf


def device_id(conf):
    if not conf.get("device_id"):
        raise FeederError("配置文件里还没填 device_id，先运行 devices 查看")
    return conf["device_id"]


def status_dict(api, did):
    res = api.call("GET", f"/v1.0/iot-03/devices/{did}/status")
    if not res.get("success"):
        raise FeederError(f"读取状态失败: {res.get('code')} {res.get('msg')}")
    return {s["code"]: s["value"] for s in res["result"]}


def send(api, did, code, value):
    res = api.call("POST", f"/v1.0/iot-03/devices/{did}/commands",
                   body={"commands": [{"code": code, "value": value}]})
    if not res.get("success"):
        raise FeederError(f"下发 {code} 失败: {res.get('code')} {res.get('msg')}")
    return res.get("result")


def cmd_devices(api, conf, args):
    uid = None
    try:
        with open(TOKEN_PATH) as f:
            uid = json.load(f).get("uid")
    except (OSError, ValueError):
        pass
    attempts = [("GET", "/v1.0/iot-01/associated-users/devices", {"size": 50}),
                ("GET", "/v2.0/cloud/thing/device", {"page_size": 20})]
    if uid:
        attempts.append(("GET", f"/v1.0/users/{uid}/devices", None))
    result = api.first_ok(attempts)
    items = result.get("devices") if isinstance(result, dict) else result
    devs = [{"id": d.get("id"), "name": d.get("name"), "category": d.get("category"),
             "product_name": d.get("product_name"), "online": d.get("online") or d.get("isOnline")}
            for d in (items or [])]
    return {"devices": devs}


def cmd_spec(api, conf, args):
    did = device_id(conf)
    spec = api.first_ok([("GET", f"/v1.0/iot-03/devices/{did}/specification", None),
                         ("GET", f"/v1.0/devices/{did}/specifications", None)])
    return {"spec": spec}


def cmd_status(api, conf, args):
    did = device_id(conf)
    info = api.call("GET", f"/v1.0/iot-03/devices/{did}")
    st = status_dict(api, did)
    out = {"status": st}
    if info.get("success"):
        r = info["result"]
        out["name"] = r.get("name")
        out["online"] = r.get("online", r.get("is_online"))
    if "meal_plan" in st:
        try:
            out["meals"] = decode_plan(st["meal_plan"])
        except (FeederError, ValueError) as e:
            out["meals_error"] = str(e)
    return out


def cmd_feed(api, conf, args):
    n = int(args[0]) if args else 1
    if not 1 <= n <= 12:
        raise FeederError("份数必须在 1 到 12 之间")
    send(api, device_id(conf), "manual_feed", n)
    return {"fed": n}


def cmd_set(api, conf, args):
    """set <code> <json-value>  e.g. set light true"""
    code, value = args[0], json.loads(args[1])
    send(api, device_id(conf), code, value)
    return {"set": {code: value}}


def cmd_logs(api, conf, args):
    did = device_id(conf)
    days = int(args[0]) if args else 3
    end = int(time.time() * 1000)
    start = end - days * 86400 * 1000
    q = {"codes": "feed_report", "start_time": start, "end_time": end, "size": 50}
    result = api.first_ok([("GET", f"/v2.0/cloud/thing/{did}/report-logs", q),
                           ("GET", f"/v1.0/iot-03/devices/{did}/report-logs", q)])
    logs = result.get("logs", []) if isinstance(result, dict) else result
    recs = [{"time": int(l.get("event_time")), "value": l.get("value")}
            for l in logs if l.get("event_time")]
    recs.sort(key=lambda r: r["time"], reverse=True)
    return {"records": recs}


# ---------------------------------------------------------------- history
# The cloud keeps only ~7 days of report logs, so every sync is merged into a local
# archive. A feed_report within 60 s after a manual_feed event is tagged "manual";
# everything else is "unknown" (older manual feeds don't always leave a manual_feed
# event, so untagged does not mean scheduled).
MANUAL_WINDOW_MS = 60_000


def _fetch_window(api, did, start, end, out):
    q = {"codes": "feed_report,manual_feed", "start_time": start, "end_time": end, "size": 100}
    res = api.call("GET", f"/v2.0/cloud/thing/{did}/report-logs", q)
    if not res.get("success"):
        raise FeederError(f"读取记录失败: {res.get('code')} {res.get('msg')}")
    r = res["result"] or {}
    if r.get("has_more") and end - start > 3600_000:  # too many in this window: split it
        mid = (start + end) // 2
        _fetch_window(api, did, start, mid, out)
        _fetch_window(api, did, mid + 1, end, out)
        return
    out.extend(r.get("logs") or [])


def load_history():
    try:
        with open(HISTORY_PATH) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"records": [], "synced_at": 0}


def sync_history(api, did):
    end = int(time.time() * 1000)
    logs = []
    for i in range(4):  # 8 days in 2-day windows
        _fetch_window(api, did, end - (i + 1) * 2 * 86400_000, end - i * 2 * 86400_000 - (1 if i else 0), logs)
    manual = sorted(int(l["event_time"]) for l in logs if l.get("code") == "manual_feed")
    fresh = {}
    for l in logs:
        if l.get("code") != "feed_report":
            continue
        t = int(l["event_time"])
        try:
            n = int(l.get("value"))
        except (TypeError, ValueError):
            continue
        src = "manual" if any(0 <= t - m <= MANUAL_WINDOW_MS for m in manual) else "unknown"
        fresh[t] = {"t": t, "n": n, "src": src}
    hist = load_history()
    merged = {r["t"]: r for r in hist["records"]}
    merged.update(fresh)
    hist = {"records": sorted(merged.values(), key=lambda r: r["t"]), "synced_at": end}
    os.makedirs(CONF_DIR, exist_ok=True)
    tmp = HISTORY_PATH + ".tmp"
    with open(tmp, "w") as f:
        json.dump(hist, f, ensure_ascii=False)
    os.replace(tmp, HISTORY_PATH)
    return hist


def cmd_history(api, conf, args):
    """history [--cached] : sync cloud logs into the local archive and return all records."""
    if "--cached" in args:
        hist = load_history()
    else:
        hist = sync_history(api, device_id(conf))
    return {"records": hist["records"], "synced_at": hist["synced_at"]}


def cmd_plan_set(api, conf, args):
    """plan-set '<json list of meals>'. Backs up the current raw value first."""
    meals = json.loads(args[0])
    did = device_id(conf)
    before = status_dict(api, did).get("meal_plan")
    os.makedirs(BACKUP_DIR, exist_ok=True)
    backup = os.path.join(BACKUP_DIR, time.strftime("%Y%m%d-%H%M%S") + ".txt")
    with open(backup, "w") as f:
        f.write((before or "") + "\n")
    new = encode_plan(meals)
    send(api, did, "meal_plan", new)
    for _ in range(5):
        time.sleep(1.5)
        after = status_dict(api, did).get("meal_plan")
        if after == new:
            return {"written": True, "backup": backup, "meals": decode_plan(after)}
    raise FeederError(f"写入后读回的值不一致，原计划已备份到 {backup}")


def cmd_plan_restore(api, conf, args):
    """plan-restore <backup file> : write a saved raw value back verbatim."""
    with open(args[0]) as f:
        raw = f.read().strip()
    send(api, device_id(conf), "meal_plan", raw)
    return {"restored": raw}


def cmd_raw(api, conf, args):
    """raw GET /path [json-query]  - for debugging endpoints."""
    method, path = args[0], args[1]
    q = json.loads(args[2]) if len(args) > 2 else None
    return {"response": api.call(method, path, q)}


COMMANDS = {"devices": cmd_devices, "spec": cmd_spec, "status": cmd_status,
            "feed": cmd_feed, "set": cmd_set, "logs": cmd_logs,
            "history": cmd_history, "plan-set": cmd_plan_set, "plan-restore": cmd_plan_restore, "raw": cmd_raw}


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print("用法: feeder.py selftest|devices|spec|status|feed [n]|logs [days]|"
              "set <code> <json>|plan-set '<json>'|plan-restore <file>|raw <METHOD> <path> [json]")
        return 0
    cmd, args = argv[0], argv[1:]
    try:
        if cmd == "selftest":
            out = selftest()
        elif cmd in COMMANDS:
            conf = load_conf()
            out = COMMANDS[cmd](Tuya(conf), conf, args)
        else:
            raise FeederError(f"未知命令 {cmd}")
        print(json.dumps({"ok": True, **out}, ensure_ascii=False))
        return 0
    except (FeederError, ValueError, KeyError, IndexError) as e:
        print(json.dumps({"ok": False, "error": str(e)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
