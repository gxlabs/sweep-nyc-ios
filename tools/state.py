#!/usr/bin/env python3
"""Read-only App Store Connect status: version state, attached build, newest builds, review submissions.

    tools/.venv/bin/python tools/state.py
"""
from asc_auth import call, app_id

def get(path): return call("GET", path).json()

app = app_id()
v = get(f"/v1/apps/{app}/appStoreVersions?limit=3")["data"]
print([(x["attributes"]["versionString"], x["attributes"]["appStoreState"]) for x in v])
b = get(f"/v1/appStoreVersions/{v[0]['id']}/build").get("data")
print("attached build:", b and b["attributes"]["version"])
print([(x["attributes"]["version"], x["attributes"]["processingState"]) for x in get(f"/v1/builds?filter[app]={app}&limit=4&sort=-uploadedDate")["data"]])
for s in get(f"/v1/reviewSubmissions?filter[app]={app}&limit=5")["data"]:
    items = get(f"/v1/reviewSubmissions/{s['id']}/items")["data"]
    print("submission", s["id"][:8], s["attributes"]["state"], s["attributes"].get("submittedDate"), [i["attributes"]["state"] for i in items])
