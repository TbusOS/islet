# islet

[English](README.md) | [简体中文](README.zh-CN.md) | [Website](https://tbusos.github.io/islet/)

islet is a native macOS app for working with Claude Code sessions that run on
another Mac. The sessions keep running on that Mac (the "host"); islet shows
their live terminal screens, lets you type into them, and tells you when one
needs you. Close the laptop, open it again, and the sessions are still there.

It is an early version (0.6). Download it from the
[Releases](https://github.com/TbusOS/islet/releases) page (Apple silicon Mac,
macOS 26). Look around with made-up sessions first, or connect your own Mac. You
can also [build it from source](#build-from-source).

islet is an independent project. It is not affiliated with, endorsed by, or
sponsored by Anthropic. Claude and Claude Code are trademarks of Anthropic, PBC.

## What it looks like

The window has a sidebar with one card per session (name, working directory,
model, and state: working, waiting for your approval, done, or stopped), and a
main area with the session's real terminal screen, rendered by
[Ghostty](https://ghostty.org)'s terminal engine. Below the terminal is an input
box. You can split the main area to watch several sessions side by side.

![islet style: sessions on the left, a session waiting for approval on the right](screenshots/en-main-islet.png)

islet has two styles. **islet** (above) is a dark glass window. **macOS Native**
uses the system look and follows Light or Dark mode:

| macOS Native, Light | macOS Native, Dark |
|---|---|
| ![macOS Native style in Light mode](screenshots/en-main-native-light.png) | ![macOS Native style in Dark mode](screenshots/en-main-native-dark.png) |

Settings > Appearance chooses the style, Light or Dark, the interface text size
(Small to Extra Large), the terminal font size and the language:

![Settings, Appearance pane](screenshots/en-settings-appearance.png)

All screenshots show the built-in demo. To look around without a host, start
islet and choose **See a Demo**: it fills the window with made-up
sessions.

### Someone to play with

Until a host is added, the home page belongs to a small islander. Poke it, drag
it around, throw it; click it and it does a trick. You can give it a name.

![The home page: the islander in the middle of an empty window](screenshots/en-home.png)

**Play with It** turns the Mac's camera on, and it copies you: tilting and
turning your head, blinking, where you look, opening your mouth, sticking out
your tongue, waving, and hand signs with all five fingers. The first time it
sees a sign it has to think; after that it knows it. Play as long as you like.
The camera is off until you click that button. Pictures are analyzed on your Mac, by Apple's
Vision framework and three small models that come with the app, and are never
saved or sent anywhere. The camera turns itself off after a minute with nobody in front of it, or when you leave the page
or lock the screen.

**Teach It Your Hand:** it shows 13 signs, you copy each one, and in about 40
seconds it has learned how your hand looks. It then checks itself: what it
learned is only used for signs it could not read before. It keeps numbers
about your finger joints, on your Mac, no pictures. *Forget What It Learned*
deletes them.

**Rock paper scissors:** click the button, or hold up a fist until the islander
asks, and keep holding it. It counts "rock, paper, scissors", and you show your
hand on the third word. The islander has made up its mind before it sees yours,
so it never cheats, but it does remember your habits and gets harder to beat.
Make a fist for the next round, wave to stop. It also works without the camera:
right-click the islander. Hold
your palm up to the camera for a **high five**, or hold your hand out to
**shake hands**: its hand comes out of the window towards you.

![Rock paper scissors with the islander](screenshots/en-game.png)

## Features

- **Sessions on another Mac.** Attach to running Claude Code sessions, see the
  real screen, type, approve or deny requests. Start new sessions (⌘N) with a
  directory, model, effort and permission mode, or resume an earlier
  conversation. Rename, end, archive.
- **Know when you are needed.** Notifications and a Dock badge with the number
  of sessions waiting for you. Five events (waiting for you, done, stopped or
  failed, disconnected from the host for over a minute, usage at 80% and 95%);
  the banner and the sound can be turned on or off for each.
- **Split view.** Split right (⌘D) or down (⇧⌘D), move between panes, zoom one.
- **Command palette (⌘K).** Jump to a session or run an action. ⌃Tab goes to
  the most recently used session, ⌘1–⌘9 to a card.
- **Input that does not get lost.** Drafts are saved per session. Input typed
  while a session is busy or disconnected waits in a tray and is sent later.
  ↑ recalls earlier prompts.
- **Keyboard passthrough (⇧⌘A).** Send every key straight to the terminal, for
  full-screen programs and menus.
- **Files both ways.** Paste, drag, pick or screenshot images and files into a
  session; they are
  uploaded to the host and their paths are sent with your message (up to 8 MB
  each). ⌘-click a path on screen, or type it in ⌘K, to fetch a file from the
  host, preview it, and save it locally.
- **Clipboard between the two Macs.** Copy terminal text, or the last reply
  (⌥⌘C), to the local clipboard. Push your clipboard to the host (⇧⌘C) or pull
  the host's back (⇧⌘V). Automatic sync is optional and off by default;
  items marked concealed or transient by macOS are never synced.
- **Usage at a glance.** Model, context use and plan usage reported by Claude
  Code, per session and per host.
- **Two ways to connect**: over SSH, or directly over Tailscale through a small
  service on the host (see below).

The interface is available in English and Simplified Chinese. It follows the
system language by default; to change it, open Settings → Appearance →
Language. Menu items provided by macOS switch after islet restarts.

## Requirements

**The Mac running islet**

- macOS 26 or later (`platforms` in `Package.swift`).
- To build: the full Xcode app with the macOS 26 SDK or newer (islet is
  developed with Xcode 27.3); the command line tools alone are not enough.

**The host (the Mac where the sessions run)**

- macOS. herdr-core also runs on Linux and islet's checks accept a Linux host,
  but only macOS hosts have been tested, and the clipboard features need macOS.
  For direct connections, `islet-hostd` needs macOS 26 or later.
- Claude Code, installed and signed in.
- [herdr-core](https://github.com/herdrdev/herdr-core) (`hc`), which keeps the
  terminal sessions running. Install it on the host with:

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ```

  islet looks for it at `~/.local/bin/hc` by default; you can change the path
  when adding the host. Uploading files and the clipboard need a herdr-core
  that supports `put_chunks` and `machine.exec`; if yours is older, islet says
  so and asks you to run `hc update`.

## Connecting to a host

When there is no host yet, islet offers SSH, Tailscale direct, and the demo.
Both connection methods end with the same checks (can it reach the host, is
herdr-core there, is Claude Code installed and signed in) and say what to fix
when one fails.

### Over SSH

1. On the host, turn on Remote Login (System Settings → General → Sharing).
2. In islet, choose SSH and fill in the host's address, port and user name.
   An optional jump host is supported.
3. Sign in with either a private key file you pick, or a password used once:
   islet then generates its own Ed25519 key, adds the public key to the host's
   `~/.ssh/authorized_keys`, and uses the key from then on. The password is not
   stored.
4. The first time, islet shows the host key fingerprint and waits for you to
   confirm it. If the fingerprint changes later, islet stops and asks again.

islet has its own SSH client (SwiftNIO SSH) and does not read `~/.ssh/config`.

### Directly over Tailscale

Use this when both Macs are on the same [Tailscale](https://tailscale.com)
network. islet does not include Tailscale; install it on both Macs yourself.

1. On the host, run:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/TbusOS/islet/main/scripts/install-hostd.sh | sh
   ```

   [The script](scripts/install-hostd.sh) downloads `islet-hostd` (one program
   for Apple silicon and Intel) from this repository's releases, checks its
   SHA-256, puts it in `~/.local/bin`, and starts it now and at every login. It
   does not need `sudo`. At the end it prints the host's Tailscale address, the
   port (47811) and a 6-digit pairing code.
2. In islet, choose Tailscale direct, enter the address (a 100.x address or the
   MagicDNS name) and the port, and type the pairing code.

The code works once, for 10 minutes, and allows 5 wrong tries. Pairing gives
islet a long-term token; after that, every connection starts with the token.

- **Upgrade**: run the same command again. Paired devices stay paired, and
  running sessions are not interrupted.
- **Another port**: `… | sh -s -- --port 5000`. Upgrades keep it.
- **Tailscale off or a new address**: the service checks every 5 seconds. It
  stops listening when the Tailscale address is gone and starts again when there
  is one.
- **After a restart**: the service starts when you log in to the host's desktop,
  not before. If someone switches `islet-hostd` off under System Settings →
  General → Login Items & Extensions, it does not start.
- **Uninstall**: `~/.local/bin/islet-hostd uninstall`. Add `--purge` to delete the
  paired devices and logs too.

`~/.local/bin/islet-hostd` commands:

| Command | What it does |
|---|---|
| `status` | Tell whether the service runs, on which address, and where its log is |
| `pair` | Print a new pairing code (the old one stops working) |
| `devices` | List paired devices |
| `revoke <device>` / `revoke all` | Revoke a device; its open connections close |
| `install` / `uninstall` | Turn the background service on (or restart it) / remove it |
| `up` | Run in this terminal only, without installing anything |
| `serve --listen <address:port>` | Run only the service, for use under your own launchd agent |
| `check-listen <address>` | Tell whether an address is allowed for listening, without binding |
| `version` | Print the version |

## Build from source

```sh
git clone https://github.com/TbusOS/islet.git
cd islet
./scripts/bundle.sh      # builds build/Islet.app (sandboxed, ad-hoc signed)
open build/Islet.app
```

`bundle.sh` uses `/Applications/Xcode.app`; set `DEVELOPER_DIR` to use another
Xcode. Swift Package Manager downloads the dependencies on the first build,
including the prebuilt GhosttyKit library from libghostty-spm's GitHub release.

The same package builds two command line tools:

```sh
swift build -c release --product islet-hostd   # the host service for direct connections
swift build -c release --product islet-probe
.build/release/islet-probe selftest            # offline self-tests, no host needed
```

`islet-hostd` targets macOS 26 (the package's deployment target) and the CPU
architecture of the Mac you build it on; for an Intel host, add
`--arch x86_64`. To install the one you built, run
`.build/release/islet-hostd install` on the host.

## Security and privacy

**Where your secrets are**

| What | Where |
|---|---|
| islet's SSH private key | The macOS Keychain on your Mac, service `<bundle id>.ssh-key` |
| The token for a direct connection | The macOS Keychain on your Mac, service `<bundle id>.direct-token` |
| SSH password | Not stored; used once to install islet's public key |
| Tokens on the host | Only their SHA-256 hashes, in `~/.local/state/islet-hostd/devices.json` (directory mode 700, file mode 600) |
| Host list and settings | islet's preferences (no keys or tokens in them) |

**What `islet-hostd` listens on**

It refuses to listen anywhere except `127.0.0.1`, `::1`, and the host's own
Tailscale addresses (100.64.0.0/10 or fd7a:115c:a1e0::/48 on a Tailscale
interface). `0.0.0.0`, `::` and local network addresses are rejected with a
reason. Without a valid token, or a current pairing code, a client can do
nothing. `islet-hostd` does not add its own TLS: traffic is protected by
Tailscale's WireGuard encryption, so do not expose its port outside Tailscale.
Its log replaces tokens and pairing codes with `…`.

**Where your data goes**

- islet connects only to the hosts you add. It has no server of its own and
  sends no analytics.
- Terminal output, your input, uploaded files, fetched files and clipboard
  contents travel between your Mac and the host, inside SSH or inside
  Tailscale.
- Uploaded files are stored on the host in herdr-core's state directory
  (`~/.local/state/herdr-core/default/files/<session>/`) and are deleted when
  the session is removed from herdr-core (`hc rm`). Sessions that islet starts
  get a permission rule that lets Claude read the `files` directory without
  asking (`--allowedTools 'Read(//<files directory>/**)'`).
- To show models, context use, recent directories and earlier conversations,
  islet runs a small read-only helper on the host that reads Claude Code's local
  files. It does not change them.
- The clipboard is only sent when you push or pull, or when you turn on
  automatic sync.
- The app runs in the macOS App Sandbox, with network client access and access
  to files you choose.

## License

islet is licensed under the [Apache License 2.0](LICENSE). See
[NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the
third-party software it uses and ships.

herdr-core, Claude Code and Tailscale are separate products that you install
yourself; they are not part of islet.
