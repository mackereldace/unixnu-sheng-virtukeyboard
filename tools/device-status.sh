#!/bin/sh
# A read-only, one-shot check for a running UniXNU system. No sudo, no files.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
cover="$(sysctl -n kern.unixnu_keyboard_cover 2>/dev/null || true)"
led="$(sysctl -n kern.unixnu_vhid_leds 2>/dev/null || true)"
registry() {
    if ! items="$(ioreg -p IOService -r -c "$1" -d 1 2>/dev/null)"; then
        echo unknown
    elif printf '%s\n' "$items" | grep -Fq "<class $1,"; then
        echo yes
    else
        echo no
    fi
}
job_state() {
    if summary="$(launchctl print "$1" 2>/dev/null)"; then
        printf '%s\n' "$summary" | awk '$1=="state" && $2=="=" { print $3; found=1; exit } END { if (!found) print "unknown" }'
    else
        echo unavailable
    fi
}
live="$(registry ShengKeyboardCover)"
hid="$(registry ShengVirtualKeyboard)"
case "$cover/$live" in
    1/*|0/yes) state=attached ;;
    0/no) state=detached ;;
    *) state=unknown ;;
esac
case "$hid/$led" in
    yes/1) caps=on ;;
    yes/0) caps=off ;;
    *) caps=unknown ;;
esac
info=/private/var/ngpu/bin/UniXNUKeyboardAgent.app/Contents/Info.plist
version=unavailable
if [ -r "$info" ]; then
    version="$(plutil -extract CFBundleVersion raw -o - "$info" 2>/dev/null || echo unknown)"
fi
printf 'cover=%s\ncover_service=%s\nvirtual_hid=%s\ncaps_lock=%s\n' "$state" "$live" "$hid" "$caps"
printf 'panel_build=%s\npanel_job=%s\nhid_job=%s\n' "$version" \
    "$(job_state "gui/$(id -u)/org.unixnu.tablet-keyboard")" \
    "$(job_state system/org.unixnu.tablet-keyboard.hid)"
