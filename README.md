# Obliterator

English | [繁體中文](README.zh-TW.md)

Obliterator is a macOS app that finds files you may no longer need (duplicates, large files, old installers, archives, AI and automation artifacts) and moves the ones you pick to the Trash, where you can restore them. It also has a LINE for Mac health check. It never deletes files directly.

> [!NOTE]
> Release builds are ad-hoc signed and **not notarized** by Apple, so macOS may block the first launch. See [First launch](#first-launch).

## Download

1. Go to the [latest release](https://github.com/stanleyoho/obliterator/releases/latest) and download `Obliterator-<version>.dmg`, for example `Obliterator-1.0.0.dmg`.
2. Open the DMG and drag Obliterator to **Applications**.
3. Do the one-time steps in [First launch](#first-launch).

To check the download, put the `.sha256` file from the same release next to the DMG and run:

```zsh
cd ~/Downloads
shasum -a 256 -c Obliterator-1.0.0.dmg.sha256
```

It prints `Obliterator-1.0.0.dmg: OK` when the file is intact. Replace `1.0.0` with the version you downloaded.

Releases tagged `-rc` (for example `v1.0.0-rc.1`) are pre-release test builds. Normal users should take the latest release.

Obliterator runs only on Macs with Apple silicon (arm64) and macOS 14 or later. See [Requirements](#requirements).

## First launch

Obliterator is ad-hoc signed and **not notarized** by Apple, so macOS may warn you the first time you open it. This is expected for an app that is not notarized; it is not a sign of a bad download. The steps below follow Apple's guide, [Open a Mac app from an unknown developer](https://support.apple.com/en-us/102445). On macOS 27.0.1 with an existing user account, a tester downloaded v1.0.0-rc.2 using Chrome, opened the app after the warning, and saw scan results. First launch on a new Mac or a new user account and permission prompts have yet to be fully tested. The exact dialog wording has yet to be verified.

**macOS 15 and later**

1. Open Obliterator from Applications. When macOS warns that it cannot verify the app, click **Done**, not **Move to Trash**.
2. Open **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to Obliterator.
3. Confirm with your password or Touch ID, then click **Open**.

**macOS 14**

Control-click Obliterator in Applications, choose **Open**, then click **Open** again.

**If neither works** (for example macOS says "Obliterator is damaged and can't be opened"), clear the quarantine flag in Terminal:

```zsh
xattr -dr com.apple.quarantine /Applications/Obliterator.app
```

Only run this on an app you downloaded from this project's [Releases page](https://github.com/stanleyoho/obliterator/releases/latest). It turns off a macOS safety check for that app.

## Requirements

- A Mac with Apple silicon (arm64). Intel Macs are not supported.
- macOS 14 or later.
- The app includes the Python it needs. You do not need to install Python to use the app.
- Running the command-line tool from source needs Python 3.11 or later. The `/usr/bin/python3` that ships with macOS (3.9) is too old. Moving files to the Trash from the command line also needs `clang` from the Apple Command Line Tools.

## Using Obliterator

1. Click **Start Scan** to scan your Downloads folder, or click **Choose Folders…**, pick the folders and click **Scan** in that window to start right away. Scanning only reads files.
2. Browse the categories in the sidebar: **All Items**, **Duplicate Files**, **Large Files**, **Old Installers**, **Archives**, **AI & Automation** and **Protected Items**. Search, filter by size or date, and sort.
3. Tick the items you want to clean up.
4. Click **Review Cleanup List** to check what you ticked. Nothing moves until you click **Move to Trash** there. Files are checked again before they move.
5. Open **History** to restore any moved item one by one. If a file already exists at the original path, both files are kept.

What the categories mean:

- **Large Files**: files of 250 MiB or more.
- **Old Installers**: installers at least 90 days old.
- **Duplicate Files**: files with the same content. Each group must keep at least one verifiable copy; use **Keep This One** to choose which. Files with the same content but different attributes (extended attributes, permissions, owner, group, BSD flags or ACLs) are listed separately. Hard links, symbolic links, packages, protected folders and cloud files that are not downloaded are not offered for duplicate cleanup.
- **AI & Automation**: rebuildable test artifacts can be selected. Playwright temporary files in browser hidden folders and AI artifacts that need a check are read-only. Source code, instructions, delivery candidates, credentials and browser sign-in data are protected.

Sizes shown are logical file sizes. How much space you actually get back depends on APFS shared blocks, hard links and whether you empty the Trash.

**Language.** The interface follows your macOS language: Traditional Chinese when it is your first preferred language for the app, English for every other language.

## Permissions

- macOS may ask whether Obliterator can access folders such as Downloads, Documents and Desktop the first time you scan them. Allow it for the folders you want to scan.
- Moving to and restoring from the Trash needs access to your Trash.
- The LINE folder sizes need **Full Disk Access**. See [LINE optimization](#line-optimization).
- After you update Obliterator (replace the app), macOS may ask for these permissions again, because the app is ad-hoc signed. This has not been verified.

You can remove permissions you granted in **System Settings → Privacy & Security**.

## Data and privacy

**Network.** The scan engine does not connect to the internet by itself. There is no account and no telemetry. The link to LINE's help page opens in your browser only if you click it. The app itself makes one kind of request: an update check, on by default, that runs at most once every 24 hours (two copies of the app running at the same time may each check once). It sends a `GET` to `api.github.com` to read the latest release. GitHub can see your IP address and the `User-Agent` header, which contains the Obliterator version. No files or personal data are sent. To turn it off, choose Obliterator → Settings… (⌘,) and clear "Check for updates automatically"; when it is off, the app sends no requests. The Download button in the update banner opens your browser only when you click it.

**What a scan reads.** Scanning reads file metadata (names, sizes, dates, attributes). To find duplicates it also reads file contents to compute SHA-256 hashes. Results stay on your Mac.

**What Obliterator writes.** To let you restore files, Obliterator keeps a history in `~/Library/Application Support/MacFileCleaner/`:

- `trash-receipts.json`: for each moved item, its original path, its path in the Trash and identity details used to check that the right file is restored.
- `Receipts/`: backup receipts used to rebuild the history if the main file cannot be read.

The folder is private to you: before every move or restore, Obliterator checks it and sets it to mode `0700` if it is wider. The history file is set to `0600` each time it is written; reading it does not change its permissions. If the folder is a symbolic link, is not a folder, or is owned by someone else, the app shows that the history folder is not safe, refuses to move or restore files, and does not write history. Scanning still works because it does not use the history folder.

The app and the command-line tool use a lock file in your per-user Darwin temporary folder (not affected by `TMPDIR`) so that two Trash operations do not run at once. If that folder cannot be found, they refuse to move or restore files.

**Limits of the safety checks.** Before moving a file, Obliterator checks that it still matches the scan. It then asks macOS to move the file by path. Between the check and the move, another program could still replace the file at that path. After the move, Obliterator verifies the identity of the item macOS put in the Trash:

- If an item moved but there is no verifiable receipt, Obliterator tells you to restore it from the Trash in Finder.
- If the move was verified but the copy you chose to keep has disappeared, changed or cannot be checked again, the app shows a warning and keeps the receipt so you can restore from History.

To delete this data, see [Uninstall](#uninstall).

## Uninstall

1. Quit Obliterator.
2. Delete `/Applications/Obliterator.app`.
3. Delete its history folder, `~/Library/Application Support/MacFileCleaner/`. You lose the restore records; files already in the Trash are not affected.
4. Optionally, remove the permissions you granted in **System Settings → Privacy & Security**.
5. If you built from source, you can also delete `~/Library/Caches/obliterator-build`.

## Command line

Run the command-line tool from the repository root with Python 3.11 or later. Add `--lang en` or `--lang zh-Hant` before the command to choose the message language. Without it, the tool uses the first of `LC_ALL`, `LC_MESSAGES` and `LANG` that is set: Traditional Chinese when the value starts with `zh_TW`, `zh_HK`, `zh_MO`, `zh-Hant` or `zh_Hant` (so `zh_TW.UTF-8` counts too), otherwise English.

### Scan

```zsh
python3 cleaner.py scan
python3 cleaner.py scan ~/Downloads ~/Documents --protect ~/Documents/Invoices
R="$(mktemp -d)/downloads-audit.json"
(umask 077 && python3 cleaner.py scan ~/Downloads ~/Documents --protect ~/Documents/Invoices --format json > "$R")
```

Without a folder, `scan` checks `~/Downloads`. `--protect` marks a folder that must never be offered for cleanup. The JSON report lists your file paths, so the example saves it in a new folder from `mktemp -d` and writes it under `umask 077` in a subshell: only you can read the folder and the report. Use the same `"$R"` in the same Terminal session for `trash` below.

The report lists logical sizes, the largest files, installers older than 90 days, archives and duplicate groups. Duplicates are compared by SHA-256, extended attributes, permissions, owner, group, BSD flags and ACLs; items with the same content but different attributes are listed separately. Hard links, symbolic links, packages, protected folders and cloud files that are not downloaded are not offered for duplicate cleanup. Items that cannot be read or that changed during the scan are listed as issues, and `scan` then exits with status `1`.

The command-line `scan` does not apply the app's exclusions for private AI-related paths. Nothing moves unless you name each file and type `TRASH`.

### Move a file to the Trash

```zsh
python3 cleaner.py trash "$HOME/Downloads/checked-copy.zip" --report "$R"
```

Use the same JSON report for one cleanup round. The tool checks that the file is still the same file as in the report, shows its size, and asks you to type `TRASH` in an interactive terminal. For a file in a duplicate group, it also checks the content and attributes again and shows the copy that will remain; the file moves only if another verifiable copy remains. For another round, scan again to get a new report.

If you have checked that an archive, old installer or large file (250 MiB or more) listed in the report can go, add `--candidate`. Such a file may be your only copy: the tool only confirms it is the same file as at scan time (it does not recompute the content) and tells you that no copy will remain. Check what the file is used for first.

Moving files to the Trash works only on the volume that holds your home folder.

### Restore

After a move, the tool prints a restore command (`python3 cleaner.py restore '<receipt>'`). Keep it. Until you empty the Trash, run it to move the file back to its original path. If a file already exists at the original path, the tool refuses to overwrite it.

### Exit status 3

`trash` exits with status `3` when the file was moved but needs your attention:

- The copy you chose to keep could not be verified. The tool prints the restore command and a warning on stderr; use the command if you want the file back.
- macOS moved the file but there is no verifiable receipt. Restore it from the Trash in Finder.

### AI and automation artifacts

```zsh
python3 ai_audit.py ~/Projects
python3 ai_audit.py ~/Projects --format json
```

`ai_audit.py` reads only file metadata and folder markers. Known automation artifact folders are included; credentials, backups, sync locations, app bundles and most hidden folders are skipped. Duplicate candidates are matched by project, name and size, so check their content with a normal scan. This command only gives suggestions; it moves nothing. It also accepts `--lang en|zh-Hant`.

## LINE optimization

**App Optimization → LINE** in the sidebar helps when switching chats in LINE for Mac becomes slow. Background and sources: [docs/research/line-lag.md](docs/research/line-lag.md).

- **Health Check (read-only)**: shows LINE uptime, memory and compressed memory, plus the Mac's physical memory, swap used, memory pressure and free space on the home disk. If compressed memory cannot be read, it shows **Unavailable** instead of 0.
- **Restart recommendation**: shown when (uptime is at least 72 hours and compressed memory ÷ memory is at least 0.5) or memory pressure is Warning or above. If memory pressure is Warning or above but other apps use more memory than LINE, the pressure alone no longer recommends a restart; instead it says restarting LINE will help little and names the two largest entries (background processes included). These thresholds come from an unverified hypothesis in the research report; it is not confirmed that restarting reduces lag.
- **Restart LINE**: after you confirm, LINE quits normally (same as ⌘Q). Obliterator waits up to 20 seconds; if LINE has not quit, it stops there and never forces LINE to quit or reopens it. Once LINE has quit, Obliterator opens it again and shows memory and compressed memory before and after. Do not restart during a call or file transfer.
- **Apps Using the Most Memory (read-only list)**: sampled together with the health check, it lists the apps using the most memory (physical footprint summed over each app's own processes; background processes that belong to no app are listed by name and marked as background). Only the top 8 are shown, the rest are summed in one line, and processes that cannot be read (other users or the system) are counted but not included. Each app has a **Quit** button that asks the app to quit normally after you confirm (same as ⌘Q): Obliterator never forces an app to quit and never sends a kill signal, and if the app does not quit within 10 seconds it only tells you to look at the app's window. After a quit it shows the app's memory before it quit and the swap used and memory pressure before and after. Background processes, Obliterator itself, Finder and LINE have no Quit button (use **Restart LINE** for LINE). Process names, paths and memory figures are shown on screen only; they are not saved or sent anywhere.
- **Clear the LINE cache**: shows only LINE's own steps (Settings → Data → Cache Data → Delete). Obliterator never deletes, moves or changes any LINE file, and never touches chat history.
- **LINE Folder Sizes (read-only)**: lists the sizes of LINE's folders in `~/Library/Containers` and `~/Library/Group Containers`. macOS protects LINE's containers: without permission a folder shows **No permission; size unknown**, and a folder that cannot be read for another reason shows **Unreadable; size unknown**. To see sizes, allow Obliterator under **System Settings → Privacy & Security → Full Disk Access**, then reopen Obliterator. After an update you may need to grant it again (ad-hoc signature; not verified). When some items cannot be read, the size is marked incomplete.

## Build from source

Building needs an Apple silicon (arm64) Mac with macOS 14 or later and a Swift 6 toolchain with `clang` (Xcode or the Apple Command Line Tools). Check with `swiftc --version`; it must report Swift 6 or later.

```zsh
./build-app.sh
```

This builds `dist/Obliterator.app`. Options: `--version X.Y.Z` (or `X.Y.Z-rc.N`) and `--build N`.

The first build downloads a Python runtime of about 25 MB and checks its SHA-256 on every build. The download is cached in `~/Library/Caches/obliterator-build`. Set `OBLITERATOR_RUNTIME_CACHE` to use another cache folder, or `OBLITERATOR_RUNTIME_URL` to download from another address.

To build the release DMG and its `.sha256` file in `dist/`:

```zsh
scripts/package.sh --version 1.0.0
```

Do not run two packaging runs at the same time.

## Tests

Run every check (build, Python tests, Swift test programs, localization checks and release script self-tests):

```zsh
scripts/ci.sh
```

The individual commands are listed in [CONTRIBUTING.md](CONTRIBUTING.md#build-and-test).

UI walkthrough and automated UI checks (走查環境, in Traditional Chinese): [docs/ui-check.md](docs/ui-check.md).

## License

[MIT](LICENSE). The app includes a Python runtime under its own licenses; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

To report a security problem, see [SECURITY.md](SECURITY.md). To contribute, see [CONTRIBUTING.md](CONTRIBUTING.md).
