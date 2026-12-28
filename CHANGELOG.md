# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-28

### Added

- First public release.
- Scan folders for duplicate files, large files (250 MiB or more), installers at least 90 days old, archives, and AI and automation artifacts.
- Review the cleanup list before anything moves; files move to the Trash, never deleted directly.
- History with one-by-one restore. If a file already exists at the original path, both files are kept.
- LINE optimization: a read-only health check, a restart recommendation, a safe LINE restart that never forces LINE to quit, cache-clearing instructions and LINE folder sizes.
- LINE optimization also lists the apps using the most memory (read-only) with a Quit button that asks an app to quit normally (same as ⌘Q) and never forces it, and no longer recommends restarting LINE for memory pressure alone when other apps use more memory than LINE.
- Update check: once a day (at most) the app asks GitHub for the latest release and shows a banner when a newer one exists. It is on by default and can be turned off in Settings (⌘,); when off, the app sends no requests.
- The app includes its own Python, so you do not need to install Python to use it.
- English interface with Traditional Chinese translation, following your macOS language. The command-line tool accepts `--lang en|zh-Hant`.

### Security

- After a move, the item in the Trash is verified. Items moved without a verifiable receipt point you to the Trash in Finder.
- If the copy you chose to keep disappears or changes during a cleanup, you get a warning and the receipt is kept so you can restore.
- The lock that prevents two Trash operations at once lives in the per-user Darwin temporary folder and is not affected by `TMPDIR`.
- The history folder is kept private: it is set to `0700` before every move or restore, and the history file to `0600` when written. Obliterator refuses to move or restore files when the history folder is a symbolic link, not a folder, or owned by someone else.

### Known limitations

- Apple silicon (arm64) Macs with macOS 14 or later only.
- Ad-hoc signed and not notarized by Apple, so macOS may block the first launch.
- On macOS 27.0.1 with an existing user account, a tester downloaded v1.0.0-rc.2 using Chrome, opened the app after the warning, and saw scan results. First launch on a new Mac or a new user account and permission prompts have yet to be fully tested. The exact dialog wording has yet to be verified.

[1.0.0]: https://github.com/stanleyoho/obliterator/releases/tag/v1.0.0
