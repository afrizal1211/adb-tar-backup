# adb-tar-backup

Stream files off an Android device into a tar archive over adb, and stream them
back after a reset. No intermediate copy on the phone or PC.

Includes:

- `adb-tar-backup`: CLI tool (backup, restore, check, list, devices).
- `adb-tar-gui`: Tkinter GUI front-end that wraps the CLI.

## Features

- Direct streaming: `adb exec-out` + device `tar -cf -` on backup,
  `adb exec-in` + device `tar -xf -` on restore.
- Compression on the PC: `none`, `gzip` (default), `xz`, `bzip2`, `zstd`.
- Atomic backup output: writes a hidden temporary file and renames it only on
  success.
- Restore is safe by default: no overwrite (`-k`), rejects absolute and `..`
  entries, skips the metadata member.
- `--force` restore overwrites existing files.
- `check` verifies every archive entry exists on the device with exact size.
- `list` shows archive metadata and entries.
- GUI: device picker, Backup / Restore / Check tabs, live log, progress bar,
  cancel.

## Requirements

PC:

- `bash`
- `adb` (Android SDK platform-tools)
- `tar` and the compressor for the chosen format (`gzip`, `xz`, `bzip2`, `zstd`)
- Python 3 with Tkinter for the GUI (optional)

Android device:

- USB debugging enabled and computer authorized
- `tar` available in the Android shell (toybox tar on modern Android)

## Install

```sh
git clone https://github.com/afrizal1211/adb-tar-backup.git
cd adb-tar-backup
chmod +x adb-tar-backup adb-tar-gui
```

Add the directory to `PATH` if you want to run the tools from anywhere.

## CLI usage

```text
adb-tar-backup backup [options] [-o] ARCHIVE
adb-tar-backup restore [options] ARCHIVE [DESTINATION]
adb-tar-backup check [options] ARCHIVE [DESTINATION]
adb-tar-backup list ARCHIVE
adb-tar-backup devices
```

### Check connected devices

```sh
./adb-tar-backup devices
```

### Backup

Back up selected folders (repeat `--source`, quote `--exclude`):

```sh
./adb-tar-backup backup \
  -s /sdcard/DCIM \
  -s /sdcard/Pictures \
  -s /sdcard/Download \
  -s /sdcard/Documents \
  --exclude '/sdcard/Android' \
  -o ~/backups/android-backup.tar.gz
```

Default source is `/sdcard`. Default compression is `gzip`.

Options:

| Option | Meaning |
|---|---|
| `-d, --device SERIAL` | Pick a device when several are connected |
| `-s, --source PATH` | Device path to back up (repeatable) |
| `--exclude PATTERN` | Exclude path or glob below a source (repeatable) |
| `-c, --compression TYPE` | `none`, `gzip`, `xz`, `bzip2`, `zstd` |
| `-z, --compress` | Alias for `--compression gzip` |
| `--no-compress` | Alias for `--compression none` |
| `--no-verify` | Skip archive verification after backup |
| `--adb PATH` | Use a specific `adb` executable |
| `-o, --output ARCHIVE` | Output archive path |

Backup prints a summary and verifies the archive by default.

Note: sources are archived relative to their parent. Backing up `/sdcard/DCIM`
stores entries as `DCIM/...`, so restore puts them back under `/sdcard`.

### List an archive

```sh
./adb-tar-backup list ~/backups/android-backup.tar.gz
```

### Restore

```sh
./adb-tar-backup restore ~/backups/android-backup.tar.gz
```

Destination defaults to the source's parent (`/sdcard` for `/sdcard/DCIM`).
Restore does not overwrite existing files by default. To overwrite:

```sh
./adb-tar-backup restore --force ~/backups/android-backup.tar.gz
```

Restore to a different directory:

```sh
./adb-tar-backup restore ~/backups/android-backup.tar.gz /sdcard/RestoreTest
```

### Verify restored files

```sh
./adb-tar-backup check ~/backups/android-backup.tar.gz
./adb-tar-backup check --verbose ~/backups/android-backup.tar.gz /sdcard
```

`check` compares every file entry in the archive against the device. An entry
passes when it exists and its byte size matches. Exit code 0 means all pass, 1
means any failure.

### Exit status

`0` success, `1` error, `2` usage error.

## GUI usage

```sh
./adb-tar-gui
```

The GUI has three tabs:

- **Backup**: add source paths and excludes, choose compression, archive path,
  and optional verification.
- **Restore**: choose an archive, optional destination, overwrite toggle, and
  list archive contents.
- **Check**: choose an archive and optional destination to verify device files.

A live log pane shows the exact command and tool output. Cancel stops the
running job.

Use `--tool PATH` to point the GUI at a different `adb-tar-backup` binary:

```sh
./adb-tar-gui --tool /path/to/adb-tar-backup
```

## Notes after restore

Files restored by shell/tar may not appear in Gallery immediately. The
MediaStore scanner usually indexes them shortly after, or after reopening the
gallery app. Apps that cache thumbnails may need their cache cleared or the app
relaunched.

Hidden cache directories such as `.thumbnails` are normally not indexed and
are skipped by media apps.

## Tests

CLI tests (fake adb, no device needed):

```sh
bash tests/run-tests.sh
```

GUI tests (need a display; use `SKIP_GUI_INTERACTION=1` to run helper checks
only):

```sh
python3 tests/gui-tests.py
```

## License

MIT. See [LICENSE](LICENSE).
