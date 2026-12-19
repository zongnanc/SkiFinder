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

- **Nearest resorts first.** Uses your location to rank 431 ski resorts by distance (413 in the US and Canada, plus a few worldwide).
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

| iPhone | Epic filter | Forecast | Widget | Watch |
|:---:|:---:|:---:|:---:|:---:|
| <img src="screenshots/iphone-list-quality.png" width="170"> | <img src="screenshots/iphone-epic.png" width="170"> | <img src="screenshots/iphone-forecast.png" width="170"> | <img src="screenshots/iphone-widget-quality.png" width="170"> | <img src="screenshots/watch-list.png" width="150"> |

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
| `SkiFinder/` | Mac app, plus code shared by all targets: `Resort.swift`, `LocationManager.swift`, `Forecast.swift`, `resorts.json` |
| `SkiFinderiOS/` | iPhone app |
| `SkiFinderWatch/` | Apple Watch app |
| `SkiFinderWidget/` | Home Screen widget |
| `tools/` | Scripts that build the resort list, tag Ikon resorts and draw the icon |

## Data and credits

- **Resorts:** from [OpenSkiMap](https://openskimap.org), © OpenStreetMap contributors (ODbL). `tools/filter_resorts.py` keeps only public areas that have a chairlift or gondola and at least 100 m of vertical, and it merges areas that belong to one resort. You can load your own list in the Mac app with **Import List…**.
- **Ikon Pass list:** taken from ikonpass.com (2026/27 season) by `tools/tag_ikon.py`.
- **Epic Pass list:** the 2026/27 North American roster as listed by [ZRankings](https://www.zrankings.com/epic-pass) (checked against epicpass.com), plus Vail-owned Perisher, set by `tools/tag_epic.py`. Some Canadian Epic resorts are limited to 7 days, and overseas partner resorts aren't marked yet.
- Check pass access, limits and blackout dates with Ikon or Epic before you plan a trip.
- **Weather:** [Open-Meteo](https://open-meteo.com) (CC BY 4.0), free with no API key. Snow depth is a model estimate near the base, so it can differ from what the resort reports. Days 8 to 14 are much less certain.
- Distances are straight-line, not driving distance.

SkiFinder isn't affiliated with Ikon Pass, Alterra Mountain Company, Epic Pass, Vail Resorts or any resort.
