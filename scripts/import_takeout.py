#!/usr/bin/env python3
"""Turn a Google Takeout export of Maps saved lists into DMaps' bundled import file.

    python3 -I scripts/import_takeout.py <unzipped Takeout folder>

Each saved row's URL ends in a feature id like 0x89c2599d5ddb6207:0x21b043bdb2397097. Those two
numbers are exactly what a Places API "ChIJ…" place id encodes, so every place is looked up by id:
no name guessing. Writes DMaps/Resources/Imported/google-saved.json (gitignored: it's personal).
"""
import base64, csv, json, os, re, struct, sys, time, urllib.request, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "DMaps/Resources/Imported/google-saved.json")
FIELDS = ",".join([
    "id", "displayName", "location", "primaryType", "types", "formattedAddress", "shortFormattedAddress",
    "primaryTypeDisplayName", "rating", "userRatingCount", "priceLevel", "currentOpeningHours", "photos",
    "googleMapsUri", "regularOpeningHours", "nationalPhoneNumber", "websiteUri", "editorialSummary",
    "servesCoffee", "servesCocktails", "servesWine", "servesBeer", "servesDessert", "servesBreakfast",
    "servesBrunch", "servesVegetarianFood", "servesDinner", "servesLunch", "businessStatus",
])
# Takeout file name → the list name Google Maps shows.
LIST_NAMES = {"Default list": "Saved places", "Favorite places": "Favorites", "Want to go": "Want to go"}
SKIP = {"Images"}


def api_key():
    for line in open(os.path.join(ROOT, "Config/Secrets.xcconfig")):
        m = re.match(r"\s*GOOGLE_PLACES_API_KEY\s*=\s*(\S+)", line)
        if m: return m.group(1)
    sys.exit("No GOOGLE_PLACES_API_KEY in Config/Secrets.xcconfig")


def place_id(url):
    """0xAAAA:0xBBBB → ChIJ… (protobuf: field 1 fixed64 AAAA, field 2 fixed64 BBBB, base64url)."""
    m = re.search(r"!1s(0x[0-9a-f]+):(0x[0-9a-f]+)", url)
    if not m: return None
    a, b = int(m.group(1), 16), int(m.group(2), 16)
    raw = b"\x0a\x12" + b"\x09" + struct.pack("<Q", a) + b"\x11" + struct.pack("<Q", b)
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def details(pid, key):
    req = urllib.request.Request(f"https://places.googleapis.com/v1/places/{pid}", headers={
        "X-Goog-Api-Key": key, "X-Goog-FieldMask": FIELDS, "X-Ios-Bundle-Identifier": "com.codalabs.dmaps"})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=20) as r: return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 503) and attempt < 2: time.sleep(2 ** attempt); continue
            return {"error": f"{e.code} {e.read()[:200].decode(errors='replace')}"}
        except Exception as e:
            if attempt == 2: return {"error": str(e)}
            time.sleep(1)


def main(takeout):
    saved_dir = os.path.join(takeout, "Saved")
    rows = {}  # place id → {lists, note, title, url}
    for fn in sorted(os.listdir(saved_dir)):
        base, ext = os.path.splitext(fn)
        if ext != ".csv" or base in SKIP: continue
        list_name = LIST_NAMES.get(base, base)
        with open(os.path.join(saved_dir, fn), newline="", encoding="utf-8") as f:
            for r in csv.DictReader(f):
                url, title = (r.get("URL") or "").strip(), (r.get("Title") or "").strip()
                pid = place_id(url)
                if not pid: continue
                e = rows.setdefault(pid, {"lists": [], "note": "", "title": title, "url": url})
                if list_name not in e["lists"]: e["lists"].append(list_name)
                note = (r.get("Note") or r.get("Comment") or "").strip()
                if note and not e["note"]: e["note"] = note
    key = api_key()
    out, failed = [], []
    for i, (pid, e) in enumerate(rows.items(), 1):
        g = details(pid, key)
        if "error" in g or "id" not in g:
            failed.append((e["title"], g.get("error", "no id")))
        else:
            out.append({"lists": e["lists"], "note": e["note"] or None, "google": g})
        if i % 25 == 0: print(f"  {i}/{len(rows)}", flush=True)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f: json.dump(out, f, ensure_ascii=False)
    print(f"{len(rows)} unique places, {len(out)} imported, {len(failed)} failed → {os.path.relpath(OUT, ROOT)}")
    for t, err in failed: print(f"  ✗ {t}: {err}")


if __name__ == "__main__":
    main(sys.argv[1])
