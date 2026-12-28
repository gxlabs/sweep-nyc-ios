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

def creative(name, size, safe, left, right, phone_w, tilt=0, text_cx=None, phone_x=None):
    """A product page header or search result asset, at Apple's sizes. The icon, name and
    lines sit inside a centred `safe` box, since the asset crops differently on every device;
    the phones fill the flanks, which may be cropped."""
    w, h = size
    canvas = Image.new("RGB", size, NAVY)
    draw = ImageDraw.Draw(canvas)
    k = safe[0] / 1646
    title, line, free = font(int(190 * k), b"Heavy"), font(int(84 * k), b"Medium"), font(int(72 * k), b"Semibold")
    icon_side = int(230 * k)
    lines = ["Street cleaning reminders and", "ticket alerts for New York City."]
    block = icon_side + 70 * k + 2 * 112 * k + 40 * k + 80 * k + 50 * k + 50 * k
    y = (h - block) / 2
    name_w = draw.textlength("Sweep NYC", font=title)
    cx = text_cx or w / 2      # centre of the words
    x = cx - (icon_side + 50 * k + name_w) / 2
    icon = Image.open(ICON).convert("RGB").resize((icon_side, icon_side), Image.LANCZOS)
    canvas.paste(icon, (int(x), int(y)), rounded(icon, int(52 * k)))
    draw.text((x + icon_side + 50 * k, y + icon_side / 2), "Sweep NYC", font=title, fill=WHITE, anchor="lm")
    y += icon_side + 70 * k
    for text in lines:
        draw.text((cx, y), text, font=line, fill=SOFT, anchor="mt"); y += 112 * k
    draw.text((cx, y + 40 * k), "Free. No account. No data collected.", font=free, fill=WHITE, anchor="mt")
    draw.text((cx, y + 40 * k + 80 * k + 50 * k), "Unofficial app. Not affiliated with the City of New York.", font=font(int(46 * k), b"Medium"), fill=SOFT, anchor="mt")
    flank = (w - safe[0]) / 2
    for shots, x0 in ((left, 0), (right, w - flank)):
        gap = (flank - len(shots) * phone_w) / (len(shots) + 1)
        for n, shot in (list(enumerate(shots)) if x0 == 0 else list(enumerate(shots))[::-1]):  # inner phone on top
            screen = Image.open(os.path.join(RAW, shot)).convert("RGB")
            screen = screen.resize((phone_w, int(phone_w * screen.height / screen.width)), Image.LANCZOS)
            px, top = int(x0 + gap + n * (phone_w + gap)), (h - screen.height) // 2 + (70 if n % 2 else -70) * (len(shots) > 1)
            r = int(phone_w * 0.128)
            phone = rounded(Image.new("RGB", (screen.width + 24, screen.height + 24), (58, 70, 92)), r)
            phone.paste(screen, (12, 12), rounded(screen, r - 10))
            if tilt:
                # Tilted phones lean in towards the words and run off the outer edge.
                phone = phone.rotate(tilt if x0 == 0 else -tilt, expand=True, resample=Image.BICUBIC)
                out = -1 if x0 == 0 else 1
                cx = x0 + flank * (n + 0.5) / len(shots) + out * 0.02 * flank
                rise = (1 if (n % 2) == (x0 == 0) else -1) * 0.05 * h * (len(shots) > 1)
                px, top = int(cx - phone.width / 2), int((h - phone.height) / 2 + 0.025 * h + rise)
            elif phone_x is not None:
                px, top = phone_x, (h - phone.height) // 2      # one straight phone at a set place
            else:
                px, top = px - 12, top - 12
            canvas.paste(phone, (px, top), phone)
    canvas.save(os.path.join(OUT, name))

framed("2-move-your-car.png", "Know when to move", "No ticket, no problem", "parked.png")
free_panel("1-free-private.png")
framed("3-block-history.png", "View ticket history", "By season and ticket type", "expanded.png")
framed("4-areas.png", "Compare neighborhoods", "Zoom out to see ticket risk by area", "zoomed-out.png")
framed("5-schedule.png", "Holidays handled", "Reminders skip suspended days", "schedule.png")
framed("6-reminders.png", "Choose your reminders", "The evening before and the morning of", "settings.png")
creative("header-3840x1646.png", (3840, 1646), (1646, 661), ["parked.png"], ["tickets.png"], 880, tilt=-9)
creative("search-3840x2560.png", (3840, 2560), (2168, 1030), ["parked.png"], [], 1090, text_cx=2640, phone_x=250)
