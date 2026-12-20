# Security policy

## Supported versions

Only the latest official release receives security fixes. Pre-release (`-rc`) builds are not supported.

## Reporting a vulnerability

Report it privately through GitHub: open the repository's **Security** tab and choose **Report a vulnerability**. Please do not open a public issue for a security problem.

## Redact before you report

Obliterator works with your own files, so reports can expose private information. In any issue, pull request, discussion or private report, remove or replace:

- your user name in full paths (for example write `~/Downloads/…` instead of the full path),
- folder and file names you do not want to share,
- the contents of `trash-receipts.json` and the `Receipts/` folder in `~/Library/Application Support/MacFileCleaner/`,
- scan reports saved with `--format json`,
- screenshots that show private file names.

## How Obliterator protects your files

- **Trash only.** Obliterator moves files to the Trash, where you can restore them. It never deletes files directly.
- **Checked before moving.** Before a move, Obliterator checks again that the file still matches the scan. A file in a duplicate group moves only if another verifiable copy remains.
- **Remaining race, detected afterwards.** After the check, macOS moves the file by path. Another program could replace the file at that path between the check and the move. After the move, Obliterator verifies the identity of the item in the Trash. If it cannot verify a receipt, it tells you to restore the item from the Trash in Finder. If the copy you chose to keep disappeared or changed, it warns you and keeps the receipt so you can restore.
- **Private history.** Before every move or restore, the history folder `~/Library/Application Support/MacFileCleaner/` is checked and set to mode `0700` if it is wider. The history file is set to `0600` each time it is written. If the folder is a symbolic link, is not a folder or is owned by someone else, Obliterator refuses to move or restore files and does not write history. Scanning still works because it does not use the history folder.
- **One operation at a time.** A lock file in the per-user Darwin temporary folder stops two Trash operations from running at once. If the lock cannot be created safely, Obliterator refuses to move or restore files.
- **Network.** The scan engine does not connect to the internet by itself. The app checks for updates by default, at most once every 24 hours (two copies running at the same time may each check), with one `GET` to `api.github.com`. GitHub can see your IP address and the `User-Agent` header, which contains the Obliterator version. No files or personal data are sent. Turn it off in Obliterator → Settings… (⌘,); when it is off, the app sends no requests.
- **Signing.** Release builds are ad-hoc signed, not notarized by Apple. Check each download with its `.sha256` file as described in the [README](README.md#download).

More detail is in the [Data and privacy section of the README](README.md#data-and-privacy).
