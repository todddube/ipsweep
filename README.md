# IPSweep

A native macOS LAN scanner written in Swift and SwiftUI. It finds every device on your
network, works out what each one is, and remembers them, so you notice when something new
joins.

It is built on native macOS networking APIs with no third-party dependencies. Device
classification, port lists and UI are original to this project, and manufacturer names
come from the public IEEE OUI registry.

## Features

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
  each shown with an SF Symbol.
- **Device records:** custom names, notes, a Known/Unknown flag, hidden and watched devices,
  and first/last-seen times, all persisted across launches. Duplicate MACs are flagged.
- **History window:** a day-by-day log of first sightings, arrivals and departures with a
  24-hour summary, kept for a configurable period.
- **Alerts** through Notification Center for new devices, watched devices coming and going,
  and optionally any departure. Optional automatic rescans and an online count on the Dock icon.
- **Ping tool** with per-reply times, loss and min/avg/max, plus a latency column.
- **Port scanner** with common, well-known (1–1024), full, or custom profiles.
- **Wake-on-LAN**, plus open in browser, SSH, VNC or SMB.
- **Menu bar extra** with a live device list.
- **Export** to CSV, TSV, HTML, JSON or a plain list, optionally saved automatically after
  every scan. **Import** device lists (`IP [MAC] [name]` per line), saved JSON scans, and
  custom names and notes (a portable plist).
- **Customisable table:** show, hide and reorder columns, including Hostname, IPv6 and Latency.
- **`ipsweep-cli`**, a terminal front end that uses the same engine.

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
Sources/IPSweep/       SwiftUI app: AppModel, persistence, views, Assets.xcassets
Sources/ipsweep-cli/   terminal front end
Tests/                 swift-testing unit tests for parsers and model logic
Packaging/Info.plist   bundle metadata (Local Network usage, Bonjour service types)
project.yml            XcodeGen spec for IPSweep.xcodeproj
Package.swift          SwiftPM manifest (same sources)
Scripts/make-icon.swift  renders the app icon
```

Device history lives in `~/Library/Application Support/IPSweep/devices.json`; the OUI
cache sits beside it.

## License

MIT. See [LICENSE](LICENSE).
