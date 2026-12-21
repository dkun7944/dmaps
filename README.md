# DMaps

A calm maps app for iOS: Apple's map renderer with Google's place data. UIKit only, no third-party
dependencies. Shares DMail's design system (`DMaps/Design/` is copied from `still-mail/DMail/Design/`).

- **Search what's on screen**: a search only returns places inside the visible map (Places API (New)
  Text Search with a `locationRestriction` rectangle), because in NYC you usually search a few blocks.
  Move the map and "Search this area" appears.
- **Results sheet** over the map (never dims it): rating, price, category, open/closed and walking time,
  with a photo thumbnail. Tap a row or a pin to open the place.
- **Place page**: photos first, then Directions (Apple Maps subway/walk/drive, or Google Maps), Save,
  Call, Website, hours (today in bold), address (tap to copy) and reviews.
- **Saved places** stay on this phone only (`favorites.json` in Application Support) and show as amber
  star pins when you're not searching.
- **Map styles**: Muted (default), Standard and Satellite. Apple's subway and bus stops stay on the map.
  Every other place comes from Google.

## Run it

```sh
brew install xcodegen
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig   # then add your key (below)
xcodegen generate && open DMaps.xcodeproj
```

With no key, the app runs on invented sample places in the East Village.

### Google key (one-time)

1. In https://console.cloud.google.com, open your project, then **APIs & Services → Library →
   Places API (New) → Enable**.
2. **Credentials → Create credentials → API key**. Restrict it to **iOS apps** with bundle ID
   `com.codalabs.dmaps`, and to the **Places API (New)**.
3. Put it in `Config/Secrets.xcconfig`: `GOOGLE_PLACES_API_KEY = AIza...`

### Cost

A search uses the Text Search Enterprise tier, opening a place uses Place Details with reviews, and each
photo shown is one Place Photos call. Photos are cached on disk, so places you reopen cost nothing.
Check current prices and the monthly free usage at https://developers.google.com/maps/billing-and-pricing/pricing.

## Layout

| Path | What |
|---|---|
| `Design/` | DMail's theme tokens and components (top bar, frosted capsules, menus, toasts, search field) |
| `Places/` | `Place` model, `PlacesAPI` (REST client), `PhotoCache` |
| `Storage/` | `Favorites` |
| `UI/Map/` | Map screen, pins, recent searches |
| `UI/Results/` | Bottom sheet and the results list |
| `UI/Place/` | Place page, photo strip, full-screen photo viewer |
| `Demo/` | Sample places for running without a key |
| `scripts/shots.sh` | Screenshots on sample data in a "DMapsShots" simulator (`map results:coffee place:pizza photos:coffee saved`) |
| `scripts/device.sh` | Builds, installs and launches on the connected iPhone |

## Checking how it moves

Debug builds only, in the "DMapsShots" simulator. `DMAPS_HUD=1` puts a millisecond clock in the corner
of the screen and writes `Documents/hitches.log`: every missed refresh, touch and marked step, by that
clock.

| Script | What |
|---|---|
| `scripts/record-flow.sh <Class/test> <outdir>` | Screen recording of a `DMapsUITests/FlowUITests` flow driven with real touches (search, a place, back, pins, sheet drags, panning) |
| `scripts/record-app.sh <outdir> <seconds> DMAPS_SCREEN=zoom` | Screen recording of the app moving its own map (`zoom`, `pan`, `roam`, `tour`) |
| `scripts/cut.sh <outdir> clock [seconds]` | Writes `clock.png`: what the app's clock reads that many seconds into the recording (20 if not given). The offset below is those seconds minus that reading. Read it near the stretch you want: the offset is not the same all the way through a recording (it has moved by almost a second within one) |
| `scripts/cut.sh <outdir> <offset> <name> <from ms> <to ms>` | Contact sheets of every frame in a stretch of a recording, by the clock in the frames, to look at an animation frame by frame (`--every 2` or `--fps 30` for longer stretches, `--crop x:y:w:h` for a close-up) |
| `scripts/profile-flow.sh <Class/test> <outdir>` | Time Profiler trace of a flow in the simulator, exported as `tp.xml` |
| `scripts/stacks.sh <outdir> <seconds \| Class/test> [DMAPS_SCREEN=tour …]` | Runs the app with its own main-thread sampler on (`DMAPS_STACKS=1`) and brings back what it caught: on the phone with `DEV=<CoreDevice id>` set, otherwise in the simulator |
| `scripts/stacks.py <outdir>` | Where the main thread was busy for 12 ms or more, beside the marks of the hitch log. `--tree <from ms> <to ms>` gives the call tree for a stretch |

The recordings are only good read from their start, which is what `cut.sh` does. A seek into one (`ffmpeg -ss`
before `-i`) comes back with frames missing or out of order wherever the screen was moving.

The sampler (`DMaps/Debug/MainSampler.swift`) is there because Instruments could not hold a recording
from the phone (Xcode 26.3 with iOS 27.2: the device drops out after a second). A thread in the app
stops the main thread a thousand times a second and writes down its call stack. Unlike a CPU profile it
also catches the main thread waiting on something else (a screenshot from the render server, a frame
of the map), which on the phone is a good part of every stall. It costs about a fifth more time in
the busy stretches, so compare runs with it on, and read the hitch log of a run without it for the
real lengths.

## Not yet

Subway routes drawn on the map (MapKit has no public transit routing; would need MTA GTFS data),
autocomplete while typing, iCloud sync for saved places, lists/tags for saved places.
