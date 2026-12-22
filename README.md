# CellScope

A local-only iOS research instrument for exploring your own iPhone's cellular connectivity. It shows every cellular value iOS exposes publicly, records GPS-correlated observations, and includes a working lab for the maths of cellular positioning.

There is no backend, account, API key, analytics or third-party code. Every value says where it came from. Anything iOS withholds is shown as restricted, never invented.

## Features

| Tab | What it does |
|---|---|
| **Overview** | Active radio technology, carrier, position, recording controls, latest network change |
| **Cellular** | Each service entry, network path, link quality, daily signal-bar histogram, carrier evidence, change log, API availability |
| **Map** | Live position and accuracy radius, trail, observation markers, imported towers, your test phone |
| **Observations** | Sessions, history, charts, CSV and JSON export, delete |
| **Research** | Position solver, distance from signal strength, distance to another iPhone, Bluetooth distance and direction, tower identification, test phone reports, ways to get more cell data, positioning methods explained, tower library, device observations by technology |

Two real radio-condition sources are used that are easy to miss: `nw_path_get_link_quality` (iOS 26+, live and coarse) and MetricKit's `MXCellularConditionMetric` (daily time at each signal-bar level).

## Install on your iPhone

Requires iOS 17 or later. Xcode does not run on Windows, so a Mac has to compile the app somewhere. There are two routes.

### Route A: Mac with Xcode (full debugging)

You need a Mac, a USB cable and an Apple Account. A free one is enough. Allow time for the Xcode download, which is several gigabytes.

**1. Install Xcode**

1. Install **Xcode** from the Mac App Store. It must be version 16 or later and support your iPhone's iOS version, so take the newest one your Mac can run.
2. Open it once, accept the licence, and install the **iOS** platform if it asks.

**2. Get the project**

Open **Terminal** on the Mac and run:

```bash
git clone https://github.com/fluffbyte57/CELLTRACE.git ~/CELLTRACE
```

```bash
open ~/CELLTRACE/CellScope.xcodeproj
```

If macOS offers to install the command line tools, accept and run the first command again. Without git, use **Code > Download ZIP** on GitHub, unzip it, and double-click `CellScope.xcodeproj`. Open that file, not the folder or `Package.swift`.

**3. Set up signing**

1. **Xcode > Settings > Accounts**, press **+**, choose **Apple Account** and sign in.
2. In the left sidebar click the blue **CellScope** project icon at the top, then the **CellScope** target, then **Signing & Capabilities**.
3. Leave **Automatically manage signing** on. Under **Team**, choose your name with *(Personal Team)*.

The bundle ID fills in with your team ID, so it is already unique.

**4. Prepare the iPhone**

1. Connect it by USB, unlock it, tap **Trust** and enter your passcode.
2. In Xcode, choose your iPhone from the device menu in the top toolbar, in place of a simulator. The first connection can take a few minutes to prepare.
3. On the iPhone open **Settings > Privacy & Security > Developer Mode**, turn it on, restart, and confirm. The switch appears only after Xcode has seen the phone.

**5. Run it**

1. Press **Run** (the play button, or Command-R). If the Mac asks for your login password to use a signing key, enter it and choose **Always Allow**.
2. The first time, iOS may refuse to open the app. Go to **Settings > General > VPN & Device Management**, tap your Apple Account, tap **Trust**, then press Run again.
3. In CellScope, tap **Allow location** on Overview.

The app stays on the phone after you unplug it. With a free account it stops opening after 7 days: connect the phone and press Run again. Your recordings are kept as long as you do not delete the app.

**Updating later**

```bash
cd ~/CELLTRACE && git pull --autostash
```

`--autostash` keeps the team you chose in step 3. Then press Run again.

**If something goes wrong**

| Message | Fix |
|---|---|
| *Signing for "CellScope" requires a development team* | Choose a team (part 3) |
| *Failed to register bundle identifier* | Change **Bundle Identifier** to something unique, such as `com.yourname.cellscope` |
| *Developer Mode disabled* | Turn it on (part 4) |
| *Untrusted Developer* | Trust your account (part 5) |
| iPhone is missing or "unavailable" | Unlock it, reconnect the cable, tap Trust, and check that Xcode supports its iOS version |
| *iOS … is not installed* | **Xcode > Settings > Components**, then install that iOS platform |
| *Maximum number of apps for free development profiles* | Delete another app you installed this way; the limit is 3 |
| Any other red error | Copy its full text; it names the file and line |

### Route B: Windows only (no Mac, no debugger)

`.github/workflows/ios.yml` compiles the app on a GitHub-hosted Mac at every push and produces an **unsigned** `.ipa`. GitHub's standard runners are free for public repositories.

1. On GitHub, open **Actions > iOS build > latest run** and download **CellScope-unsigned**. Unzip it to get `CellScope-unsigned.ipa`.
2. Install a sideloading tool on Windows, such as [Sideloadly](https://sideloadly.io). Follow its instructions for Apple's device drivers.
3. Connect the iPhone by USB, choose the `.ipa`, sign in with an Apple Account, and start.
4. Turn on Developer Mode and trust the account, as in parts 4 and 5 above.

Know before you use it: Sideloadly is a third-party tool that is not affiliated with Apple or this project, and it handles your Apple Account sign-in. Consider a separate Apple Account. You also get no breakpoints, console or Instruments.

### Free signing limits

A paid Apple Developer membership is not needed; CellScope uses no paid capability. With a free account:

- The app stops opening after 7 days. Run or sideload it again; your data stays if you do not delete the app first.
- At most 3 such apps can be installed at once, and about 10 new app IDs can be created per week.
- TestFlight and the App Store are unavailable.

### Cloud Macs

A rented Mac runs Xcode well, but your iPhone's USB port is on your desk, not in the data centre. Use it to build and to run the simulator, then install with Route B. The simulator has no cellular radio, so CoreTelephony reports nothing there.

## Develop on Windows

- Any editor works. Files added under `CellScope/` join the Xcode target automatically, so you never edit the project file.
- The solver, importer, exporter, sampling and decoding code is plain Swift. Install [Swift for Windows](https://www.swift.org/install/windows/) and run `swift test`.
- SwiftUI and Apple frameworks only compile on a Mac. Push and let the workflow check them. It also opens every tab in a simulator and saves screenshots.

## Architecture

```
CellScope/
  App/         Entry point, service ownership, tabs
  Models/      Snapshot, observation record, SwiftData models, API catalogue
  Services/    CellularMonitor, LocationMonitor, ObservationLogger, SamplingPolicy, ExportService, SignalHistory, BluetoothRanger, DirectionFinder, PhoneRanger, FieldTestScanner, TowerIdentity, TestPhone, AndroidLink, Shortcuts actions
  Research/    TriangulationEngine, TowerDatasetImporter, DistanceModels, DirectionLocator, TowerIdentifier, CellLocator, FieldTestParser, solver state
  Views/       SwiftUI screens
Config/        Info.plist
Android/       CellScope Link, the companion app for a second phone
Tests/         Core tests, run with `swift test`
```

Frameworks: SwiftUI, CoreTelephony, CoreLocation, MapKit, Network, SwiftData, Charts, MetricKit, CoreBluetooth, NearbyInteraction, MultipeerConnectivity, ARKit, Vision, AppIntents.

**Sampling.** Nothing is polled. An observation is written when the network changes (immediately), when you move farther than both the chosen distance and the GPS error, when you mark one, or after a quiet interval (60 s by default). GPS runs only while Overview or Map is visible, or while recording.

**Solver.** Levenberg–Marquardt weighted least squares on a local plane, started from several points to find ambiguous solutions. It reports a 95% ellipse, HDOP and a fit check. A test runs 2,000 noisy trials to confirm that the ellipse contains the true position about 95% of the time.

## Why real tower triangulation is not possible with public iOS APIs

Locating a phone from towers, or a tower from a phone, needs three things at once:

1. **The identity of several cells.** iOS exposes no cell ID, eNodeB/gNodeB ID, TAC or PCI, and no neighbour list.
2. **A range or angle to each.** iOS exposes no timing advance, arrival-time difference or beam angle. It also exposes no RSRP, RSRQ or SINR.
3. **Surveyed antenna positions.** iOS has none.

What an app does get is "LTE" or "5G", which is true of every such cell. Signal strength does not fix this either: it depends on transmit power, antenna direction, terrain and buildings, so one reading fits many distances.

The best legitimate alternative: open Apple's Field Test screen by dialling `*3001#12345#`, then type the values into a **Mark** or read them from screenshots. They are stored as user-entered. **Identify my tower** then compares them with your tower lists.

## Getting more data than apps may read

These routes use features Apple gives the phone's owner. The app has step-by-step instructions in **Research > Get more cell data**.

| Route | What it adds | Limits |
|---|---|---|
| Apple's Shortcuts action **Get Network Details**, passed to CellScope's **Log Signal Reading** | Live signal bars, carrier name, country code, roaming | Bars, not dBm. You or an automation must run it |
| Screenshots of Field Test, read on the phone with Vision | RSRP, RSRQ, SINR, cell ID, TAC, PCI, ARFCN, band | One moment at a time. Labels vary by model and iOS version, so check each value |
| Apple's [Baseband logging profile](https://developer.apple.com/bug-reporting/profiles-and-logs/) with [CellGuard](https://cellguard.seemoo.tu-darmstadt.de/docs/install/) | Connected cells from the modem's own messages | Separate app. A manual system diagnosis each time; the profile expires after 21 days |

**Carrier entitlements do not help.** [`com.apple.CommCenter.fine-grained`](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.commcenter.fine-grained) is granted by Apple on request. Its public values cover SIM tokens and eSIM setup, not signal or cell data. The private values used by Apple's own apps are not available to developer accounts, and CellScope does not use private APIs.

## Identifying a tower

**Research > Identify my tower** takes a cell ID read in Field Test and looks for evidence, strongest first:

1. **A link you made.** Tell CellScope once which tower a cell belongs to, and it recognises every LTE sector of that site afterwards. This is how FCC site lists become useful, because they contain addresses but no cell IDs.
2. **The exact cell ID** in an imported list.
3. **Another sector of the same LTE site.** The first 20 bits of an LTE cell ID are the site number (eNodeB).
4. **Probably the same 5G site.** 5G site numbers are 22 to 32 bits long and each carrier chooses, so CellScope assumes 24 and says so.

Without an ID match, it can use **signal pattern**. Record the cell ID and RSRP at five or more places spread over at least 250 m, and it scores each listed tower by how well distance explains the signal. "Not in your list" always competes too. In 60 simulated drives with 25 readings each, it claimed more than 70% certainty 31 times and was right 28 times. In the other three, the real tower was not in the list. The median error of its own position estimate was about 560 m. Real terrain and directional antennas will make this worse.

The nearest tower is never given as the answer. Enter your network code (Verizon is usually 311-480), since cell IDs repeat between carriers.

**Where to get cell IDs.** No public list links Verizon cell IDs to addresses. [OpenCelliD](https://opencellid.org) is free with an account and lists cells by network, area and cell ID. Its positions are estimated from where phones heard each cell. Download the file for your country code, extract it, then import it in Tower library with **Import only this network** switched on.

**One-step shortcut (experimental).** Take Screenshot, then Get Current Location, then **Identify Tower from Screenshot**, assigned to the Action button. Not yet tested on a real iPhone.

## Test phone

**Research > Test phone** finds a second phone that you own and shows which tower it uses. Set it up only on a phone you own.

### Android, with CellScope Link

`Android/` holds a small companion app. Android lets it read the real cell ID, signal strength, timing advance and neighbouring cells. Root is optional and off until you switch it on. No SIM is needed for the alert, Wi-Fi or Bluetooth. Without one, cell details may be missing.

| | How it works | When |
|---|---|---|
| **Wi-Fi** | Encrypted directly between the phones with a key made from the pairing code | Both on the same network, with the Test phone screen open |
| **Turn-on alert** | It broadcasts by Bluetooth after it starts, and your iPhone shows a notification, even with CellScope closed | Within Bluetooth range |
| **Text** | It texts your iPhone when cellular connects, at most every ten minutes. You can also text it `CellScope CODE locate` or `CellScope CODE ring` | Anywhere with cellular signal, with a SIM |
| **Bluetooth** | It broadcasts an ID that **Find direction** can point towards | Within about 10 m |

**An alert each time it is turned on.** On the iPhone's Test phone screen, switch on **Tell me when it turns on**. CellScope then keeps listening in the background. Force-quitting CellScope stops that until you open it again, and after restarting the iPhone you need to open it once. There is no alert from far away: without a SIM, that would need an internet service, and CellScope uses none.

**Details and logs.** Over the encrypted Wi-Fi link, the Test phone screen can show everything the app reads about the phone, and its logs. Both are read when you ask and are not saved on the iPhone unless you share them.

**Root, optional.** With root allowed in CellScope Link, it adds system logs, the serial number and the hardware (MAC) addresses.

**On the map.** The Map tab shows the phone's last known place with its accuracy. Without GPS it shows the wider area estimated from towers, if there is one.

**Location from towers.** If the serving cell is in your tower lists, CellScope estimates where the phone is from the towers alone and draws the circle it is probably in. In simulations the phone was inside that circle about 80% of the time. The middle was typically 0.6 km out where towers are dense and 1.2 km where they are sparse. Neighbouring cells improve it only slightly. The list must contain cell IDs, such as an OpenCelliD file; FCC lists work after you link a cell to a tower.

**Install over USB**

1. On the Android phone, open Settings > About phone > Software information and tap Build number seven times. Then turn on USB debugging in Developer options.
2. Connect it to a computer that has [Android platform tools](https://developer.android.com/tools/releases/platform-tools) and accept the prompt on the phone.
3. Download `CellScopeLink` from the latest **Android build** under Actions, unzip it, and run:

```bash
adb install -r CellScopeLink.apk
```

To build it yourself, run `./gradlew assembleRelease` in `Android/` with JDK 17 or newer and the Android SDK. Each build may be signed with a different local key. If an update is refused, uninstall the old version first.

**Good to know**

- A notification stays visible while it shares, with a Stop button. The app will not start without it.
- It answers texts only from the number you saved, and only with the pairing code. Turn off RCS chats in Google Messages, because apps cannot see RCS messages.
- It never reads the IMEI, IMSI, ICCID or phone number, with or without root, and it filters them from logs. The filter works by pattern and can miss some, so check logs before sharing them.
- The pairing code is stored where the phone can read it before it is first unlocked, so the alert can work right after it starts. Someone with root access to the phone could read it.
- Away from Wi-Fi there is no live view, because that would need a server. With a SIM, texts fill that gap, and your carrier may charge for them.

### iPhone, with Shortcuts

That phone does not need CellScope. You build a shortcut on it that runs when Airplane Mode turns off and texts its position, carrier, radio technology and signal bars to your main phone. The app has the steps.

- The tower is **inferred** from the phone's position. iOS does not give Shortcuts the cell ID, so to find the tower really in use, send a Field Test screenshot from the test phone and read it on the same screen.
- Shortcuts has no trigger for cellular connecting. Airplane Mode turning off is the closest.
- The steps make the test phone show a notification each time it reports. Keep it unlocked, because some people report that Shortcuts cannot send texts from a locked phone.

### Notifications on your main iPhone

A Shortcuts automation passes texts with your pairing code to **Log Test Phone Report**, which shows a notification. Other texts are ignored. None of this has been tested on real phones yet.

## Bluetooth direction

Bluetooth gives iPhone apps no angle, so this is an estimate and not Find My's Precision Finding, which uses Ultra Wideband hardware in the item. As you turn, your body weakens signals from behind. As you walk, the signal follows distance. CellScope combines both with ARKit's motion tracking and scores a map of possible positions, similar to [published research](https://chendy.tech/static/assets/files/LocBLE_conext.pdf) that located beacons to within 1 to 2 m.

In 300 simulated rooms with reflections, a full turn and an L-shaped walk gave a median direction error of 11° to 15° and a distance error of 2.1 m. Those rooms are simpler than real ones. It suits devices that stay still, within about 10 m, and that are advertising: many stop while connected or asleep. For another iPhone running CellScope, **iPhone distance** is far more accurate.

## Distance estimates

**From signal strength.** Uses the urban formulas in 3GPP TR 38.901, table 7.4.1-1. The near end assumes an obstructed path and the far end a clear one, each widened for shadowing, unknown transmit power and losses around the phone. The transmit powers and losses are typical values chosen for this app, not data about a real site. Expect ranges such as 200 m to 4 km. The result has no direction and does not identify a tower.

**From timing advance.** One step is about 78 m on LTE and 39 m on mid-band 5G. This is a real time-of-flight measurement, but iOS does not give it to apps and Field Test may not show it.

**Between two iPhones.** Uses the Ultra Wideband chip (iPhone 11 and later, not SE or "e" models) to time signals between the phones, so this is a measurement, not an estimate from strength. Open **Research > iPhone distance** on both, tap the other phone's name, and accept there. Direction appears only when iOS provides it.

**From Bluetooth.** Uses the log-distance model on the median of recent readings. Bodies, walls and orientation can change the result several times over. Calibrating a device at one metre helps. iOS 27 adds [Channel Sounding](https://developer.apple.com/documentation/corebluetooth/measuring-distance-between-devices-using-channel-sounding), a true distance measurement, but it needs an iPhone 17 or later and a compatible paired accessory. CellScope does not use it yet.

## iOS API limitations

| Data | Status |
|---|---|
| Radio technology per service, active data service | Available. Whether LTE-Advanced is active is not reported |
| Cellular link quality | Coarse grade only, iOS 26+ |
| Signal bars | Daily histogram through MetricKit. Live only through your own shortcut |
| Carrier name, MCC, MNC | `CTCarrier` is deprecated since iOS 16 with no replacement, and returns placeholders since 16.4 |
| Registration, roaming | Not exposed; registration is inferred and labelled *derived* |
| SIM presence | Needs an entitlement meant for carrier apps |
| Phone number | No public API; optional manual entry |
| Cell identifiers, signal measurements, neighbours, tower positions | Not exposed |
| IMSI, IMEI, ICCID, SIM keys | Protected; never attempted |

## Tower datasets

Import a CSV in **Research > Tower library**. OpenCelliD downloads (free account needed) work without a header row; extract the `.csv.gz` first. Any other CSV needs `lat` and `lon` columns, for example:

```csv
name,lat,lon,radio,mcc,mnc,tac,cellid,pci,range
Example site,41.5230,-99.9300,LTE,001,01,100,25601,12,1500
```

Each import stops at 5,000 towers, so choose an area around you for large files. Crowd-sourced positions are estimates of where a cell was heard, not surveys.

To copy files over USB from Windows, use the **Apple Devices** app: select the iPhone, then **Files > CellScope**. Exports saved to *On My iPhone > CellScope* appear there too.

## Permissions

| Permission | Why | If refused |
|---|---|---|
| Location, while using | Pairs readings with positions and draws the trail | Observations are recorded without coordinates |
| Precise location | Useful accuracy | Positions may be kilometres out |
| Bluetooth | Bluetooth finder, and the test phone alert if you switch it on, which also listens in the background | That screen stays empty and no alert arrives |
| Notifications | Test phone only; asked when you tap Allow notifications | Reports are still saved, but no alert is shown |
| Camera | Find direction only, to track movement; asked when you open it | Bluetooth distance still works |
| Local network | iPhone distance, and the Android phone on the Test phone screen | The phones cannot find each other on Wi-Fi |
| Nearby Interactions | iPhone distance screen only | The two iPhones cannot measure the distance |

Choosing screenshots needs no permission: iOS passes over only the ones you pick.

*Always* access is never requested. "Keep recording when locked" is off by default and works only during a recording you started. iOS shows its location indicator while it runs.

## Privacy

- Observations, towers and settings are stored only on the iPhone. The database is excluded from iCloud and computer backups.
- Bluetooth devices are listed only while that screen is open and are not saved, except calibrations you make. With the test phone alert on, CellScope also listens in the background, only for your Android phone.
- Test phone reports arrive by text, delivered by your carrier or Apple, or directly over your Wi-Fi with encryption. CellScope keeps the last 30 on this iPhone.
- CellScope sends the Android phone only requests: report, details, logs, ring and stop ringing. Texts go out only when you press Send.
- Details and logs from the Android phone are shown and not saved. Sharing makes a temporary file, which is deleted afterwards. They can identify the phone, so read them before you share.
- Find direction uses the camera to track movement. Pictures are not shown, saved or sent.
- Screenshots are read on the phone and not kept.
- A phone number you type is held in the Keychain for this device only, and is never exported.
- CellScope contacts no servers of its own. The iPhone distance screen connects directly to another nearby iPhone, encrypted, only while it is open and after both sides agree. **Apple's MapKit does**: showing a map downloads tiles from Apple for the area on screen, so Apple can infer that area. Avoid the Map tab and the solver if that matters to you.
- Data leaves the phone only when you use the share sheet. Exports contain precise location history, so share them with care.

## Known limitations

- Recording is suspended in the background unless you turn on "Keep recording when locked".
- iOS decides when to report a radio change, so brief handovers can be missed.
- If iOS terminates the app, the session is closed at its last observation and marked interrupted.
- The solver is two-dimensional and assumes independent errors that average to zero. Real cellular errors are worse.
- MetricKit needs a day or more before its first report. Apple has deprecated the class used here in favour of an iOS 27 replacement.
