# IPSweep

A native macOS LAN scanner written in Swift and SwiftUI. It finds every device on your
network, works out what each one is, and remembers them, so you notice when something new
joins.

It is built on native macOS networking APIs with no third-party dependencies. Device
classification, port lists and UI are original to this project, and manufacturer names
come from the public IEEE OUI registry.

## Screenshots

Click any screenshot to open it full size.

<table>
  <tr>
    <td align="center"><a href="docs/screenshots/tiles.png"><img src="docs/screenshots/tiles.png" width="400" alt="Tile view with live ping ripples and sparklines"></a><br><sub>Tiles: live pings, latency and sparklines</sub></td>
    <td align="center"><a href="docs/screenshots/list.png"><img src="docs/screenshots/list.png" width="400" alt="List view with the device inspector"></a><br><sub>List with the device inspector</sub></td>
  </tr>
  <tr>
    <td align="center"><a href="docs/screenshots/ping.png"><img src="docs/screenshots/ping.png" width="400" alt="Ping tool sheet"></a><br><sub>Ping tool</sub></td>
    <td align="center"><a href="docs/screenshots/history.png"><img src="docs/screenshots/history.png" width="400" alt="History window"></a><br><sub>History of arrivals and departures</sub></td>
  </tr>
  <tr>
    <td align="center"><a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="400" alt="General settings"></a><br><sub>Settings</sub></td>
    <td align="center"><a href="docs/screenshots/about.png"><img src="docs/screenshots/about.png" width="400" alt="About panel with version and build details"></a><br><sub>About: version, commit and build date</sub></td>
  </tr>
</table>

## Features

- **List or Tiles:** switch from the toolbar or with ⌘1 / ⌘2. Tiles are compact cards with
  the name, IP, hostname, manufacturer and model, badges, the latest latency and a reply
  sparkline.
- **Live pings:** while the window is open, the visible devices are pinged every few seconds
  (2–60 s, Settings ▸ General). Replies ripple across the tiles and down the list's status
  dots as a wave, and latency rolls to each new value beside a mini sparkline. A status bar
  shows how many are replying, the average latency and a countdown to the next round, with
  pause. Live pings pause during a full scan, never change history, and respect Reduce Motion.
  See [Live ping colours](#live-ping-colours) for when a device turns orange or red.
- **Fast subnet sweep:** unprivileged ICMP echo over a single socket, with retries. Hosts
  that ignore ping are confirmed with TCP connects or found through the ARP cache.
- **Scan ranges:** the local subnet plus any number of extra ranges (CIDR, `a.b.c.d-e.f.g.h`
  or `a.b.c.d-h`), each switchable, up to 4,096 hosts. Devices added by hand are always pinged.
- **Identification:** reverse DNS, Bonjour (every advertised service type via the
  `_services._dns-sd._udp` meta-query, with TXT records such as the hardware model),
  NetBIOS node status, UPnP/SSDP device descriptions, SNMP `sysName`/`sysDescr`
  (community configurable), DHCP leases when Internet Sharing is on, and IPv6 addresses
  from the neighbour cache.
- **Manufacturer lookup** from the IEEE MA-L, MA-M, MA-S and IAB registries (downloaded and
  cached, refreshed every 90 days). Randomised "private Wi-Fi" addresses are labelled as such.
- **Device types** inferred from model strings, services, names, vendors and open ports,
  each shown with an SF Symbol. Mesh Wi-Fi nodes such as eero show as Router (the gateway)
  or Access Point.
- **Device records:** double-click a device (or right-click ▸ Rename / Edit Details…) to set
  its name, type, location and notes. The name field starts with the current name, and a
  type you choose overrides the detected one. Records also keep a Known/Unknown flag, hidden
  and watched devices, and first/last-seen times, all persisted across launches and matched
  by MAC address. Duplicate MACs are flagged.
- **History window:** a day-by-day log of first sightings, arrivals and departures with a
  24-hour summary, kept for a configurable period.
- **Alerts** through Notification Center for new devices, watched devices coming and going,
  and optionally any departure. Optional automatic rescans and an online count on the Dock icon.
- **Ping tool** with per-reply times, loss and min/avg/max, plus a latency column.
- **Port scanner** with common, well-known (1–1024), full, or custom profiles.
- **Wake-on-LAN**, plus open in browser (right-click ▸ Open in Browser), SSH, VNC or SMB.
- **Menu bar extra** with a live device list.
- **Export** to CSV, TSV, HTML, JSON or a plain list, optionally saved automatically after
  every scan. **Import** device lists (`IP [MAC] [name]` per line), saved JSON scans, and
  custom names, types, locations and notes (a portable plist).
- **Customisable table:** show, hide and reorder columns, including Hostname, IPv6 and Latency.
- **Version info:** the status bar shows the version and build; hover for the commit and build
  date, which also appear in the About panel.
- **`ipsweep-cli`**, a terminal front end that uses the same engine.

## Live ping colours

Wi-Fi links stall for a moment now and then, and every device pinged in that moment looks slow
or silent at once. So one slow reply or one timeout doesn't flag a device:

| Shown | When |
|---|---|
| Green latency | Median of the last 3 replies is under 50 ms |
| Orange latency | That median is 50–249 ms |
| Red latency | That median is 250 ms or more |
| Orange **Missed** | A device that answers ping missed the latest round |
| Red **No reply** | It missed 2 or more rounds in a row |
| Yellow dot | Online by TCP or ARP but ignores ping (its timeouts are drawn grey) |
| Loss badge | Orange for any loss; red above 20% once at least 10 rounds have run |

The thresholds live in `Sources/IPSweepCore/Model/PingHistory.swift`.

## Requirements

- macOS 14 or later.
- **Xcode** (any recent release, or a beta). SwiftUI's property-wrapper macros ship with
  Xcode, not the Command Line Tools.

## Working in Xcode

Open **`IPSweep.xcodeproj`** and run the **IPSweep** scheme (⌘R). ⌘U runs the tests. The
**ipsweep-cli** scheme builds and runs the terminal tool.

| Target | What it is |
|---|---|
| `IPSweepCore` | Static framework with the scanning engine (no UI) |
| `IPSweep` | The SwiftUI app, linking `IPSweepCore` |
| `ipsweep-cli` | Command-line tool, linking `IPSweepCore` |
| `IPSweepCoreTests` | swift-testing unit tests |

The project is generated from **`project.yml`** with [XcodeGen](https://github.com/yonaskolb/XcodeGen).
New files under `Sources/` are picked up automatically when you regenerate. Change
settings in `project.yml`, not in Xcode's build-settings editor, then run:

```sh
make xcode        # regenerate IPSweep.xcodeproj (brew install xcodegen)
```

Builds are signed to run locally. To sign with your own identity, set `DEVELOPMENT_TEAM`
and `CODE_SIGN_IDENTITY` in `project.yml`.

## Building from the terminal

The Makefile finds `/Applications/Xcode.app` or `Xcode-beta.app` automatically; set
`XCODE=/path/to/Xcode.app` to override.

```sh
make run          # SwiftPM build of build/IPSweep.app, then open it
make test         # unit tests via SwiftPM
make xcode-build  # same app built through the Xcode project
make xcode-test   # tests through the Xcode project
make cli          # builds the command-line scanner
make icon         # re-render the app icon into the asset catalog
make install      # copies IPSweep.app into /Applications
```

`make app` and `make install` stamp the git commit (with `-dirty` for uncommitted changes)
and the build time into `Info.plist`; Xcode builds leave them out.

The first scan triggers macOS's Local Network permission prompt; allow it.

### CLI

```sh
ipsweep-cli                                   # scan the primary interface's subnet
ipsweep-cli --interface en0 --range 10.0.1.0/24,10.0.2.20-80
ipsweep-cli --community private               # SNMP community; --no-snmp turns it off
ipsweep-cli --json > scan.json
ipsweep-cli --ports 192.168.1.10 --profile wellKnown
ipsweep-cli --ports 192.168.1.10 --list 22,80,8000-8100
```

## MAC addresses on recent macOS

Recent macOS releases hide neighbour MAC addresses (the ARP table) from processes that lack
Apple's restricted `com.apple.developer.networking.topology-observation` entitlement, which
Apple grants only through provisioning; a locally signed build can't carry it.

In practice:

- **IPSweep.app launched from Finder or Dock** reads the ARP table normally, as tested on
  macOS 27.2.
- **`ipsweep-cli` run from a terminal** may see no MACs. It falls back to MACs that devices
  advertise about themselves (RAOP names, NetBIOS unit IDs), and ignores randomised IDs.
- If MACs are missing in the app, **Devices ▸ Read MAC Addresses as Administrator…** reads
  the ARP table as root after a password prompt.

## Layout

```
Sources/IPSweepCore/   scanning engine (no UI): addressing, discovery, model, export
Sources/IPSweep/       SwiftUI app: AppModel, LiveMonitor, persistence, views, Assets.xcassets
Sources/ipsweep-cli/   terminal front end
Tests/                 swift-testing unit tests for parsers and model logic
Packaging/Info.plist   bundle metadata (Local Network usage, Bonjour service types)
project.yml            XcodeGen spec for IPSweep.xcodeproj
Package.swift          SwiftPM manifest (same sources)
Scripts/make-icon.swift  renders the app icon
docs/screenshots/      README screenshots
```

Device history, including names, types, locations and notes, lives in
`~/Library/Application Support/IPSweep/devices.json`; the OUI cache sits beside it. A file that
can't be read is moved aside as `devices.unreadable-<time>.json` rather than overwritten.
Devices that use a rotating "private Wi-Fi" address get a new record each time the address
changes, so their names don't carry over.

## License

MIT. See [LICENSE](LICENSE).
