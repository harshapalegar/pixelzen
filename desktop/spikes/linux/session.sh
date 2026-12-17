#!/usr/bin/env bash
# For a disposable CI worker only. Never inherit a user's bus or desktop.
set -euo pipefail
[[ $(id -u) != 0 ]]
lab=$(cd "$(dirname "$0")" && pwd)
out=${ZEN_OUT:-$lab/out}
bin=$lab/target/debug/selftest
if [[ ${2:-} != inside ]]; then
    unset DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS AT_SPI_BUS_ADDRESS PULSE_SERVER
    export XDG_RUNTIME_DIR
    XDG_RUNTIME_DIR=$(mktemp -d)
    export HOME=$XDG_RUNTIME_DIR/home
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR/zen-control" "$out"
    export ZEN_OUT=$out ZEN_SPIKE_LAB=disposable
    exec dbus-run-session -- bash "$lab/session.sh" "$1" inside
fi
cd "$out"
umask 077
# Stop everything started here on the way out: Xvfb, the compositor, PipeWire and the fixtures otherwise keep the
# step's log pipe open, and the job hung until it was cancelled.
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
export LIBGL_ALWAYS_SOFTWARE=1 GSK_RENDERER=cairo QT_QUICK_BACKEND=software
export LANG=C.UTF-8 XDG_SESSION_TYPE=wayland
case "$1" in
    x11)
        export XDG_SESSION_TYPE=x11 XDG_CURRENT_DESKTOP=Openbox DISPLAY=:97
        Xvfb "$DISPLAY" -screen 0 1920x1080x24 -nolisten tcp &
        sleep 1
        openbox &
        export ZEN_VERSIONS
        ZEN_VERSIONS=$(dpkg-query -W xvfb openbox libgtk-4-1 pipewire pipewire-pulse at-spi2-core python3-pyqt6)
        ;;
    gnome)
        export XDG_CURRENT_DESKTOP=GNOME
        gnome-shell --headless --virtual-monitor 1920x1080 --wayland --wayland-display=wayland-0 &
        ;;
    kde)
        export XDG_CURRENT_DESKTOP=KDE KDE_SESSION_VERSION=6
        kwin_wayland --virtual --width 1920 --height 1080 --socket wayland-0 &
        ;;
    *) exit 2 ;;
esac
if [[ $1 != x11 ]]; then
    export WAYLAND_DISPLAY=wayland-0
    export ZEN_VERSIONS
    ZEN_VERSIONS=$(rpm -qa | grep -E '^(kwin-|gnome-shell-|mutter-|gtk4-|xdg-desktop-portal-|pipewire-|at-spi2-core-|firefox-|chromium-|qt6-qtbase-)' | sort)
    for _ in {1..100}; do
        [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] && break
        sleep .2
    done
    if [[ ! -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]]; then
        export ZEN_NO_DISPLAY="headless $1 compositor produced no Wayland socket"
    fi
fi
dbus-update-activation-environment --all
pipewire &
sleep 1
wireplumber &
pipewire-pulse &
sleep 2
if pactl load-module module-null-sink sink_name=zenlab; then
    pacat --playback --device=zenlab --stream-name=ZenSpike --channels=2 --raw < /dev/zero &
    export ZEN_AUDIO_PID=$!
fi
if [[ $1 != x11 && -z ${ZEN_NO_DISPLAY:-} ]]; then
    # Activate the per-user backend via D-Bus. Desktop services here have no systemd user manager.
    /usr/libexec/xdg-desktop-portal &
    sleep 2
    grant() {
        gdbus call --session --dest org.freedesktop.impl.portal.PermissionStore \
          --object-path /org/freedesktop/impl/portal/PermissionStore \
          --method org.freedesktop.impl.portal.PermissionStore.SetPermission \
          "$1" true "$2" "" "['yes']" || echo "Cannot seed $1 permission"
    }
    grant screenshot screenshot
    if [[ $1 == kde ]]; then grant kde-authorized remote-desktop; fi
    gdbus introspect --session --dest org.freedesktop.portal.Desktop \
        --object-path /org/freedesktop/portal/desktop > portals.log || echo "portal unavailable"
fi

status=0
set_status() {
    gdbus call --session --dest org.a11y.Bus --object-path /org/a11y/bus \
        --method org.freedesktop.DBus.Properties.Set org.a11y.Status "$1" "<$2>" || echo "Cannot set $1"
}
accessibility() {
    gsettings set org.gnome.desktop.interface toolkit-accessibility "$1" || echo "No GNOME toolkit key"
    set_status IsEnabled "$1"
    set_status ScreenReaderEnabled "$1"
    sleep 2
}
start_apps() {
    python3 "$lab/fixture.py" --qt &
    export ZEN_QT6_PID=$!
    local url="file://$lab/fixture.html"
    local browser
    for browser in chromium chromium-browser google-chrome; do
        if command -v "$browser"; then
            "$browser" --user-data-dir="$HOME/chrome-$1" --no-first-run --no-default-browser-check \
                --disable-background-networking --ozone-platform="$XDG_SESSION_TYPE" "${flags[@]}" "$url" &
            export ZEN_CHROMIUM_PID=$!
            break
        fi
    done
    if command -v firefox; then
        mkdir "$HOME/ff-$1"
        firefox --no-remote --profile "$HOME/ff-$1" "$url" &
        export ZEN_FIREFOX_PID=$!
    fi
    if command -v electron; then
        electron "${flags[@]}" "$lab/fixture.cjs" &
        export ZEN_ELECTRON_PID=$!
    fi
    python3 "$lab/fixture.py" &
    export ZEN_FIXTURE_PID=$!
    sleep 5
}
sample() {
    "$bin" --toolkits || status=1
    mv results.json "results-$1.json"
}
stop_apps() {
    for pid in "$ZEN_QT6_PID" "${ZEN_FIREFOX_PID:-}" "${ZEN_CHROMIUM_PID:-}" "${ZEN_ELECTRON_PID:-}"; do
        if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" || true
            wait "$pid" || true
        fi
    done
}
if [[ -z ${ZEN_NO_DISPLAY:-} ]]; then
    flags=()
    accessibility false
    start_apps initial
    sample initial
    accessibility true
    sample live
    stop_apps
    kill "$ZEN_FIXTURE_PID" || true
    wait "$ZEN_FIXTURE_PID" || true
    rm -f "$XDG_RUNTIME_DIR/zen-control/fixture"
    export GTK_A11Y=atspi QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1
    flags=(--force-renderer-accessibility)
    start_apps forced
    sample forced
    stop_apps
fi
"$bin" || status=1
exit "$status"
