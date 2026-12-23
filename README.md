# Madtermometer: iPhone app

A SwiftUI app (iOS 17+) built from the design package "madtermometer-til-udvikleren". The UI is in Danish, as designed.

The app talks to two kinds of thermometer over Bluetooth: the **Temprobe BBQB1 base**, using the protocol the Bluetooth developer documented (`Core/TemprobeProtocol.swift`), and the **AiLink probe case** sold with the AIBBQ app (`Core/AiLinkProtocol.swift`). It tells them apart by their advert and remembers which is which. Settings → *Fejlsøgning* has **Demo uden base**, a simulated base for trying the app without the thermometer, and a **Bluetooth-log** you can share when something doesn't work. The log keeps the last 2,000 events on the phone, including alarms and when the app goes to the background.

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

## The AiLink probe case (AIBBQ)

- **Source:** ElinkThings' public SDK on pub.dev (`ailink`, `ailink_food_probe`). The handshake cipher (TEA with a fixed key) and the payload scramble (XOR with the case's MAC and CID) were read from the vendor's library and checked byte for byte against it and against a real case (`BT24_…`, CID 0x0055).
- **Recognised by** the AiLink block in its manufacturer data (CID 0x0055 or 0x0062). The MAC in that block is the scramble key, so the app stores it per base and can reconnect without scanning. After a reinstall it scans once to learn it again.
- **Session:** subscribe to FFE2 and FFE3, send our 16-byte challenge on FFE3, answer the case's challenge with TEA, ask for the version and set the clock. The case then streams a status on FFE2 about twice a second. The app passes changes at once and repeats once a second. Frames split over small Bluetooth packets are put back together.
- **Whole degrees, one sensor:** no ambient value, and the graph's point labels show whole degrees.
- **No base alarm:** the app sets no target on the case, so the phone is the only alarm and the base-sound button is hidden. The SDK has a command for a target on the case; it is untested and left out.
- **The case switches Bluetooth off when the probe goes back in,** with no last message. The app sees that as a lost connection: texts ask whether the probe is in the case, and the 20-second notification offers "Afslut måling" as usual. A pending connect picks the case up when the probe comes out.
- **Demo:** base 07BE in the demo behaves like a case (no base alarm, case texts).

## Decisions made where the design left gaps

- **The target moves only when you mean it.** Hold the ring for 0.5 s: it lifts with a haptic tap and then follows your finger, with a tick per degree. Moving more than ~10 pt, or letting go before the unlock, leaves it alone, and the ring springs back. Without a target, the same hold in the middle of the form pulls one out. The first few taps show a hint.
- **Settings:** a small gear next to Ambient.
- **Low battery** is also shown on the main screen (red, top right) and as one notification per crossing.
- **Notification permission** is asked for when the first target is set. If it's denied, the pill says so.
- **Base receipt:** the base icon is dimmed until the base confirms the target.
- **Without data** (from the last reading):
  - after 5 s: grey and still, with "Sidst målt 19.12".
  - after 20 s: one line saying who can still alert you: "Basen bipper ved 60°, hvis den er tændt", "Telefonen kan ikke give besked uden forbindelse" or "Basen bipper måske stadig".
  - after 15 min: the waiting screen (see below).
  - Connected but with no probe values: "Ingen måling fra sonden. Tag den ud af laderen" after 8 s.
- **Three modes:**
  - **First use:** no base chosen, either the very first time or after "Glem base".
  - **Main screen:** data in the last 15 minutes (live, or grey during a short outage), or an alarm that hasn't been stopped.
  - **Waiting screen:** no data for 15 minutes, after a drop or simply because the thermometer hasn't been used.
    - It's calm, in the first-start style: "Venter på Base 4F2A", then "Forbinder", "Basen er forbundet" (probe in its charger), or a Bluetooth notice.
    - It makes no claims about the target.
    - The gear opens settings. "Vis temperaturgraf" (only when there are readings) shows the saved curve.
  - **At the first reading,** the main screen returns.
- **Six-hour cook:**
  - Readings are kept for 6 hours.
  - The last target is kept until 6 hours after the last reading or target change. Within that time, a reconnect re-sends the target and the graph carries on.
  - After 6 hours the cook is over: no target (the base gets "no target") and an empty graph.
- **The target can't change without contact,** so the base always holds what the app shows. Trying gives a short pill and a haptic "no".
- **20 s without data, with the app in the background and a target set:** one notification.
  - **How it works:** it's re-armed with every reading, so it fires however the data stops, even if iOS never tells the app.
  - **The text follows what the app knows:** "Forbindelsen til basen er tabt" with "Basen bipper ved 60°, hvis den er tændt", or "Sonden sender ingen måling" with "Er målingen færdig?".
  - **It's cancelled** when data returns or the app opens.
- **Holding the base:** the base may only take one phone at a time (not yet tested), so the app holds it only while the app is open or a cook is going on.
  - **A cook:** a target is set, or there's been data in the last 15 minutes, and it hasn't been ended.
  - **With a target,** the cook lasts until "Afslut måling" or 6 hours without data, so a long cook is never dropped, and the app reconnects by itself in the background.
  - **Otherwise,** with the app in the background, the base is released for another phone.
  - **The waiting screen** says "Er basen tændt? Eller er basen i brug af en anden?" after 15 s without finding it.
  - **The 20-second notification** has an "Afslut måling" button that ends the cook and releases the base from the lock screen.
- **"Afslut måling":** a soft link under the field when data has stopped (the probe is back in the base).
  - **After a confirmation:** the target goes, the base is told now or at the next connect, and the app shows the waiting screen.
  - **The confirmation text** says what the app does, not what the base will do.
  - **After that:** the finished curve stays available under "Vis temperaturgraf". The next cook's first reading starts a fresh graph with no target, and nothing old comes back.
- **State per base:** target, base sound and history are saved per base. Shortcuts, units and other settings are shared. Demo mode has its own state, so switching loses nothing. "Glem base" deletes only that base's data.
- **Graph:**
  - **Storage:** readings are folded into 15-second averages (locked to the clock) as they arrive. Only these are saved, at most 1,440 for 6 hours. The big number and the alarm still use the raw reading.
  - **Drawing:** a gentle curve that never overshoots the measured values, so there are no fake peaks. The line ends exactly at the newest reading, and it breaks when more than 30 s of data is missing.
  - **Reference:** the dotted target line. Without a target (and always in the waiting screen's graph), a quiet line at 50 °C (120 °F) instead, drawn behind the curve.
  - **One component** draws both the main graph and the waiting screen's graph.
  - **Scrubbing:** touch and drag to read any drawn point, for example "54,3° · 18.47.30". That's every 15-second point plus the newest reading. A haptic notch marks each new minute. Curve and scrubbing use the same points, and the graph stands still while you scrub.
  - **Window:** tap the time labels to choose 30 min, 1, 3 or 6 hours (1 hour is standard).
- **Saved data has a version number** (now 2). Data from the first builds was converted automatically.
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

`Core/` has the logic: states, alarm, history, motion, simulator and the Temprobe protocol. It's Foundation-only and tested with `Tests/run.sh`, including the developer's captured frames and frames from a real AiLink case. On Linux the script also runs `Platform/BluetoothBase.swift` against a CoreBluetooth stand-in (`Tests/ble/`) and replays a whole case session. `Platform/` holds Bluetooth, sound and notifications. `UI/` has the screens. Every value comes from `designvaerdier.json`.

Fonts: Sora (SIL Open Font License), taken from the mockups. Alarm sounds are generated for this app.
