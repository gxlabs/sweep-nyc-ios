# Sweep NYC (iOS)

@~/Code/gxlabs-app-kit/CLAUDE.md

Everything in the kit's file above applies here, except where this file says otherwise. The build number is assigned by Apple on upload, so there is no `Version.xcconfig` and `appkit version stamp` doesn't apply.

The Xcode project is generated: after changing `project.yml`, run `xcodegen generate`.

Unit tests (the UI tests are slow and not needed for most changes):

    xcodebuild test -scheme Sweep -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath DerivedData -only-testing:SweepTests

## App Store Connect

Status, screenshot upload and submitting go through the shared kit's `appkit asc`
(see the kit's file above), configured by `appkit.toml`:

- `appkit asc state`: read-only status (version state, attached build, newest builds, review submissions).
- `appkit asc submit <build>`: waits for the build to process, pulls whatever is waiting for review, attaches the build and submits it.
- `appkit asc pull`: only pulls the waiting submission from review.
- `appkit asc screenshots`: replaces the 6.9-inch set with the numbered frames in `appstore/` (`--dry-run` to see what it would do).

The listing text, review notes, categories, price and age rating are Sweep's own, in `tools/asc.py` (run with `tools/.venv/bin/python`; it submits nothing). Don't use its `--screenshots` flags: use `appkit asc screenshots`.

Credentials are in `.asc.env` at the top of the repo (git-ignored) or `~/.appstoreconnect/asc.env`: `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH`, read by the kit and by `tools/asc_auth.py`. Never print or commit these values, and don't echo the file. If both are missing, ask Glen for the issuer id; the key file is in `~/.appstoreconnect/`.

If `tools/.venv` is missing (for `tools/asc.py` and the data scripts):

    python3 -m venv tools/.venv && tools/.venv/bin/pip install httpx pyjwt cryptography

The frames in `appstore/` are built by `tools/make_screenshots.py` from raw simulator screenshots. It is Sweep's own layout (navy, with the green "free" panel), not the kit's composer.

### Upload and submit a build

Uploading and submitting are outward-facing: do them only when Glen asks.

1. Run the unit tests, then commit and push to `main`: every submitted build is made from pushed code. Glen asked for this on 2026-12-27; no need to ask again each time.
2. Archive and upload. The upload signs in with the Xcode account, not the API key, and Apple assigns the build number (`manageAppVersionAndBuildNumber` in `build/ExportOptions.plist`), so the archive always says build 1.

       xcodebuild archive -scheme Sweep -configuration Release -destination 'generic/platform=iOS' -archivePath build/Sweep.xcarchive -derivedDataPath DerivedData -allowProvisioningUpdates
       xcodebuild -exportArchive -archivePath build/Sweep.xcarchive -exportOptionsPlist build/ExportOptions.plist -exportPath build/export -allowProvisioningUpdates

   Look for `Upload succeeded`. `build/` is git-ignored; if `ExportOptions.plist` is gone, recreate it with method `app-store-connect`, destination `upload`, team `57MXTRM398`, automatic signing and `manageAppVersionAndBuildNumber` true.
3. Find the new build number: `appkit asc state` lists the newest builds first (it may say `PROCESSING` for a few minutes).
4. Submit it: `appkit asc submit <build>`. It ends with `final state: WAITING_FOR_REVIEW`. Right after attaching a build Apple can answer 409 "not ready to be submitted yet"; the script retries for several minutes.
5. Confirm with `appkit asc state`.

Screenshots are uploaded separately with `appkit asc screenshots`, while the version is editable (after a pull, before submitting).
