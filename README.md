# CellScope

A local-only iOS research instrument for exploring your own iPhone's cellular connectivity. It shows every cellular value iOS exposes publicly, records GPS-correlated observations, and includes a working lab for the maths of cellular positioning.

There is no backend, account, API key, analytics or third-party code. Every value says where it came from. Anything iOS withholds is shown as restricted, never invented.

## Features

| Tab | What it does |
|---|---|
| **Overview** | Active radio technology, carrier, position, recording controls, latest network change |
| **Cellular** | Each service entry, network path, link quality, daily signal-bar histogram, carrier evidence, change log, API availability |
| **Map** | Live position and accuracy radius, trail, observation markers, imported towers |
| **Observations** | Sessions, history, charts, CSV and JSON export, delete |
| **Research** | Position solver, positioning methods explained, tower library, device observations by technology |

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
  Services/    CellularMonitor, LocationMonitor, ObservationLogger, SamplingPolicy, ExportService, SignalHistory
  Research/    TriangulationEngine, TowerDatasetImporter, solver state
  Views/       SwiftUI screens
Config/        Info.plist
Tests/         Core tests, run with `swift test`
```

Frameworks: SwiftUI, CoreTelephony, CoreLocation, MapKit, Network, SwiftData, Charts, MetricKit.

**Sampling.** Nothing is polled. An observation is written when the network changes (immediately), when you move farther than both the chosen distance and the GPS error, when you mark one, or after a quiet interval (60 s by default). GPS runs only while Overview or Map is visible, or while recording.

**Solver.** Levenberg–Marquardt weighted least squares on a local plane, started from several points to find ambiguous solutions. It reports a 95% ellipse, HDOP and a fit check. A test runs 2,000 noisy trials to confirm that the ellipse contains the true position about 95% of the time.

## Why real tower triangulation is not possible with public iOS APIs

Locating a phone from towers, or a tower from a phone, needs three things at once:

1. **The identity of several cells.** iOS exposes no cell ID, eNodeB/gNodeB ID, TAC or PCI, and no neighbour list.
2. **A range or angle to each.** iOS exposes no timing advance, arrival-time difference or beam angle. It also exposes no RSRP, RSRQ or SINR.
3. **Surveyed antenna positions.** iOS has none.

What an app does get is "LTE" or "5G", which is true of every such cell. Signal strength would not fix this either: it depends on transmit power, antenna direction, terrain and buildings, so one reading fits many distances.

The best legitimate alternative: open Apple's Field Test screen by dialling `*3001#12345#`, then copy the values into a **Mark**. They are stored as user-entered. If the cell ID and area code match an imported tower, CellScope shows the match. That is the only way it links your phone to a tower.

## iOS API limitations

| Data | Status |
|---|---|
| Radio technology per service, active data service | Available. Whether LTE-Advanced is active is not reported |
| Cellular link quality | Coarse grade only, iOS 26+ |
| Signal bars | Daily histogram only, through MetricKit |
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

*Always* access is never requested. "Keep recording when locked" is off by default and works only during a recording you started. iOS shows its location indicator while it runs.

## Privacy

- Observations, towers and settings are stored only on the iPhone. The database is excluded from iCloud and computer backups.
- A phone number you type is held in the Keychain for this device only, and is never exported.
- CellScope makes no network requests of its own. **Apple's MapKit does**: showing a map downloads tiles from Apple for the area on screen, so Apple can infer that area. Avoid the Map tab and the solver if that matters to you.
- Data leaves the phone only when you use the share sheet. Exports contain precise location history, so share them with care.

## Known limitations

- Recording is suspended in the background unless you turn on "Keep recording when locked".
- iOS decides when to report a radio change, so brief handovers can be missed.
- If iOS terminates the app, the session is closed at its last observation and marked interrupted.
- The solver is two-dimensional and assumes independent errors that average to zero. Real cellular errors are worse.
- MetricKit needs a day or more before its first report. Apple has deprecated the class used here in favour of an iOS 27 replacement.
