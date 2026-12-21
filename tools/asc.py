#!/usr/bin/env python3
"""Fills in Sweep NYC's App Store Connect listing: text, URLs, categories, age rating,
price, review contact and screenshots. Does not submit anything for review.

    python tools/asc.py [--screenshots] [--build <number>]
    python tools/asc.py --only-screenshots      # screenshots and nothing else

Needs PyJWT and httpx, and the API key in ~/.appstoreconnect (ids from ASC_KEY_ID / ASC_ISSUER_ID).
"""
import hashlib, json, os, sys, time
from pathlib import Path
import httpx, jwt

KEY_ID, ISSUER_ID = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"]
KEY = (Path.home() / ".appstoreconnect" / f"AuthKey_{KEY_ID}.p8").read_text()
API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "co.gxlabs.sweep-nyc"
SHOTS = Path(__file__).resolve().parent.parent / "appstore"
SITE = "https://www.gxlabs.co/sweep-nyc"

KEYWORDS = "alternate side parking,ASP,street sweeping,parking ticket,tow,New York,sweeper,car,alert,sign"
PROMO = "Free, and always will be. Know when to move your car for street cleaning in New York City, with no account, no ads and no data collected."
DESCRIPTION = """Sweep NYC tells New York City drivers when to move the car for street cleaning, and warns you when the city writes a ticket against your plate.

Free as the public city data it uses.

KNOW WHEN TO MOVE
• Drop a pin where you parked, or let it save your spot when CarPlay disconnects.
• See the street cleaning rule for the exact side of the block, drawn like the sign on the pole.
• Get a reminder the evening before and again before cleaning starts.
• Reminders skip holidays and other days when alternate side parking is suspended.

SEE WHERE TICKETS GET WRITTEN
• A ticket risk map for every block, built from the city's own ticket records.
• Street cleaning, fire hydrants, meters, no standing and double parking.
• By season or across the whole year, with tickets per year for your block.

HEAR ABOUT TICKETS AND TOWS
• Watch your license plate and get an alert when the city records a new ticket, boot or tow.
• Links to pay or dispute each ticket with the city.

PRIVATE BY DESIGN
• No account and no sign-up.
• No ads and no tracking.
• Your parking spot and license plates stay on your iPhone. The app has no servers of its own.

GOOD TO KNOW
• Ticket and tow alerts are checked when iOS lets the app refresh in the background, and the city usually publishes a ticket a few days after it is written.
• Sign data comes from the city and can be out of date. The sign on the street always wins.

Sweep NYC is not affiliated with the City of New York. Data from NYC Open Data."""
REVIEW_NOTES = """No account or login is needed.

The app is for street parking in New York City. To see it working, move the map to any residential street in Manhattan or Brooklyn (for example Kane Street and Hicks Street, Brooklyn, 40.6874, -74.0003), then tap "Park here". The street cleaning sign, reminders and ticket figures appear for that block.

All data comes from NYC Open Data and nyc.gov. The app has no backend and collects no user data. The optional Tickets tab looks up a license plate in the city's public records.

The app is not affiliated with the City of New York, and says so in Settings > About."""

assert len(KEYWORDS) <= 100 and len(PROMO) <= 170 and len(DESCRIPTION) <= 4000, (len(KEYWORDS), len(PROMO))

client = httpx.Client(timeout=300)

def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER_ID, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}, KEY, algorithm="ES256", headers={"kid": KEY_ID})

def call(method, path, ok=(), **kw):
    url = path if path.startswith("http") else API + path
    r = client.request(method, url, headers={"Authorization": f"Bearer {token()}"}, **kw)
    if r.is_error and r.status_code not in ok:
        print(f"  FAILED {method} {path}: {r.status_code} {r.text[:500]}")
        return None
    return r.json() if r.content else {}

def patch(kind, id, attributes, label):
    result = call("PATCH", f"/v1/{kind}/{id}", json={"data": {"type": kind, "id": id, "attributes": attributes}})
    print(f"{label}: {'ok' if result is not None else 'FAILED'}")
    return result

def upload_screenshots(loc):
    frames = sorted(SHOTS.glob("[0-9]-*.png"))
    sets = call("GET", f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
    shot_set = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
    if shot_set is None:
        shot_set = call("POST", "/v1/appScreenshotSets", json={"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
            "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]
    for shot in call("GET", f"/v1/appScreenshotSets/{shot_set['id']}/appScreenshots")["data"]:
        call("DELETE", f"/v1/appScreenshots/{shot['id']}")
    for frame in frames:
        data = frame.read_bytes()
        reserved = call("POST", "/v1/appScreenshots", json={"data": {"type": "appScreenshots",
            "attributes": {"fileName": frame.name, "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": shot_set["id"]}}}}})["data"]
        for op in reserved["attributes"]["uploadOperations"]:
            r = client.request(op["method"], op["url"], headers={h["name"]: h["value"] for h in op["requestHeaders"]},
                               content=data[op["offset"]:op["offset"] + op["length"]])
            r.raise_for_status()
        patch("appScreenshots", reserved["id"], {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}, f"  screenshot {frame.name}")
    ordered = sorted(call("GET", f"/v1/appScreenshotSets/{shot_set['id']}/appScreenshots")["data"], key=lambda s: s["attributes"]["fileName"])
    call("PATCH", f"/v1/appScreenshotSets/{shot_set['id']}/relationships/appScreenshots", json={"data": [{"type": "appScreenshots", "id": s["id"]} for s in ordered]})
    print(f"screenshots: {len(ordered)} in the 6.9-inch set")


def main():
    app = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")["data"][0]
    app_id = app["id"]
    version = call("GET", f"/v1/apps/{app_id}/appStoreVersions?limit=5")["data"][0]
    print("version", version["attributes"]["versionString"], version["attributes"]["appStoreState"])
    if "--only-screenshots" in sys.argv:
        # Leaves every text field alone: those may have been edited by hand in App Store Connect.
        upload_screenshots(call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"][0])
        return

    # Privacy policy.
    info = call("GET", f"/v1/apps/{app_id}/appInfos")["data"][0]
    info_loc = call("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations")["data"][0]
    # The name and subtitle are edited by hand in App Store Connect: never set them here.
    patch("appInfoLocalizations", info_loc["id"], {"privacyPolicyUrl": f"{SITE}/privacy-policy"}, "privacy policy URL")

    # Categories.
    result = call("PATCH", f"/v1/appInfos/{info['id']}", json={"data": {"type": "appInfos", "id": info["id"], "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "NAVIGATION"}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": "UTILITIES"}}}}})
    print("categories (Navigation, Utilities):", "ok" if result is not None else "FAILED")

    # Listing text.
    loc = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"][0]
    patch("appStoreVersionLocalizations", loc["id"], {
        "description": DESCRIPTION, "keywords": KEYWORDS, "promotionalText": PROMO,
        "supportUrl": f"{SITE}/support", "marketingUrl": SITE}, "description, keywords, promotional text, URLs")
    patch("appStoreVersions", version["id"], {"copyright": "2026 gxlabs LLC", "releaseType": "MANUAL"}, "copyright, manual release")
    patch("apps", app_id, {"contentRightsDeclaration": "USES_THIRD_PARTY_CONTENT"}, "content rights (uses NYC Open Data)")

    # Age rating: nothing objectionable.
    rating = call("GET", f"/v1/appInfos/{info['id']}/ageRatingDeclaration")
    if rating and rating.get("data"):
        current = rating["data"]["attributes"]
        booleans = {"gambling", "unrestrictedWebAccess", "lootBox", "messagingAndChat", "userGeneratedContent",
                    "advertising", "parentalControls", "ageAssurance", "healthOrWellnessTopics", "datingAndRelationships",
                    "sharedLocation", "socialMedia", "socialMediaAgeRestricted"}
        skip = {"kidsAgeBand", "ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride", "developerAgeRatingInfoUrl", "gracRatingClassificationNumber"}
        attrs = {k: (False if k in booleans else "NONE") for k in current if k not in skip}
        patch("ageRatingDeclarations", rating["data"]["id"], attrs, f"age rating ({len(attrs)} answers, all none)")

    # Price: free.
    points = call("GET", f"/v1/apps/{app_id}/appPricePoints?filter[territory]=USA&limit=200")
    free = next((p for p in (points or {}).get("data", []) if float(p["attributes"]["customerPrice"]) == 0), None)
    if free:
        result = call("POST", "/v1/appPriceSchedules", json={
            "data": {"type": "appPriceSchedules", "relationships": {
                "app": {"data": {"type": "apps", "id": app_id}},
                "baseTerritory": {"data": {"type": "territories", "id": "USA"}},
                "manualPrices": {"data": [{"type": "appPrices", "id": "${price}"}]}}},
            "included": [{"type": "appPrices", "id": "${price}", "attributes": {"startDate": None},
                          "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}]})
        print("price (free):", "ok" if result is not None else "FAILED")

    # Review contact, copied from another app of the same account, plus notes for the reviewer.
    detail = call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail", ok=(404,))
    attrs = {"demoAccountRequired": False, "notes": REVIEW_NOTES}
    if not (detail and detail.get("data") and detail["data"]["attributes"].get("contactEmail")):
        for other in call("GET", "/v1/apps?limit=50")["data"]:
            if other["id"] == app_id: continue
            for v in (call("GET", f"/v1/apps/{other['id']}/appStoreVersions?limit=3") or {}).get("data", []):
                d = call("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail", ok=(404,))
                a = (d or {}).get("data", {}).get("attributes") if d and d.get("data") else None
                if a and a.get("contactEmail"):
                    attrs |= {k: a[k] for k in ("contactFirstName", "contactLastName", "contactPhone", "contactEmail")}
                    break
            if "contactEmail" in attrs: break
    if detail and detail.get("data"):
        patch("appStoreReviewDetails", detail["data"]["id"], attrs, "review notes and contact")
    else:
        result = call("POST", "/v1/appStoreReviewDetails", json={"data": {"type": "appStoreReviewDetails", "attributes": attrs,
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version["id"]}}}}})
        print("review notes and contact:", "ok" if result is not None else "FAILED", "(contact copied)" if "contactEmail" in attrs else "(no contact found)")

    if "--build" in sys.argv:
        number = sys.argv[sys.argv.index("--build") + 1]
        builds = call("GET", f"/v1/builds?filter[app]={app_id}&filter[version]={number}")["data"]
        if builds and builds[0]["attributes"]["processingState"] == "VALID":
            result = call("PATCH", f"/v1/appStoreVersions/{version['id']}/relationships/build", json={"data": {"type": "builds", "id": builds[0]["id"]}})
            print(f"build {number} attached:", "ok" if result is not None else "FAILED")
        else:
            print(f"build {number}: not ready ({builds[0]['attributes']['processingState'] if builds else 'not found'})")

    if "--screenshots" in sys.argv:
        upload_screenshots(loc)

main()
