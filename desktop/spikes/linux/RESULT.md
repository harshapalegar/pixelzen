# Controlling Linux: result

**Status, 16 December 2026: built, not yet run on Linux.** The self-test needs a Linux desktop: the CI job
(`.github/workflows/spike-linux.yml`: X11, GNOME and KDE) or a PC. Nothing below is proven until its `results.json` files
are linked here, and the plan's promises for Linux (§4) wait for them.

Shown so far, on a Mac: the code passes clippy for Linux with no warnings, with PipeWire too (the builder's run), and its
3 unit tests pass.

| Question | GNOME Wayland and KDE Wayland | X11 |
|---|---|---|
| Hold to talk | GlobalShortcuts portal: press and release seen apart, and still bound after a restart | XInput2 raw keys, no root |
| Any desktop | `--toggle` from a second copy, over D-Bus | same |
| Reading and pressing | AT-SPI: list, action, text, stale refused, password role never read. GTK4, Qt6, Firefox, Chromium and Electron, before and after accessibility is turned on | same |
| Typing and clicking | RemoteDesktop portal with libei, restore token | XTest |
| Window in front | to be learned | window manager |
| Screenshots | ScreenCast with restore token, Screenshot portal | GetImage |
| Passwords | refuses unless every window on screen is known to be safe | same |
| Other apps' sound | per stream, put back after a crash | same |
| Person or Zen | no passive way to watch input | XTest's device told apart from real ones |
| The brain | ends with the app | same |

CI answers the portals' questions ahead of time (a throwaway permission store), so it can't show **how often a person is
asked**. That needs a real session.

## What only a PC shows
On GNOME 48 or later, then KDE Plasma 6:
1. `selftest --listen`, then hold the shortcut for two seconds: press and release arrive apart.
2. Run it twice, then after logging out and in: count how often the desktop asks for permission.
3. Chrome and a GTK app already open when accessibility is switched on: do their controls appear without a restart?
4. Type into an app with a non-Latin keyboard layout.
5. With an NVIDIA card: a screenshot, then the pill spike.
