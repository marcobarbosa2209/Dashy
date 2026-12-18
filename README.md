# Dashy

A dashcam for iPhone. It records the road and the cabin at the same time, keeps a rolling loop of the last few hours, and logs every drive as a trip on a map.

<p align="center">
  <img src="docs/screenshots/01-drive-recording.png" width="19%" alt="Recording a drive">
  <img src="docs/screenshots/02-drive-ready.png" width="19%" alt="Ready to roll">
  <img src="docs/screenshots/03-clips.png" width="19%" alt="Clips">
  <img src="docs/screenshots/04-trips.png" width="19%" alt="Trips">
  <img src="docs/screenshots/05-settings.png" width="19%" alt="Settings">
</p>

The face in the first screenshot is blurred. In the app the cabin camera shows as a small window over the road view.

## What it does

- **Drive:** full-screen camera with a speed HUD. Lens picker (0.5x, 1x, 2x), road plus cabin camera, a button to save the last 2 minutes, and a screen-dim mode for night driving.
- **Loop recording:** clips are kept for a set length (15 minutes up to 3 hours) and the oldest ones are replaced. Saved clips are kept.
- **Clips:** drives grouped by day, with time range, top speed and a player that switches between road and cabin views.
- **Trips:** each drive on a map, with distance, duration and top speed. Trip detail syncs the route with the video.
- **Speed limits:** posted limits from HERE, through a small proxy in `Website/api/speed.js`.
- **Incident report:** PDF with date, address, GPS, speed, map snapshot and frames from both cameras.
- **Dashy Pro:** a StoreKit subscription that unlocks longer loops, the cabin camera, speed limits and full history.

## Stack

- Swift and SwiftUI, iOS 17+, portrait and landscape, dark only
- AVFoundation for the multi-camera capture, CoreLocation and MapKit for trips
- StoreKit for Pro (local test file: `Dashy.storekit`)
- `DashyLive`: Live Activity extension
- `Website/`: marketing site and the speed-limit proxy (Vercel serverless function, Node)
- Unit and UI tests in `DashyTests/` and `DashyUITests/`

## Run it

1. Open `Dashy.xcodeproj` in Xcode.
2. In *Signing & Capabilities*, pick your own team and change the bundle identifier (`app.marcobarbosa.dashy` is taken).
3. Run on a real iPhone. The simulator has no camera, so recording needs a device.

### Speed limits

`Dashy/HereSpeedLimit.swift` ships with a placeholder token, so the app builds but shows no limits. To get them, deploy `Website/api/speed.js` (for example on Vercel) with these environment variables:

- `HERE_API_KEY`: your HERE Routing key
- `DASHY_APP_TOKEN`: any secret string

Then set `DashySpeedBackend.endpoint` to your deployment and `clientToken` to the same secret string.

## Structure

```
Dashy/          app source (record, clips, trips, settings, paywall)
DashyLive/      Live Activity extension
DashyTests/     unit tests
DashyUITests/   UI tests
Website/        site and speed-limit proxy
Scripts/        helper scripts
project.yml     XcodeGen spec (the .xcodeproj is committed too)
```

## Author

Marco Barbosa
