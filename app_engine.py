#!/usr/bin/env python3
"""JSON interface between the macOS app and the shared cleaner."""

from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid

import ai_audit
import cleaner
from cleaner import message, normalize_lang


SNAPSHOT_VERSION = 1
SNAPSHOT_TTL = 24 * 60 * 60
BUNDLE_HELPER = Path(__file__).absolute().parent.parent / "MacOS" / "file-cleaner-trash"
CANDIDATE_CATEGORIES = {
    "large_files": ("large", "file_large"),
    "old_installers": ("installer", "installer_old"),
    "archives": ("archive", "file_archive"),
}


@lru_cache(maxsize=4096)
def path_is_private(path):
    return (ai_audit.private_name(path)
            or (path.parent != path and path_is_private(path.parent)))


def new_row(path, size, modified):
    return {"path": path, "bytes": size, "modified": modified, "reason": "",
            "categories": [], "selectable": False}


def annotate(row, category, reason, lang, *, selectable=False):
    if category not in row["categories"]:
        row["categories"].append(category)
    if reason:
        row["reason"] = message("reason_separator", lang).join(filter(None, (row["reason"], reason)))
    row["selectable"] |= selectable


def protect(row, reason, lang):
    annotate(row, "protected", reason, lang)
    row["selectable"] = False


def scan_request(request):
    lang = normalize_lang(request.get("lang"))
    roots = request["roots"]
    if (not isinstance(roots, list) or not roots
            or any(not isinstance(root, str) or not Path(root).is_absolute() for root in roots)):
        raise ValueError(message("select_local_folder", lang))
    started = time.time()
    audit = cleaner.scan(roots, exclude=path_is_private, lang=lang)
    rows = {}

    def row_for(path):
        if path not in rows:
            file = audit["files"][path]
            rows[path] = new_row(path, file["bytes"], file["identity"][3] / 1e9)
        return rows[path]

    for key, (category, reason_key) in CANDIDATE_CATEGORIES.items():
        for file in audit[key]:
            annotate(row_for(file["path"]), category, message(reason_key, lang), lang, selectable=True)
    for group in audit["duplicates"]:
        group_id = ":".join(group["fingerprint"])
        for path in group["paths"]:
            row = row_for(path)
            row["group"] = group_id
            annotate(row, "duplicate", message("duplicate_reason", lang), lang, selectable=True)
    for group in audit["metadata_variants"]:
        for path in group["paths"]:
            row = row_for(path)
            if "duplicate" not in row["categories"]:
                protect(row, message("metadata_reason", lang), lang)

    ai_temporary = set()
    issues = list(audit["issues"])
    failed_roots = {issue["path"] for issue in issues if issue["path"] in audit["roots"]}
    for root in audit["roots"]:
        if root in failed_roots:
            continue
        try:
            inventory = ai_audit.inspect(root, lang=lang)
        except (OSError, ValueError) as error:
            issues.append({"path": root, "reason": cleaner.operation_error_message(error, lang=lang)})
            continue
        issues.extend(inventory["issues"])
        for match in inventory["matches"]:
            path = match["path"]
            if path not in rows:
                rows[path] = new_row(path, match["bytes"], match["modified"])
            row = rows[path]
            annotate(row, "ai", match["reason"], lang)
            if match["category"] == "keep":
                protect(row, message("keep_project_asset", lang), lang)
            elif match["category"] == "review":
                protect(row, message("review_file_purpose", lang), lang)
            elif path not in audit["files"]:
                protect(row, message("protected_or_skipped_folder", lang), lang)
            elif "protected" not in row["categories"]:
                row["selectable"] = True
                ai_temporary.add(path)

    home_device = cleaner.HOME.stat().st_dev
    for path, row in rows.items():
        if not row["selectable"] or path not in audit["files"]:
            continue
        info = audit["files"][path]["identity"]
        if info[6] != 1:
            protect(row, message("row_hard_link", lang), lang)
        elif info[0] != home_device:
            protect(row, message("row_other_volume", lang), lang)

    warnings = []
    if issues:
        warnings = [message("scan_read_only", lang)]
        warnings.extend(message("warning_item", lang, path=item["path"], reason=item["reason"])
                        for item in issues[:12])
        if len(issues) > 12:
            warnings.append(message("more_scan_issues", lang, count=len(issues) - 12))
        for row in rows.values():
            if row["selectable"]:
                protect(row, message("scan_incomplete", lang), lang)

    snapshot_audit = {key: audit[key] for key in ("roots", "protected", "duplicates",
                                                 "metadata_variants", *CANDIDATE_CATEGORIES)}
    snapshot_audit["files"] = {path: audit["files"][path] for path in rows
                               if path in audit["files"]}
    snapshot = {"version": SNAPSHOT_VERSION, "scanned_at": started, "audit": snapshot_audit,
                "complete": not issues, "additional_candidates": sorted(ai_temporary),
                "selectable": sorted(path for path, row in rows.items() if row["selectable"])}
    return {"rows": sorted(rows.values(), key=lambda row: (-row["bytes"], row["path"])),
            "warnings": warnings, "snapshot": snapshot}


def outcome(path, status, message, receipt=None):
    result = {"path": path, "status": status, "message": message}
    if receipt is not None:
        result["receipt"] = receipt
    return result


def update_receipt_backup(receipt, *, remove=False, lang="en"):
    configured = os.environ.get("FILE_CLEANER_HISTORY_DIR")
    if not configured:
        return
    history = cleaner.scan_root(cleaner.absolute(configured))
    payload = json.dumps(receipt, sort_keys=True, ensure_ascii=True).encode("utf-8")
    name = hashlib.sha256(payload).hexdigest() + ".json"
    with cleaner.directory_fd(history) as folder:
        info = os.fstat(folder)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError(message("private_backup_folder", lang))
        if remove:
            try:
                os.unlink(name, dir_fd=folder)
            except FileNotFoundError:
                pass
            return
        temporary = f".{uuid.uuid4().hex}.tmp"
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                     0o600, dir_fd=folder)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, name, src_dir_fd=folder, dst_dir_fd=folder)
        finally:
            try:
                os.unlink(temporary, dir_fd=folder)
            except FileNotFoundError:
                pass


def backup_warning(key, text, error, lang):
    fallback = message("backup_check_access", lang)
    detail = cleaner.operation_error_message(error, fallback=fallback, lang=lang)
    # The Traditional Chinese template adds a full stop, so remove any existing one.
    return message(key, lang, result=text.removesuffix("\u3002"), detail=detail)


def running_in_app_bundle():
    resources = Path(__file__).absolute().parent
    return (resources.name == "Resources" and resources.parent.name == "Contents"
            and resources.parent.parent.suffix == ".app")


def move_request(request):
    lang = normalize_lang(request.get("lang"))
    keys = request["paths"]
    if (not isinstance(keys, list)
            or any(not isinstance(path, str) or not Path(path).is_absolute() for path in keys)):
        raise ValueError(message("invalid_move_paths", lang))
    keys = list(dict.fromkeys(keys))
    if not keys:
        return {"results": []}
    helper_available = BUNDLE_HELPER.is_file()
    if running_in_app_bundle() and (not helper_available or BUNDLE_HELPER.is_symlink()):
        text = message("helper_missing", lang)
        return {"results": [outcome(path, "failed", text) for path in keys]}
    selected = set(keys)
    snapshot = request["snapshot"]
    if snapshot["version"] != SNAPSHOT_VERSION:
        raise ValueError(message("scan_version", lang))
    if not 0 <= time.time() - snapshot["scanned_at"] <= SNAPSHOT_TTL:
        return {"results": [outcome(path, "skipped", message("scan_expired", lang)) for path in keys]}
    if not snapshot["complete"]:
        return {"results": [outcome(path, "skipped", message("scan_incomplete", lang)) for path in keys]}

    audit = snapshot["audit"]
    eligible = set(snapshot["selectable"])
    roots = [Path(root) for root in audit["roots"]]
    protected = [Path(path) for path in audit["protected"]]
    groups = {path: group for group in audit["duplicates"] for path in group["paths"]}
    options = {"additional_candidates": set(snapshot["additional_candidates"])}
    if helper_available:
        options["native_helper"] = BUNDLE_HELPER

    results = []
    for key in keys:
        target = cleaner.scan_root(cleaner.absolute(key))
        if (key != str(target) or key not in eligible or path_is_private(target)
                or not any(cleaner.under(target, root) for root in roots)):
            results.append(outcome(key, "skipped", message("outside_cleanup_scope", lang)))
            continue
        narrowed = audit
        group = groups.get(key)
        if group is not None:
            remaining = [path for path in group["paths"] if path not in selected]
            if not remaining:
                results.append(outcome(key, "skipped", message("keep_one_copy", lang)))
                continue
            narrowed = {**audit, "duplicates": [{**group, "paths": [key, *remaining]}]}
        warnings = []
        try:
            receipt = cleaner.move_to_trash(target, narrowed, protected, True,
                                            on_warning=warnings.append, lang=lang, **options)
        except cleaner.MovedWithoutReceipt as error:
            results.append(outcome(key, "moved", str(error)))
        except (ValueError, FileNotFoundError) as error:
            results.append(outcome(key, "skipped", cleaner.operation_error_message(error, lang=lang)))
        except subprocess.CalledProcessError as error:
            detail = cleaner.trash_helper_error(error, lang)
            results.append(outcome(key, "failed", detail))
        except OSError as error:
            fallback = message("check_trash_access", lang)
            detail = cleaner.operation_error_message(error, fallback=fallback, lang=lang)
            results.append(outcome(key, "failed", message("trash_failed", lang, detail=detail)))
        else:
            text = message("moved", lang)
            if warnings:
                text = message("moved_with_warning", lang, warning=warnings[0])
            try:
                update_receipt_backup(receipt, lang=lang)
            except OSError as error:
                text = backup_warning("backup_unsaved", text, error, lang)
            results.append(outcome(key, "moved", text, receipt))
    return {"results": results}


def restore_request(request):
    lang = normalize_lang(request.get("lang"))
    receipt = request["receipt"]
    original = receipt["original"]
    try:
        if path_is_private(cleaner.scan_root(cleaner.absolute(original))):
            raise ValueError(message("restore_destination_protected", lang))
        with cleaner.trash_lock(lang=lang):
            cleaner.restore(receipt, cleaner.TRASH, lang=lang)
    except FileExistsError:
        result = outcome(original, "failed", message("restore_destination_exists", lang))
    except (OSError, ValueError) as error:
        fallback = message("restore_failed", lang)
        detail = cleaner.operation_error_message(error, fallback=fallback, lang=lang)
        result = outcome(original, "failed", detail)
    else:
        text = message("restored_original", lang)
        try:
            update_receipt_backup(receipt, remove=True, lang=lang)
        except OSError as error:
            text = backup_warning("backup_not_updated", text, error, lang)
        result = outcome(original, "restored", text)
    return {"results": [result]}


def main(argv):
    commands = {"scan": scan_request, "move": move_request, "restore": restore_request}
    if len(argv) != 2 or argv[1] not in commands:
        print(message("command_required", "en"), file=sys.stderr)
        return 2
    lang = "en"
    try:
        request = json.load(sys.stdin)
        if not isinstance(request, dict):
            raise ValueError(message("request_object_required", lang))
        lang = normalize_lang(request.get("lang"))
        result = commands[argv[1]](request)
        print(json.dumps(result, ensure_ascii=True, allow_nan=False))
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(message("operation_failed", lang, detail=cleaner.operation_error_message(error, lang=lang)),
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
