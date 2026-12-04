# Madtermometer: iPhone app

A SwiftUI app (iOS 17+) built from the design package "madtermometer-til-udvikleren". The UI is in Danish, as designed.

The app talks to the **Temprobe BBQB1 base** over Bluetooth, using the protocol the Bluetooth developer documented (`Core/TemprobeProtocol.swift`). Settings → *Fejlsøgning* has **Demo uden base**, a simulated base for trying the app without the thermometer, and a **Bluetooth-log** you can share when something doesn't work.

## Install on your iPhone without a Mac

You need a Windows PC, a USB cable and a free GitHub account.

1. **Build in the cloud.** Create a private repository on GitHub and upload everything in this folder, including the hidden `.github` folder. (If it doesn't come along, choose *Add file → Create new file*, name it `.github/workflows/build.yml` and paste in the file's contents.)
2. Open the **Actions** tab → *Byg app* → *Run workflow*. After about 5 minutes, download **Madtermometer-ipa** at the bottom of the run and unzip it.
3. **Install.** Install iTunes from apple.com (not the Microsoft Store), then [Sideloadly](https://sideloadly.io). Connect the iPhone, drag `Madtermometer.ipa` into Sideloadly, enter your Apple ID and press *Start*.
4. On the iPhone: *Settings → Privacy & Security → Developer Mode* (on, restart). Then *Settings → General → VPN & Device Management* → your Apple ID → *Trust*.

With a free Apple ID the app stops opening after 7 days. Repeat step 3 to renew; your data is kept. A paid Apple Developer account ($99/year) gives 1 year and TestFlight.

If the build fails in step 2, the log shows the line. Send it to me and I'll fix it.

## How the app uses the base

- **Connecting:** it scans for FFE0, accepts only bases named BBQB…, then talks on FFF0. It listens on FFF1, FFF3 and FFF5 and writes commands to FFF4, one at a time.
- **The temperature stream** only starts after a target sync, so the app sends the full state on every (re)connect: no ambient target, display unit, internal target (or none), cooking on/off and a battery query. The target/cooking/enable sequence is the one that produced audible alarms in the developer's tests.
- **Targets go to the base in whole °F,** as the base requires.
- **The phone rings when the number on screen reaches the target.** The base may beep a few tenths earlier because of the °F rounding.
- **"Stop lyd"** stops the base (0x25), then takes the target off the base. Otherwise the base repeats its alarm every 5 minutes.
- **Re-arming:** the target returns, and the alarm re-arms, once the meat is 1° below the target, so small wobbles near the target don't start it again.
- **The base button:** a short press sends "alarm cleared", and the app stops its own alarm too.
- **Batteries** are asked for about every 10 s, piggybacking on the temperature frames so it also works in the background. A probe battery of 0 counts as "unknown" (probe missing), and a low-battery warning only re-arms 5 % above the limit.
- **No probe reading** (probe in its charger): the screen says to take the probe out of the charger, including during first start.
- **Base names:** iPhone can't see the base's MAC address, so a base is called "Base" plus the first four characters of the ID iPhone assigns it.

## Decisions made where the design left gaps

- **The target moves only when you grab the ring.** Without a target, you pull a new one out from the middle of the form. Taps do nothing.
- **Settings:** a small gear next to Ambient.
- **Low battery** is also shown on the main screen (red, top right) and as one notification per crossing.
- **Notification permission** is asked for when the first target is set. If it's denied, the pill says so.
- **Base receipt:** the base icon is dimmed until the base confirms the target.
- **Connected without a usable value** looks like "Forbinder". After 5 s: "Ingen måling fra sonden. Tag den ud af laderen".
- **°F** runs through the whole app. The target snaps to whole degrees in the chosen unit.
- **Reduce motion:** the form stands still, the search rings become static.
- **Dark mode:** not drawn, so the app always runs light.
- **Breathing tempo** glides over ~12 s, as the description says (the mockup glides faster).

## Alarm: what iPhone allows

- **App open:** the sound repeats until "Stop lyd", even on silent, with vibration.
- **Screen locked after the alarm started:** the sound keeps playing.
- **App in the background:** a notification with sound, repeated every 30 s up to 10 times until stopped. It doesn't break through silent mode; that requires Apple's Critical Alerts approval. Tapping it opens the app and stops the base.
- **The base keeps its target even if the phone is away or the app is closed,** so the base's own beep is the reliable alarm. (Demo mode only works with the app open.)
- **Not yet tested on a real iPhone:** background reception and reconnecting after iOS has closed the app. Check them, and share the Bluetooth-log if something is off.

## Structure

`Core/` has the logic: states, alarm, history, motion, simulator and the Temprobe protocol. It's Foundation-only and tested with `Tests/run.sh`, including the developer's captured frames. `Platform/` holds Bluetooth, sound and notifications. `UI/` has the screens. Every value comes from `designvaerdier.json`.

Fonts: Sora (SIL Open Font License), taken from the mockups. Alarm sounds are generated for this app.
