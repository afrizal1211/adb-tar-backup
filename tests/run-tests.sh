#!/usr/bin/env bash
# End-to-end test for adb-tar-backup using a fake adb backed by a local directory.
set -Eeuo pipefail
unset CDPATH

TOOL=${1:-$(cd "$(dirname "$0")/.." && pwd)/adb-tar-backup}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/adb-tar-backup-test.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

PHONE="$WORK/phone"
FAKE_ADB="$WORK/adb"
cat >"$FAKE_ADB" <<'FAKE'
#!/usr/bin/env bash
# Fake adb: maps quoted absolute device paths under $FAKE_PHONE.
set -Eeuo pipefail
phone=${FAKE_PHONE:?FAKE_PHONE is not set}
serial=
if [[ ${1:-} == -s ]]; then serial=$2; shift 2; fi
cmd=${1:-}
shift || true
if [[ -n ${FAKE_SERIAL:-} && $serial != "$FAKE_SERIAL" && $cmd != devices ]]; then
  printf "error: device '%s' not found\n" "$serial" >&2
  exit 1
fi
run_mapped() {
  local script=$1
  script=$(printf '%s' "$script" | sed "s|'/|'$phone/|g")
  exec bash -c "$script"
}
case $cmd in
  get-state)
    if [[ -n ${FAKE_NO_DEVICE:-} ]]; then printf 'error: no devices/emulators found\n' >&2; exit 1; fi
    printf 'device\n'
    ;;
  devices)
    printf 'List of devices attached\n'
    [[ -n ${FAKE_NO_DEVICE:-} ]] || printf 'FAKE123\tdevice\n'
    ;;
  shell|exec-out|exec-in)
    if [[ -n ${FAKE_SHELL_FAIL:-} ]]; then printf 'shell broken\n' >&2; exit 1; fi
    run_mapped "$1"
    ;;
  *) printf 'fake adb: unsupported command %s\n' "$cmd" >&2; exit 1 ;;
esac
FAKE
chmod +x "$FAKE_ADB"

export FAKE_PHONE="$PHONE"
mkdir -p "$PHONE/sdcard/DCIM/Camera" "$PHONE/sdcard/Music" "$PHONE/sdcard/DCIM/Thumbs"
printf 'photo one\n' >"$PHONE/sdcard/DCIM/Camera/a.jpg"
printf 'photo two\n' >"$PHONE/sdcard/DCIM/Camera/b space.jpg"
printf 'thumbnail\n' >"$PHONE/sdcard/DCIM/Thumbs/t.jpg"
printf 'song\n' >"$PHONE/sdcard/Music/s.mp3"

fail=0
ok() { printf 'ok - %s\n' "$1"; }
not_ok() { printf 'not ok - %s\n' "$1"; fail=1; }

# 1. Backup /sdcard/DCIM/Camera, excluding /sdcard/DCIM/Camera/b space.jpg
ARCHIVE="$WORK/camera.tar.gz"
if "$TOOL" backup --adb "$FAKE_ADB" --device FAKE123 -s /sdcard/DCIM/Camera \
    --exclude /sdcard/DCIM/Camera/b\ space.jpg -o "$ARCHIVE" 2>"$WORK/backup.log"; then
  ok "backup succeeds"
else
  not_ok "backup succeeds"; cat "$WORK/backup.log"
fi
[[ -s $ARCHIVE ]] && ok "archive exists and is non-empty" || not_ok "archive exists and is non-empty"
[[ ! -e "$ARCHIVE.partial."* ]] && ok "no partial file left" || not_ok "no partial file left"

LIST=$("$TOOL" list "$ARCHIVE")
printf '%s\n' "$LIST" | grep -qx 'source=/sdcard/DCIM/Camera' && ok "metadata records source" || not_ok "metadata records source"
printf '%s\n' "$LIST" | grep -qx 'Camera/a.jpg' && ok "list shows Camera/a.jpg" || not_ok "list shows Camera/a.jpg"
if printf '%s\n' "$LIST" | grep -q 'b space.jpg'; then not_ok "excluded file absent"; else ok "excluded file absent"; fi

# 2. Restore to a fresh phone-like destination
mkdir -p "$PHONE/sdcard/restored"
if "$TOOL" restore --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" /sdcard/restored 2>"$WORK/restore.log"; then
  ok "restore succeeds"
else
  not_ok "restore succeeds"; cat "$WORK/restore.log"
fi
[[ $(cat "$PHONE/sdcard/restored/Camera/a.jpg") == "photo one" ]] && ok "restored file content matches" || not_ok "restored file content matches"
[[ ! -e "$PHONE/sdcard/restored/Camera/b space.jpg" ]] && ok "excluded file not restored" || not_ok "excluded file not restored"
[[ ! -e "$PHONE/sdcard/restored/.adb-tar-backup.meta" ]] && ok "metadata not restored to device" || not_ok "metadata not restored to device"

# 3. Restore without DESTINATION uses source parent (/sdcard)
rm -rf "$PHONE/sdcard/DCIM"
if "$TOOL" restore --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" 2>"$WORK/restore-default.log"; then
  ok "restore with default destination succeeds"
else
  not_ok "restore with default destination succeeds"; cat "$WORK/restore-default.log"
fi
[[ $(cat "$PHONE/sdcard/DCIM/Camera/a.jpg") == "photo one" ]] && ok "default restore recreates source path" || not_ok "default restore recreates source path"

# 4. Restore refuses overwrite without --force
printf 'changed\n' >"$PHONE/sdcard/restored/Camera/a.jpg"
"$TOOL" restore --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" /sdcard/restored >/dev/null 2>&1 || true
if [[ $(cat "$PHONE/sdcard/restored/Camera/a.jpg") == "photo one" ]]; then
  not_ok "restore without --force must not overwrite"
else
  ok "restore without --force must not overwrite"
fi
if "$TOOL" restore --adb "$FAKE_ADB" --device FAKE123 --force "$ARCHIVE" /sdcard/restored >/dev/null 2>&1 \
   && [[ $(cat "$PHONE/sdcard/restored/Camera/a.jpg") == "photo one" ]]; then
  ok "restore --force overwrites"
else
  not_ok "restore --force overwrites"
fi

# 5. Backup /sdcard with exclude relative to the source
FULL="$WORK/sdcard.tar.zst"
if "$TOOL" backup --adb "$FAKE_ADB" -s /sdcard --exclude 'DCIM/Thumbs' -c zstd -o "$FULL" 2>"$WORK/full.log"; then
  ok "zstd backup succeeds"
else
  not_ok "zstd backup succeeds"; cat "$WORK/full.log"
fi
FULL_LIST=$("$TOOL" list "$FULL")
printf '%s\n' "$FULL_LIST" | grep -q 'DCIM/Camera/a.jpg' && ok "full backup includes camera" || not_ok "full backup includes camera"
if printf '%s\n' "$FULL_LIST" | grep -q 'DCIM/Thumbs'; then not_ok "relative exclude prunes directory"; else ok "relative exclude prunes directory"; fi

# 5b. Check compares archive against device
if "$TOOL" check --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" /sdcard/restored 2>"$WORK/check1.log"; then
  ok "check passes when device matches archive"
else
  not_ok "check passes when device matches archive"; cat "$WORK/check1.log"
fi
printf 'different size content here\n' >"$PHONE/sdcard/restored/Camera/a.jpg"
if "$TOOL" check --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" /sdcard/restored 2>"$WORK/check2.log"; then
  not_ok "check fails on size mismatch"
else
  ok "check fails on size mismatch"
fi
grep -q 'FAIL f Camera/a.jpg' "$WORK/check2.log" && ok "check reports failing entry" || { not_ok "check reports failing entry"; cat "$WORK/check2.log"; }
rm -f "$PHONE/sdcard/restored/Camera/a.jpg"
if "$TOOL" check --adb "$FAKE_ADB" --device FAKE123 "$ARCHIVE" /sdcard/restored 2>"$WORK/check3.log"; then
  not_ok "check fails on missing file"
else
  ok "check fails on missing file"
fi
grep -q 'missing' "$WORK/check3.log" && ok "check reports missing file" || { not_ok "check reports missing file"; cat "$WORK/check3.log"; }
"$TOOL" restore --adb "$FAKE_ADB" --device FAKE123 --force "$ARCHIVE" /sdcard/restored >/dev/null 2>&1
"$TOOL" check --adb "$FAKE_ADB" --device FAKE123 -v "$ARCHIVE" /sdcard/restored >"$WORK/check4.log" 2>&1
grep -q 'PASS f Camera/a.jpg' "$WORK/check4.log" && ok "check --verbose prints passing entries" || { not_ok "check --verbose prints passing entries"; cat "$WORK/check4.log"; }

# 6. Uncompressed (tar) backup and restore round trip
RAW="$WORK/raw.tar"
if "$TOOL" backup --adb "$FAKE_ADB" -s /sdcard/Music --no-compress -o "$RAW" 2>"$WORK/raw.log" \
   && "$TOOL" list "$RAW" | grep -qx 'Music/s.mp3'; then
  ok "uncompressed archive works"
else
  not_ok "uncompressed archive works"; cat "$WORK/raw.log"
fi

# 7. Missing source fails and leaves no archive
if "$TOOL" backup --adb "$FAKE_ADB" -s /sdcard/Nope -o "$WORK/nope.tar.gz" 2>"$WORK/nope.log"; then
  not_ok "missing source fails"
else
  ok "missing source fails"
fi
[[ ! -e "$WORK/nope.tar.gz" ]] && ok "failed backup leaves no archive" || not_ok "failed backup leaves no archive"

# 8. No device fails clearly
if FAKE_NO_DEVICE=1 "$TOOL" backup --adb "$FAKE_ADB" -s /sdcard -o "$WORK/x.tar.gz" 2>"$WORK/nodev.log"; then
  not_ok "no device fails"
else
  ok "no device fails"
fi
grep -q 'no adb device available' "$WORK/nodev.log" && ok "no device error message" || { not_ok "no device error message"; cat "$WORK/nodev.log"; }

# 9. Wrong serial fails
if FAKE_SERIAL=FAKE123 "$TOOL" backup --adb "$FAKE_ADB" -d WRONG -s /sdcard -o "$WORK/x.tar.gz" 2>"$WORK/wrong.log"; then
  not_ok "wrong serial fails"
else
  ok "wrong serial fails"
fi

# 10. Restore creates a missing destination directory
if "$TOOL" restore --adb "$FAKE_ADB" "$ARCHIVE" /sdcard/new/place 2>"$WORK/dest.log" \
   && [[ $(cat "$PHONE/sdcard/new/place/Camera/a.jpg") == "photo one" ]]; then
  ok "restore creates missing destination"
else
  not_ok "restore creates missing destination"; cat "$WORK/dest.log"
fi

# 11. Usage errors exit 2
set +e
"$TOOL" backup --adb "$FAKE_ADB" >/dev/null 2>&1; rc=$?
set -e
[[ $rc -eq 2 ]] && ok "missing output exits 2" || not_ok "missing output exits 2 (got $rc)"

# 12. Corrupt archive fails cleanly
printf 'not an archive\n' >"$WORK/bad.tar.gz"
if "$TOOL" list "$WORK/bad.tar.gz" >/dev/null 2>&1; then not_ok "corrupt archive fails"; else ok "corrupt archive fails"; fi

if ((fail)); then
  printf 'FAILED\n' >&2
  exit 1
fi
printf 'ALL TESTS PASSED\n'
