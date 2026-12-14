# CornerCue

**Hear every corner as you walk.** CornerCue is a free iPhone app for blind and low-vision walkers. As you walk, it tells you about the intersection ahead before you reach it.

> **Safety notice:** CornerCue will not tell you when to cross the street. Deciding when and whether to cross is always your decision, and only yours. See [SAFETY.md](SAFETY.md).

## What it does
- Announces the next intersection from OpenStreetMap data: cross street, distance, shape, traffic signals or stop signs, crosswalks, accessible walk signals, tactile paving, lanes and traffic level
- Works with the phone in your pocket and the screen locked, with learnable vibration patterns and a directional chime in headphones
- Railroad crossings, bus stops, and parking entrance, alley and drive-through alerts
- Drift alerts while crossing ("Drifting left" / "Drifting right")
- Camera helper: walk signal color and countdown, crosswalk aim, tactile mats, signs, cars and obstacles (LiDAR distance where available)
- On-device traffic listening for cars, sirens and trains
- Saved places with spoken walking directions and Siri ("Take me home with CornerCue")
- Share Location, saved offline areas, and a walk log with self-describing share cards
- Built VoiceOver first, with Large Text and high-contrast themes

## Building
Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). iOS 17 or later.

```bash
xcodegen generate
open CornerCue.xcodeproj
```

Set your own development team and bundle identifier in `project.yml` before running on a device.

In Debug builds, the launch argument `-osmFile <path>` loads a saved Overpass JSON file instead of downloading map data, and every spoken line is logged as `SAY: ...`.

## Privacy
No accounts, ads, analytics or tracking. See [PRIVACY.md](PRIVACY.md).

Accessibility features: see [ACCESSIBILITY.md](ACCESSIBILITY.md).

## Links
- [Support](https://jeffersondavis.us/cornercue-support/)
- [Privacy policy](https://jeffersondavis.us/cornercue-privacy/)

## License
MIT. See [LICENSE](LICENSE). Map data © OpenStreetMap contributors, under the Open Database License.
