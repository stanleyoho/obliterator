# Mac app engine contract

The SwiftUI app launches a bundled Python script with one command argument and sends one UTF-8 JSON object to stdin. Stdout returns exactly one JSON object. On fatal error, return a nonzero status and readable stderr. A scan is read-only. Explicit user confirmation precedes every batch move in the window.

All three requests accept an optional `"lang"` field. The exact string `"zh-Hant"` selects Traditional Chinese and `"en"` selects English. A missing field, `null`, an empty string, a non-string value, or any other string (including `"zh-TW"` and `"EN"`) falls back to English. This applies to scan reasons, warnings, action messages, and fatal messages on stderr. JSON field names, categories, statuses, snapshots, and receipts keep the same format. System errors from the Trash helper keep the language supplied by macOS.

## Commands

- `scan` request: `{"roots":["/absolute/directory"]}`. Response: `{"rows":[Row],"warnings":[String],"snapshot":Object}`. The snapshot is an opaque object sent back unchanged. Hidden and protected rows may be surfaced as nonselectable where available, without descending into private directories. AI automation candidates may be selectable only if safely supported by the existing protections.
- `move` request: `{"paths":[String],"snapshot":Object}`. Response: `{"results":[ActionResult]}`. Reject oversubscribed duplicate groups before any move in that group; revalidate original identities and surviving peers as each file is processed; serialize with the CLI. If the scan is incomplete, return a clear safety outcome. No permanent deletion.
- `restore` request: `{"receipt":Receipt}`. Response: `{"results":[ActionResult]}`. Revalidate and never overwrite the original destination.

`Row` fields `path:String`, `bytes:Int`, `modified:Double` (Unix seconds), `categories:[String]`, `reason:String`, `selectable:Bool`, `group:String?` (optional duplicate group id). A path occurs once. Categories are `duplicate`, `large`, `installer`, `archive`, `ai`, and `protected`. For a duplicate group, every path in the group must be in the rows; group values are stable within one scan. Default category and root are UI decisions.

`ActionResult` fields `path:String`, `status:String` (`moved`, `restored`, `skipped`, or `failed`), `message:String`, and optional `receipt:Receipt`. `Receipt` fields `original:String`, `trash:String`, `identity:[Int]`. Use the saved receipt for restore after relaunch. Do not infer a destination by filename.

The app code is split into App entry point/packaging, SwiftUI presentation, and Python engine adapter. SwiftUI presentation owns local selection and history. Existing scanners, identity checks, native Trash helper, and non-overwriting restore remain the source of truth for actual filesystem effects.

## CLI language

`cleaner.py` and `ai_audit.py` both accept the top-level option `--lang {en,zh-Hant}`. Put it before the subcommand or root path, for example `python3 cleaner.py --lang zh-Hant scan ~/Downloads`. An invalid choice exits with status 2. Without `--lang`, the CLI reads the first nonempty variable in this order: `LC_ALL`, `LC_MESSAGES`, `LANG`. Locale prefixes `zh_TW`, `zh_HK`, `zh_MO`, `zh-Hant`, and `zh_Hant` select Traditional Chinese. All other locales and an unset locale select English. Argument parser help stays in English. JSON output uses the same field names in both languages.
