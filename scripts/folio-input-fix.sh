#!/bin/sh
# HP Elite Folio (SC8180X) KDE Plasma Wayland input calibration helper.
#   1. Works around KWin 6.3.x QMatrix4x4 row/column transposition (KDE Bug 521464):
#      passing the row-major 180-degree matrix ("-1,0,1,0,0,-1,1,0,0,0,1,0,0,0,0,1")
#      via D-Bus makes KWin apply the column-major 180-degree matrix
#      ("-1,0,0,0,0,-1,0,0,1,1,1,0,0,0,0,1") to "Wacom HID 497A Finger" ONLY,
#      compensating for the 180-degree rotated eDP panel while leaving the Wacom Pen untouched.
#   2. Ensures "hid-over-i2c 06CB:CD74 Touchpad" scrollFactor defaults to 0.15 if
#      still at stock 1.0 (preserving any custom user override).

[ -n "${WAYLAND_DISPLAY:-}" ] || exit 0
command -v busctl >/dev/null 2>&1 || exit 0

apply_once() {
    DEVS="$(busctl --user get-property org.kde.KWin /org/kde/KWin/InputDevice org.kde.KWin.InputDeviceManager devicesSysNames 2>/dev/null || true)"
    [ -n "$DEVS" ] || return 1

    FOUND_FINGER=0
    for dev in $(printf '%s\n' "$DEVS" | grep -oE 'event[0-9]+'); do
        name="$(busctl --user get-property org.kde.KWin "/org/kde/KWin/InputDevice/$dev" org.kde.KWin.InputDevice name 2>/dev/null || true)"
        case "$name" in
            *'"Wacom HID 497A Finger"'*)
                FOUND_FINGER=1
                cur_mat="$(busctl --user get-property org.kde.KWin "/org/kde/KWin/InputDevice/$dev" org.kde.KWin.InputDevice calibrationMatrix 2>/dev/null || true)"
                case "$cur_mat" in
                    *'"-1,0,0,0,0,-1,0,0,1,1,1,0,0,0,0,1"'*) ;;
                    *)
                        busctl --user -- set-property org.kde.KWin "/org/kde/KWin/InputDevice/$dev" org.kde.KWin.InputDevice calibrationMatrix s "-1,0,1,0,0,-1,1,0,0,0,1,0,0,0,0,1" 2>/dev/null || true
                        ;;
                esac
                ;;
            *'"hid-over-i2c 06CB:CD74 Touchpad"'*)
                cur_sf="$(busctl --user get-property org.kde.KWin "/org/kde/KWin/InputDevice/$dev" org.kde.KWin.InputDevice scrollFactor 2>/dev/null || true)"
                case "$cur_sf" in
                    "d 1"|"d 1.0"|"d 1 "*|"d 1.0 "*)
                        busctl --user -- set-property org.kde.KWin "/org/kde/KWin/InputDevice/$dev" org.kde.KWin.InputDevice scrollFactor d 0.15 2>/dev/null || true
                        ;;
                esac
                ;;
        esac
    done
    [ "$FOUND_FINGER" -eq 1 ]
}

i=0
while [ "$i" -lt 20 ]; do
    if apply_once; then
        sleep 3
        apply_once || true
        exit 0
    fi
    sleep 1
    i=$((i + 1))
done
exit 0
