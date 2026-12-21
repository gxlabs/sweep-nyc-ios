# Sweep NYC

Alternate side parking for New York City drivers, for iPhone.

- Drop a pin where you parked and see the street cleaning rule for that side of the block.
- Reminders the evening before and before cleaning starts, skipping suspended days.
- Alerts when the city records a ticket, boot or tow for a license plate you watch.
- A ticket risk map for every block, built from the city's own records.

Free, with no account and no backend: the app talks directly to NYC Open Data, nyc.gov and Apple Maps, and keeps your parking spot and plates on your phone. See the [privacy policy](https://www.gxlabs.co/sweep-nyc/privacy-policy).

Sweep NYC is not affiliated with the City of New York.

## Building

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

    xcodegen generate
    open Sweep.xcodeproj

Set your own `DEVELOPMENT_TEAM` and bundle identifier in `project.yml` to run on a device.

## Data

`Sweep/Resources/sweep.gpkg` is a GeoPackage of block sides with their street cleaning rules and ticket rates. It is built from NYC Open Data:

    python3 tools/fetch.py        # downloads signs and tickets into tools/data (large)
    python3 tools/build_risk.py   # writes Sweep/Resources/sweep.gpkg and data.json

`tools/make_icon.swift` draws the app icon and `tools/make_screenshots.py` composes the App Store screenshots in `appstore/`.

## License

Source available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md): you may read, change and share this code for noncommercial purposes only. It may not be sold or used to make money.

Required Notice: Copyright gxlabs LLC (https://www.gxlabs.co)

The name Sweep NYC and its icon are not covered by this license.

The street and ticket data comes from NYC Open Data and stays subject to the city's own terms.
