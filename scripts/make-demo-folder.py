#!/usr/bin/env python3
"""Builds a fake Downloads folder for testing and filming Tidy. Nothing outside <out> is touched.

usage: python3 scripts/make-demo-folder.py <out>
then:  TIDY_DOWNLOADS=<out>/Downloads TIDY_SCREENSHOTS=<out>/Screenshots TIDY_APPS=<out>/Applications \
       TIDY_TRASH=<out>/Trash TIDY_SUPPORT=<out>/Support ~/Applications/Tidy.app/Contents/MacOS/Tidy --open-cleanup

Big files are sparse (they report their size but use no disk). App names are invented.
"""
import os, sys, shutil, time, zlib, struct, zipfile, subprocess

out = os.path.abspath(sys.argv[1])
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
dl = os.path.join(out, "Downloads")
# This script empties the folders it makes, so it only ever works in a folder of its own: a new or
# empty one, or one it made before (marked with .tidy-demo). Never your home folder.
MARK = os.path.join(out, ".tidy-demo")
if out in (os.path.expanduser("~"), "/") or (os.path.isdir(out) and os.listdir(out) and not os.path.exists(MARK)):
    sys.exit(f"{out} isn't empty and wasn't made by this script; pick a new folder, e.g. /tmp/tidy-demo")
os.makedirs(out, exist_ok=True)
open(MARK, "w").close()
for d in ["Downloads", "Applications", "Trash", "Support", "Screenshots"]:
    shutil.rmtree(os.path.join(out, d), ignore_errors=True)
    os.makedirs(os.path.join(out, d))

DAY = 86400
now = time.time()

SETFILE = shutil.which("SetFile")

def stamp(path, days_ago):
    t = now - days_ago * DAY
    os.utime(path, (t, t))
    if SETFILE:  # creation date too, so cards say "Downloaded Nov 19" instead of today
        subprocess.run([SETFILE, "-d", time.strftime("%m/%d/%Y %H:%M:%S", time.localtime(t)), path], check=False)

def sparse(name, size, days):
    p = os.path.join(dl, name)
    with open(p, "wb") as f:
        f.write(name.encode() * 64)
        f.truncate(size)
    stamp(p, days)

def png(path, w, h, rgb, band=None):
    raw = b""
    for y in range(h):
        row = b"\x00"
        for x in range(w):
            c = rgb
            if band and (y // band[0]) % 2 == 0 and x < w * 0.7:
                c = band[1]
            row += bytes(c)
        raw += row
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)

def pdf(path, lines, days):
    text = "BT /F1 22 Tf 72 720 Td " + " ".join(f"({l}) Tj 0 -30 Td" for l in lines) + " ET"
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            f"<< /Length {len(text)} >>\nstream\n{text}\nendstream", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    body = "%PDF-1.4\n"
    offs = []
    for i, o in enumerate(objs, 1):
        offs.append(len(body))
        body += f"{i} 0 obj\n{o}\nendobj\n"
    x = len(body)
    body += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n" + "".join(f"{o:010d} 00000 n \n" for o in offs)
    body += f"trailer << /Size {len(objs)+1} /Root 1 0 R >>\nstartxref\n{x}\n%%EOF\n"
    with open(path, "w") as f:
        f.write(body)
    stamp(path, days)

def text(name, body, days):
    p = os.path.join(dl, name)
    with open(p, "w") as f:
        f.write(body)
    stamp(p, days)

# invented apps that are "installed"
for app in ["Lumen", "Paperline", "Copperline", "Northstar"]:
    os.makedirs(os.path.join(out, "Applications", app + ".app", "Contents"))

# installers for apps already installed
sparse("Lumen-4.2.dmg", 312_400_000, 9)
sparse("Paperline-arm64.dmg", 186_200_000, 21)
sparse("Copperline-1.2.dmg", 173_000_000, 40)
sparse("Install Northstar-mac.pkg", 98_200_000, 55)
sparse("Driftwood-2.1.0-arm64.dmg", 241_200_000, 3)   # not installed: stays

# zip next to its unzipped folder
photos = os.path.join(dl, "Photos from Dana")
os.makedirs(photos)
for i, c in enumerate([(214, 160, 120), (120, 160, 214), (160, 200, 140), (230, 190, 90)]):
    png(os.path.join(photos, f"IMG_{4410+i}.png"), 120, 90, c)
with zipfile.ZipFile(os.path.join(dl, "Photos from Dana.zip"), "w") as z:
    for n in os.listdir(photos):
        z.write(os.path.join(photos, n), n)
stamp(os.path.join(dl, "Photos from Dana.zip"), 6)
sparse("Archive 3.zip", 1_100_000_000, 30)
os.makedirs(os.path.join(dl, "Archive 3"))
text("Archive 3/readme.txt", "unzipped", 30)

# downloaded more than once
for n, d in [("lease-renewal.pdf", 12), ("lease-renewal (1).pdf", 11), ("lease-renewal 2.pdf", 4)]:
    pdf(os.path.join(dl, n), ["Residential Lease Renewal", "Term: 12 months", "Signed 11/24/2026"], d)
for n, d in [("invoice-0921.pdf", 20), ("invoice-0921 (2).pdf", 19)]:
    pdf(os.path.join(dl, n), ["Invoice 0921", "Studio services", "Total $1,850.00"], d)

# unfinished download, old and big
sparse("keynote-export.mov.crdownload", 412_000_000, 5)
sparse("wedding-raw-footage.mov", 2_400_000_000, 210)

# ordinary files that just get sorted
pdf(os.path.join(dl, "offer-letter.pdf"), ["Offer Letter", "Senior Designer", "Start date: January 5"], 2)
pdf(os.path.join(dl, "boarding-pass.pdf"), ["Boarding Pass", "JFK to SFO", "Seat 14C"], 1)
pdf(os.path.join(dl, "Q4 review notes.pdf"), ["Q4 Review", "Revenue up 18%", "Next: hiring plan"], 8)
for n, c, b in [("moodboard-01.png", (232, 214, 190), (12, (190, 120, 80))), ("hero-v3.png", (30, 40, 60), (20, (70, 110, 200))),
                ("logo-final-FINAL.png", (245, 245, 245), (30, (10, 132, 255)))]:
    png(os.path.join(dl, n), 400, 300, c, b); stamp(os.path.join(dl, n), 7)
for i, n in enumerate(["Screenshot 2026-11-20 at 10.12.03 AM.png", "Screenshot 2026-11-24 at 4.41.18 PM.png"]):
    dst = os.path.join(dl, n)
    png(dst, 400, 250, (40, 40, 44), (14, (60, 60, 66)))
    stamp(dst, 8 - i * 4)
text("deploy.sh", "#!/bin/sh\nset -e\nnpm run build\nrsync -av dist/ server:/var/www\n", 15)
text("export.csv", "date,amount\n2026-11-01,1850\n2026-11-15,920\n", 10)
text("meeting-notes.md", "# Kickoff\n- scope\n- timeline\n- owners\n", 3)
sparse("podcast-ep12.mp3", 48_300_000, 14)
sparse("Inter-Variable.ttf", 812_000, 60)
sparse("product-demo.mp4", 86_500_000, 4)
sparse("brief.docx", 46_000, 9)
sparse("forecast-2027.xlsx", 31_000, 12)
print(dl)
