#!/usr/bin/env python3
"""Builds the App Store screenshots and the website header from raw simulator screenshots.

usage: make_screenshots.py <folder of raw 1320x2868 screenshots> <output folder>
"""
import sys, os
from PIL import Image, ImageDraw, ImageFont

RAW, OUT = sys.argv[1], sys.argv[2]
ICON = os.path.join(os.path.dirname(__file__), "../Sweep/Assets.xcassets/AppIcon.appiconset/icon.png")
W, H = 1320, 2868
NAVY, RED, WHITE, SOFT = (16, 28, 48), (217, 48, 48), (255, 255, 255), (190, 203, 222)
GREEN = (0, 122, 77)      # the green of a parking sign: the good-news panel

def font(size, weight=b"Bold"):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    f.set_variation_by_name(weight)
    return f

def rounded(image, radius):
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, *image.size), radius, fill=255)
    out = image.convert("RGBA"); out.putalpha(mask)
    return out

def wrap(draw, text, f, width):
    lines, line = [], ""
    for word in text.split():
        trial = (line + " " + word).strip()
        if draw.textlength(trial, font=f) <= width: line = trial
        else: lines.append(line); line = word
    return lines + [line]

def centred(draw, lines, f, y, fill, gap=1.16, width=W):
    for line in lines:
        draw.text(((width - draw.textlength(line, font=f)) / 2, y), line, font=f, fill=fill)
        y += f.size * gap
    return y

def framed(name, headline, sub, shot):
    canvas = Image.new("RGB", (W, H), NAVY)
    draw = ImageDraw.Draw(canvas)
    big, small = font(104), font(50, b"Medium")
    y = centred(draw, wrap(draw, headline, big, W - 140), big, 120, WHITE)
    y = centred(draw, wrap(draw, sub, small, W - 200), small, y + 22, SOFT, gap=1.25)
    top = int(y + 60)
    screen = Image.open(os.path.join(RAW, shot)).convert("RGB")
    height = H - top - 0
    scale = min(1060 / screen.width, 1.0)
    screen = screen.resize((int(screen.width * scale), int(screen.height * scale)), Image.LANCZOS)
    x = (W - screen.width) // 2
    # A thin light bezel; the phone runs off the bottom edge.
    bezel = Image.new("RGB", (screen.width + 28, screen.height + 28), (58, 70, 92))
    canvas.paste(bezel, (x - 14, top - 14), rounded(bezel, 96))
    canvas.paste(screen, (x, top), rounded(screen, 84))
    canvas.save(os.path.join(OUT, name))

def free_panel(name):
    canvas = Image.new("RGB", (W, H), GREEN)
    draw = ImageDraw.Draw(canvas)
    icon = Image.open(ICON).convert("RGB").resize((360, 360), Image.LANCZOS)
    ring = Image.new("RGB", (392, 392), WHITE)
    canvas.paste(ring, ((W - 392) // 2, 560), rounded(ring, 96))
    canvas.paste(icon, ((W - 360) // 2, 576), rounded(icon, 82))
    big = font(132, b"Heavy")
    y = centred(draw, ["Free.", "No account.", "No data collected."], big, 1070, WHITE, gap=1.14)
    body, y = font(56, b"Medium"), y + 110
    points = ["Built on NYC's free public data, so it's free",
              "No sign-up, no ads, no tracking",
              "Your parking spot and plates stay on your iPhone",
              "Reminders are made on your phone, not a server"]
    for point in points:
        lines = wrap(draw, point, body, W - 380)
        draw.ellipse((150, y + 18, 186, y + 54), fill=WHITE)
        for line in lines:
            draw.text((230, y), line, font=body, fill=WHITE); y += 72
        y += 46
    canvas.save(os.path.join(OUT, name))

def header(name):
    w, h = 1920, 823
    canvas = Image.new("RGB", (w, h), NAVY)
    draw = ImageDraw.Draw(canvas)
    icon = Image.open(ICON).convert("RGB").resize((150, 150), Image.LANCZOS)
    canvas.paste(icon, (120, 170), rounded(icon, 34))
    draw.text((300, 176), "Sweep NYC", font=font(112, b"Heavy"), fill=WHITE)
    y = 380
    for line in ["Street cleaning reminders and", "ticket alerts for New York City."]:
        draw.text((120, y), line, font=font(58, b"Medium"), fill=SOFT); y += 76
    draw.text((120, y + 34), "Free. No account. No data collected.", font=font(46, b"Semibold"), fill=WHITE)
    for i, shot in enumerate(["parked.png", "map.png", "expanded.png"]):
        screen = Image.open(os.path.join(RAW, shot)).convert("RGB")
        screen = screen.resize((250, int(250 * screen.height / screen.width)), Image.LANCZOS)
        x, top = 1060 + i * 280, 110 + (i % 2) * 70
        bezel = Image.new("RGB", (screen.width + 12, screen.height + 12), (58, 70, 92))
        canvas.paste(bezel, (x - 6, top - 6), rounded(bezel, 28))
        canvas.paste(screen, (x, top), rounded(screen, 24))
    canvas.save(os.path.join(OUT, name), quality=90)

framed("1-move-your-car.png", "Know when to move your car", "Street cleaning rules for the exact side of the block you parked on", "parked.png")
framed("2-ticket-risk.png", "See where tickets get written", "Ticket risk for every block, from the city's own records", "map.png")
free_panel("3-free-private.png")
framed("4-block-history.png", "Ticket history for your block", "By season and by ticket type", "expanded.png")
framed("5-schedule.png", "Holidays already handled", "Reminders skip the days alternate side parking is suspended", "schedule.png")
framed("6-reminders.png", "Reminders that fit your routine", "The evening before, and before cleaning starts", "settings.png")
header("header.jpg")
