# Madtermometer: iPhone app

A SwiftUI app (iOS 17+) built from the design package "madtermometer-til-udvikleren". The UI is in Danish, as designed.

**Until the base's Bluetooth protocol is known, the app runs a simulated base.** Bluetooth on/off and permissions are real. Bases, measurements, batteries and the base button are simulated. Settings → *Simulering* drives it ("Typisk start" plays the whole flow from the description).

## Install on your iPhone without a Mac

You need a Windows PC, a USB cable and a free GitHub account.

1. **Build in the cloud.** Create a private repository on GitHub and upload everything in this folder, including the hidden `.github` folder. (If it doesn't come along, choose *Add file → Create new file*, name it `.github/workflows/build.yml` and paste in the file's contents.)
2. Open the **Actions** tab → *Byg app* → *Run workflow*. After about 5 minutes, download **Madtermometer-ipa** at the bottom of the run and unzip it.
3. **Install.** Install iTunes from apple.com (not the Microsoft Store), then [Sideloadly](https://sideloadly.io). Connect the iPhone, drag `Madtermometer.ipa` into Sideloadly, enter your Apple ID and press *Start*.
4. On the iPhone: *Settings → Privacy & Security → Developer Mode* (on, restart). Then *Settings → General → VPN & Device Management* → your Apple ID → *Trust*.

With a free Apple ID the app stops opening after 7 days. Repeat step 3 to renew; your data is kept. A paid Apple Developer account ($99/year) gives 1 year and TestFlight.

If the build fails in step 2, the log shows the line. Send it to me and I'll fix it.

## Connecting the real base

Fill in `BaseProtocol` at the top of `Madtermometer/Platform/BluetoothBase.swift`: service and characteristic UUIDs plus four small functions (read a measurement, read batteries, write the target, stop the beep). Once `service` and `measurement` are set, the app uses the real base automatically. Scanning, the remembered base, automatic reconnect, background reception and resending the target after a reconnect are already written.

## Decisions made where the design left gaps

- **The target moves only when you grab the ring.** Without a target, you pull a new one out from the middle of the form. Taps do nothing.
- **Settings:** a small gear next to Ambient.
- **Low battery** is also shown on the main screen (red, top right) and as one notification per crossing.
- **Notification permission** is asked for when the first target is set. If it's denied, the pill says so.
- **Base receipt:** the base icon is dimmed until the base confirms the target.
- **Connected without a usable value** looks like "Forbinder". After 5 s: "Venter på en gyldig måling fra sonden".
- **°F** runs through the whole app. The target snaps to whole degrees in the chosen unit.
- **Reduce motion:** the form stands still, the search rings become static.
- **Dark mode:** not drawn, so the app always runs light.
- **Breathing tempo** glides over ~12 s, as the description says (the mockup glides faster).

## Alarm: what iPhone allows

- **App open:** the sound repeats until "Stop lyd", even on silent, with vibration.
- **Screen locked after the alarm started:** the sound keeps playing.
- **App in the background:** a notification with sound, repeated every 30 s up to 10 times until stopped. It doesn't break through silent mode; that requires Apple's Critical Alerts approval. Tapping it opens the app and stops the base.
- **The base's own beep is the reliable alarm.** That holds for the simulator too: iOS pauses the simulator in the background.

## Structure

`Core/` has the logic: states, alarm, history, motion, simulator. It's Foundation-only and tested with `Tests/run.sh`. `Platform/` holds Bluetooth, sound and notifications. `UI/` has the screens. Every value comes from `designvaerdier.json`.

Fonts: Sora (SIL Open Font License), taken from the mockups. Alarm sounds are generated for this app.
