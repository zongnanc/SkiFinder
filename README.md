<p align="center">
  <img src="screenshots/app-icon.png" width="120" alt="SkiFinder icon">
</p>

<h1 align="center">SkiFinder</h1>

<p align="center">
  Find the ski resorts closest to you, see which ones are on the Ikon or Epic Pass,<br>
  and check 14 days of snow before you drive.<br>
  Native SwiftUI app for <b>macOS</b>, <b>iPhone</b>, <b>Apple Watch</b> and a <b>Home Screen widget</b>.
</p>

<p align="center">
  <img src="screenshots/mac-list-quality.jpg" width="760" alt="SkiFinder on the Mac">
</p>

## Features

- **Nearest resorts first.** Uses your location to rank 441 ski resorts by distance (423 in the US and Canada, plus a few worldwide).
- **Search.** On the Mac and iPhone, search every resort in the list by name, state or country. It works together with the pass filter.
- **Resort maps.** Every resort in the list has an interactive map of its runs and lifts, on the iPhone and the Mac. Elevation lines show how high you are (every 100 ft or 25 m, with labels), and tapping a run or lift shows its top, bottom and drop. The background is the real terrain from Apple's aerial photos, turned snowy white with the trees and ridges still showing. Pan, zoom, and tap a run or lift for its name and rating. The runs and lifts are stored in the app, so they show without a signal. On the iPhone the map opens as a 3D model of the mountain, built from the same elevation data but drawn 1.5 to 2.6 times taller so slopes stand out (the elevation numbers stay real), and ends half a mile around the runs and lifts: turn it with two fingers, slide both up or down to tilt it, or tap 2D for the flat map. From 5 PM to 7 AM on the resort's own clock the map turns dark, with lights at the lodges and lift stations. Small trees stand where the aerial photo shows forest (so they need a signal), runs are smooth snow, and terrain parks get a few jumps, rails and boxes. Small chairs, gondola cabins and trams move along the lifts. Magic carpets are belts on the snow that slide uphill. Small lodges mark restaurants, cafés and bars near the runs; tap one for its name.
- **Ski tracker (iPhone).** Marks your position on the resort map as you ski, with your speed and elevation. Its tab opens the map of a resort within 0.5 miles, with a Start button that turns into Stop. The map fills the whole screen, behind a see-through title and bottom bar. It runs only when you've started it *and* you're inside a ski resort (within about 500 m of a run or lift). Before you start, the map is only snow: Start draws the runs, lifts, names and friends on it in patches, and Stop wipes them off again. The map zooms in close and follows you; move it by hand and it returns to you after 5 seconds. You and your friends are round pictures that ski or snowboard in 3D, hang from the lift line, and land upside down in the snow when you stop. The map shows this hour's temperature, wind, snow and rain in small text at the top left. When the forecast has snow or rain, flakes or raindrops fall over the 3D map, more of them the heavier it is, and blown along by the wind. When it's mixed, it's both. It starts while SkiFinder is open, then carries on with the phone in your pocket and stops when you leave.
- **Day and night (iPhone).** The app is white by day and black from 5 PM to 7 AM, by the clock where you are. Hold the three lines at the bottom and choose Day and night to keep the app and its maps always light or always dark.
- **IKON and EPIC badges.** Resorts on the 2026/27 Ikon Pass and Epic Pass are marked. A filter shows all resorts, or only Ikon or only Epic ones.
- **14-day snow forecast.** Every row shows each day's weather and new snow. Open a resort for temperature, chance of precipitation, wind, gusts and base depth.
- **Snow quality colors.** All the apps use the same scale: 🟣 Powder (6"+ fresh), 🟢 Good, 🟠 Fair, 🔴 Thin base.
- **Menu bar panel (Mac).** Click the mountain icon at the top of the screen for your 8 nearest resorts, without opening a window.
- **iPhone app.** Each row shows one week, and you swipe sideways for the next. Tap a resort for the full forecast. Pull down to refresh.
- **Home Screen widget.** Your 5 nearest resorts with a week of color-coded snowfall. Comes in medium and large, and works in a Smart Stack.
- **Apple Watch.** Nearest resorts, today's weather and the 14-day snow total, right on your wrist.
- **Apple Maps or Google Maps.** Open any resort in either one, and pick which one is your default.
- **Miles or kilometers,** inches or centimeters.

## Screenshots

| iPhone | Resort map and ski tracker | Epic filter | Forecast | Widget | Watch |
|:---:|:---:|:---:|:---:|:---:|:---:|
| <img src="screenshots/iphone-list-quality.png" width="170"> | <img src="screenshots/iphone-trail-map.png" width="170"> | <img src="screenshots/iphone-epic.png" width="170"> | <img src="screenshots/iphone-forecast.png" width="170"> | <img src="screenshots/iphone-widget-quality.png" width="170"> | <img src="screenshots/watch-list.png" width="150"> |

| Mac menu bar panel | Mac forecast window |
|:---:|:---:|
| <img src="screenshots/menu-bar-panel.jpg" width="360"> | <img src="screenshots/forecast-window.jpg" width="460"> |

## Build and run

Requirements: Xcode 16 or newer, macOS 13+, iOS 17+, watchOS 10+.

1. Open `SkiFinder.xcodeproj`.
2. Choose a scheme: **SkiFinder** for the Mac, or **SkiFinderiOS** for the iPhone app (it includes the Watch app and the widget).
3. For a real device, select your team under *Signing & Capabilities* for each target, and change the bundle IDs to your own.
4. Press ⌘R, and allow location access when asked.

To build the Mac app from Terminal:

```bash
xcodebuild -project SkiFinder.xcodeproj -scheme SkiFinder -configuration Debug \
  -derivedDataPath ~/Library/Developer/Xcode/DerivedData/SkiFinder-cli build
```

> If the project is in an iCloud-synced folder (like Desktop), build to a DerivedData path outside it, or code signing fails.

## Project layout

| Folder | What's inside |
|---|---|
| `SkiFinder/` | Mac app, plus code shared by all targets: `Resort.swift`, `LocationManager.swift`, `Forecast.swift`, the resort map files, `resorts.json`, `ResortMaps/` |
| `SkiFinderiOS/` | iPhone app |
| `SkiFinderWatch/` | Apple Watch app |
| `SkiFinderWidget/` | Home Screen widget |
| `tools/` | Scripts that build the resort list, build the resort maps, tag Ikon resorts and draw the icon |

## Data and credits

- **Resorts:** from [OpenSkiMap](https://openskimap.org), © OpenStreetMap contributors (ODbL). `tools/filter_resorts.py` keeps only public areas that have a chairlift or gondola and at least 100 m of vertical, and it merges areas that belong to one resort. You can load your own list in the Mac app with **Import List…**.
- **Resort maps:** runs and lifts from [OpenSkiMap](https://openskimap.org), © OpenStreetMap contributors. `tools/build_food.py` then adds the restaurants, straight from OpenStreetMap. The files in `SkiFinder/ResortMaps` are made by `tools/build_maps.py` and are under the [ODbL](https://opendatacommons.org/licenses/odbl/). They don't show closures or hazards, so follow the resort's signs and ski patrol.
- **Ikon Pass list:** taken from ikonpass.com (2026/27 season) by `tools/tag_ikon.py`.
- **Epic Pass list:** the 2026/27 North American roster as listed by [ZRankings](https://www.zrankings.com/epic-pass) (checked against epicpass.com), plus Vail-owned Perisher, set by `tools/tag_epic.py`. Some Canadian Epic resorts are limited to 7 days, and overseas partner resorts aren't marked yet.
- Check pass access, limits and blackout dates with Ikon or Epic before you plan a trip.
- **Weather:** [Open-Meteo](https://open-meteo.com) (CC BY 4.0), free with no API key. Snow depth is a model estimate near the base, so it can differ from what the resort reports. Days 8 to 14 are much less certain.
- Distances are straight-line, not driving distance.

SkiFinder isn't affiliated with Ikon Pass, Alterra Mountain Company, Epic Pass, Vail Resorts or any resort.

### Terrain height credits

The elevation lines are built by `tools/build_elevation.py` from [Mapzen Terrain Tiles](https://registry.opendata.aws/terrain-tiles/), which combine:

- ArcticDEM terrain data: DEM(s) were created from DigitalGlobe, Inc., imagery and funded under National Science Foundation awards 1043681, 1559691, and 1542736
- Australia terrain data © Commonwealth of Australia (Geoscience Australia) 2017
- Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich
- Canada terrain data contains information licensed under the Open Government Licence – Canada
- Europe terrain data produced using Copernicus data and information funded by the European Union - EU-DEM layers
- Global ETOPO1 terrain data U.S. National Oceanic and Atmospheric Administration
- Mexico terrain data source: INEGI, Continental relief, 2016
- New Zealand terrain data Copyright 2011 Crown copyright (c) Land Information New Zealand and the New Zealand Government (All rights reserved)
- Norway terrain data © Kartverket
- United Kingdom terrain data © Environment Agency copyright and/or database right 2015. All rights reserved
- United States 3DEP (formerly NED) and global GMTED2010 and SRTM terrain data courtesy of the U.S. Geological Survey
