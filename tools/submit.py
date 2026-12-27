#!/usr/bin/env python3
"""Submits an uploaded build for App Store review, replacing whatever is waiting for review.

    tools/.venv/bin/python tools/submit.py <build number>   # wait for processing, attach, submit
    tools/.venv/bin/python tools/submit.py --pull           # only pull the waiting submission from review

Waits for the build to finish processing, cancels a submission that is waiting for review, attaches
the build to the newest version, and submits it. Screenshots and listing text are not touched: see asc.py.
"""
import sys, time
from asc_auth import call, app_id

EDIT = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY")
if len(sys.argv) != 2: sys.exit(__doc__)
PULL = sys.argv[1] == "--pull"
BUILD = None if PULL else sys.argv[1]
app = app_id()

def ver(): return call("GET", f"/v1/apps/{app}/appStoreVersions?limit=1").json()["data"][0]

build = None
if not PULL:
    for i in range(60):
        d = call("GET", f"/v1/builds?filter[app]={app}&filter[version]={BUILD}").json()["data"]
        if d and d[0]["attributes"]["processingState"] == "VALID": build = d[0]; break
        time.sleep(15)
    print("build processed:", bool(build), flush=True)
    if not build: sys.exit(1)
    print("encryption:", build["attributes"].get("usesNonExemptEncryption"))

v = ver(); print("state:", v["attributes"]["appStoreState"], flush=True)
if v["attributes"]["appStoreState"] not in EDIT:
    subs = call("GET", f"/v1/reviewSubmissions?filter[app]={app}&filter[state]=WAITING_FOR_REVIEW,IN_REVIEW,UNRESOLVED_ISSUES").json()["data"]
    print("open submissions:", [(s["id"][:8], s["attributes"]["state"]) for s in subs])
    for s in subs:
        if s["attributes"]["state"] == "WAITING_FOR_REVIEW":
            r = call("PATCH", f"/v1/reviewSubmissions/{s['id']}", json={"data": {"type": "reviewSubmissions", "id": s["id"], "attributes": {"canceled": True}}})
            print("cancel:", r.status_code, r.text[:200] if r.status_code >= 300 else "")
    for i in range(40):
        v = ver()
        if v["attributes"]["appStoreState"] in EDIT: break
        time.sleep(10)
    print("state:", v["attributes"]["appStoreState"], flush=True)
    if v["attributes"]["appStoreState"] not in EDIT: sys.exit("not editable")
if PULL: sys.exit(0)

r = call("PATCH", f"/v1/appStoreVersions/{v['id']}/relationships/build", json={"data": {"type": "builds", "id": build["id"]}})
print("attach:", r.status_code, r.text[:300], flush=True)
if r.status_code >= 300: sys.exit(1)
# wait for any old submission to finish cancelling
for i in range(30):
    busy = call("GET", f"/v1/reviewSubmissions?filter[app]={app}&filter[state]=CANCELING,WAITING_FOR_REVIEW,IN_REVIEW").json()["data"]
    if not busy: break
    time.sleep(10)
ready = call("GET", f"/v1/reviewSubmissions?filter[app]={app}&filter[state]=READY_FOR_REVIEW,UNRESOLVED_ISSUES").json()["data"]
print("reusable submissions:", [x["attributes"]["state"] for x in ready])
if ready: sub = ready[0]["id"]
else:
    r = call("POST", "/v1/reviewSubmissions", json={"data": {"type": "reviewSubmissions", "attributes": {"platform": "IOS"}, "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})
    print("create submission:", r.status_code, r.text[:300] if r.status_code >= 300 else ""); sub = r.json()["data"]["id"]
items = call("GET", f"/v1/reviewSubmissions/{sub}/items").json()["data"]
if not items:
    r = call("POST", "/v1/reviewSubmissionItems", json={"data": {"type": "reviewSubmissionItems", "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub}}, "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
    print("add item:", r.status_code, r.text[:500] if r.status_code >= 300 else "")
    if r.status_code >= 300: sys.exit(1)
# Right after a new build is attached the version is "not ready to be submitted yet" for a minute or two.
for i in range(10):
    r = call("PATCH", f"/v1/reviewSubmissions/{sub}", json={"data": {"type": "reviewSubmissions", "id": sub, "attributes": {"submitted": True}}})
    print("submit:", r.status_code, flush=True)
    if r.status_code < 300: break
    time.sleep(45)
else: print(r.text[:1500])
time.sleep(8); print("final state:", ver()["attributes"]["appStoreState"])
