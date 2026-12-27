# Sweep NYC (iOS)

The Xcode project is generated: after changing `project.yml`, run `xcodegen generate`.

Unit tests (the UI tests are slow and not needed for most changes):

    xcodebuild test -scheme Sweep -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath DerivedData -only-testing:SweepTests

## App Store Connect

The scripts in `tools/` talk to the App Store Connect API. Run them with `tools/.venv/bin/python`.

- `tools/state.py`: read-only status (version state, attached build, newest builds, review submissions).
- `tools/submit.py <build>`: waits for the build to process, pulls whatever is waiting for review, attaches the build and submits it.
- `tools/submit.py --pull`: only pulls the waiting submission from review.
- `tools/asc.py`: listing text, review notes and screenshots (`--only-screenshots` leaves the text alone). Submits nothing.

Credentials are in `.asc.env` at the top of the repo (git-ignored): `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH`, read by `tools/asc_auth.py`. Never print or commit these values, and don't echo the file. If `.asc.env` is missing, ask Glen for the issuer id; the key file is in `~/.appstoreconnect/`.

If `tools/.venv` is missing:

    python3 -m venv tools/.venv && tools/.venv/bin/pip install httpx pyjwt cryptography

### Upload and submit a build

Uploading and submitting are outward-facing: do them only when Glen asks.

1. Run the unit tests, then commit and push to `main`: every submitted build is made from pushed code. Glen asked for this on 2026-12-27; no need to ask again each time.
2. Archive and upload. The upload signs in with the Xcode account, not the API key, and Apple assigns the build number (`manageAppVersionAndBuildNumber` in `build/ExportOptions.plist`), so the archive always says build 1.

       xcodebuild archive -scheme Sweep -configuration Release -destination 'generic/platform=iOS' -archivePath build/Sweep.xcarchive -derivedDataPath DerivedData -allowProvisioningUpdates
       xcodebuild -exportArchive -archivePath build/Sweep.xcarchive -exportOptionsPlist build/ExportOptions.plist -exportPath build/export -allowProvisioningUpdates

   Look for `Upload succeeded`. `build/` is git-ignored; if `ExportOptions.plist` is gone, recreate it with method `app-store-connect`, destination `upload`, team `57MXTRM398`, automatic signing and `manageAppVersionAndBuildNumber` true.
3. Find the new build number: `tools/.venv/bin/python tools/state.py` lists the newest builds first (it may say `PROCESSING` for a few minutes).
4. Submit it: `tools/.venv/bin/python tools/submit.py <build>`. It ends with `final state: WAITING_FOR_REVIEW`. Right after attaching a build Apple can answer 409 "not ready to be submitted yet"; the script retries for several minutes.
5. Confirm with `tools/state.py`.

Screenshots are uploaded separately with `tools/asc.py --only-screenshots`, while the version is editable (after a pull, before submitting).
