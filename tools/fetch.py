#!/usr/bin/env python3
"""Downloads the raw inputs for the ticket-risk layer into tools/data/.

  signs.csv          every street cleaning sign (NYC DOT)
  signs-all.csv      the position of every parking sign
  centerline.csv     the city's street centerlines (names and geometry)
  tickets-<id>.csv   every street cleaning ticket (violation code 21) per fiscal year
"""
import os, subprocess, sys, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")
BASE = "https://data.cityofnewyork.us/resource"
PAGE = 250_000

def page(dataset, params, path):
    url = f"{BASE}/{dataset}.csv?" + urllib.parse.urlencode(params)
    subprocess.run(["curl", "-sS", "--fail", "--retry", "4", "--max-time", "900", "-o", path, url], check=True)
    with open(path, "rb") as f:
        return sum(1 for _ in f) - 1

def download(dataset, select, where, order, out, group=None):
    if os.path.exists(out):
        print("have", out); return
    offset, parts = 0, []
    while True:
        part = f"{out}.part{len(parts)}"
        params = {"$select": select, "$where": where, "$order": order, "$limit": PAGE, "$offset": offset}
        if group: params["$group"] = group
        rows = page(dataset, params, part)
        parts.append(part)
        print(f"{os.path.basename(out)}: {offset + rows:,} rows", flush=True)
        if rows < PAGE: break
        offset += PAGE
    with open(out + ".tmp", "wb") as dst:
        for i, part in enumerate(parts):
            with open(part, "rb") as src:
                if i: src.readline()
                dst.write(src.read())
            os.remove(part)
    os.rename(out + ".tmp", out)

os.makedirs(DATA, exist_ok=True)
download("nfid-uabd",
         "borough,on_street,from_street,to_street,side_of_street,sign_description,sign_x_coord,sign_y_coord",
         "sign_description like '%BROOM%'", "order_number,sign_x_coord,sign_y_coord",
         os.path.join(DATA, "signs.csv"))
# Every parking sign, position only: used to trace each block side's full curb line.
download("nfid-uabd", "borough,on_street,from_street,to_street,side_of_street,sign_x_coord,sign_y_coord",
         "sign_x_coord is not null", "order_number,sign_x_coord,sign_y_coord",
         os.path.join(DATA, "signs-all.csv"))
# Street centerlines: places the block sides whose signs are listed without a position.
download("inkn-q76z", "boroughcode,full_street_name,the_geom", "full_street_name is not null", "objectid",
         os.path.join(DATA, "centerline.csv"))
for dataset in sys.argv[1:] or ["9mwx-gamw", "pvqr-7yc4"]:
    download(dataset,
             "summons_number,violation_county,street_code1,street_code2,street_code3,issue_date,violation_time,street_name",
             "violation_code='21'", "summons_number",
             os.path.join(DATA, f"tickets-{dataset}.csv"))
    # Other ticket types, already counted per block by the city's server (see TYPES in build_risk.py).
    block = "violation_code,violation_county,street_code1,street_code2,street_code3"
    download(dataset, block + ",count(*) as n",
             "violation_code in ('10','13','14','16','17','18','19','40','37','38','46') "
             "and issue_date between '2025-07-01T00:00:00' and '2026-11-30T23:59:59'",
             block, os.path.join(DATA, f"counts-{dataset}.csv"), group=block)
