"""App Store Connect API access for asc.py. Status, screenshots and submitting are `appkit asc` now.

Credentials come from the environment (ASC_KEY_ID, ASC_ISSUER_ID, optionally ASC_KEY_PATH) or,
when those are not set, from the git-ignored .asc.env at the top of the repo. Never print them.
"""
import os, time
from pathlib import Path
import httpx, jwt

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "co.gxlabs.sweep-nyc"

_local = Path(__file__).resolve().parent.parent / ".asc.env"
if _local.exists():
    for _line in _local.read_text().splitlines():
        if "=" in _line and not _line.lstrip().startswith("#"):
            _name, _value = _line.split("=", 1)
            os.environ.setdefault(_name.strip(), _value.strip())
try:
    KEY_ID, ISSUER_ID = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"]
except KeyError as missing:
    raise SystemExit(f"{missing.args[0]} is not set: put it in .asc.env (see CLAUDE.md)")
KEY = Path(os.environ.get("ASC_KEY_PATH") or f"~/.appstoreconnect/AuthKey_{KEY_ID}.p8").expanduser().read_text()

def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER_ID, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      KEY, algorithm="ES256", headers={"kid": KEY_ID})

def call(method, path, **kw):
    """One API request; returns the httpx response."""
    return httpx.request(method, API + path, headers={"Authorization": f"Bearer {token()}"}, timeout=60, **kw)

def app_id():
    return call("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}").json()["data"][0]["id"]
