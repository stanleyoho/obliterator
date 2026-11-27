# Mac app engine contract

The SwiftUI app launches a bundled Python script with one command argument and sends one UTF-8 JSON object to stdin. Stdout returns exactly one JSON object. On fatal error, return a nonzero status and readable stderr. A scan is read-only. Explicit user confirmation precedes every batch move in the window.

## Commands

- `scan` request: `{"roots":["/absolute/directory"]}`. Response: `{"rows":[Row],"warnings":[String],"snapshot":Object}`. The snapshot is an opaque object sent back unchanged. Hidden and protected rows may be surfaced as nonselectable where available, without descending into private directories. AI automation candidates may be selectable only if safely supported by the existing protections.
- `move` request: `{"paths":[String],"snapshot":Object}`. Response: `{"results":[ActionResult]}`. Reject oversubscribed duplicate groups before any move in that group; revalidate original identities and surviving peers as each file is processed; serialize with the CLI. If the scan is incomplete, return a clear safety outcome. No permanent deletion.
- `restore` request: `{"receipt":Receipt}`. Response: `{"results":[ActionResult]}`. Revalidate and never overwrite the original destination.

`Row` fields `path:String`, `bytes:Int`, `modified:Double` (Unix seconds), `categories:[String]`, `reason:String`, `selectable:Bool`, `group:String?` (optional duplicate group id). A path occurs once. Categories are `duplicate`, `large`, `installer`, `archive`, `ai`, and `protected`. For a duplicate group, every path in the group must be in the rows; group values are stable within one scan. Default category and root are UI decisions.

`ActionResult` fields `path:String`, `status:String` (`moved`, `restored`, `skipped`, or `failed`), `message:String`, and optional `receipt:Receipt`. `Receipt` fields `original:String`, `trash:String`, `identity:[Int]`. Use the saved receipt for restore after relaunch. Do not infer a destination by filename.

The app code is split into App entry point/packaging, SwiftUI presentation, and Python engine adapter. SwiftUI presentation owns local selection and history. Existing scanners, identity checks, native Trash helper, and non-overwriting restore remain the source of truth for actual filesystem effects.
