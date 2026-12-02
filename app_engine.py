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


SNAPSHOT_VERSION = 1
SNAPSHOT_TTL = 24 * 60 * 60
BUNDLE_HELPER = Path(__file__).absolute().parent.parent / "MacOS" / "file-cleaner-trash"
CANDIDATE_CATEGORIES = {
    "large_files": ("large", "檔案至少有 250 MiB"),
    "old_installers": ("installer", "安裝檔已超過 90 天"),
    "archives": ("archive", "此檔案是壓縮封存檔"),
}


@lru_cache(maxsize=4096)
def path_is_private(path):
    return (ai_audit.private_name(path)
            or (path.parent != path and path_is_private(path.parent)))


def new_row(path, size, modified):
    return {"path": path, "bytes": size, "modified": modified, "reason": "",
            "categories": [], "selectable": False}


def annotate(row, category, reason, selectable=False):
    if category not in row["categories"]:
        row["categories"].append(category)
    if reason:
        row["reason"] = f"{row['reason']} · {reason}" if row["reason"] else reason
    row["selectable"] |= selectable


def protect(row, reason):
    annotate(row, "protected", reason)
    row["selectable"] = False


def scan_request(request):
    roots = request["roots"]
    if (not isinstance(roots, list) or not roots
            or any(not isinstance(root, str) or not Path(root).is_absolute() for root in roots)):
        raise ValueError("請選擇至少一個本機資料夾")
    started = time.time()
    audit = cleaner.scan(roots, exclude=path_is_private)
    rows = {}

    def row_for(path):
        if path not in rows:
            file = audit["files"][path]
            rows[path] = new_row(path, file["bytes"], file["identity"][3] / 1e9)
        return rows[path]

    for key, (category, reason) in CANDIDATE_CATEGORIES.items():
        for file in audit[key]:
            annotate(row_for(file["path"]), category, reason, True)
    for group in audit["duplicates"]:
        group_id = ":".join(group["fingerprint"])
        for path in group["paths"]:
            row = row_for(path)
            row["group"] = group_id
            annotate(row, "duplicate", "內容與檔案屬性相同，群組至少保留一份", True)
    for group in audit["metadata_variants"]:
        for path in group["paths"]:
            row = row_for(path)
            if "duplicate" not in row["categories"]:
                protect(row, "內容相同但檔案屬性不同，請保留並人工檢查")

    ai_temporary = set()
    issues = list(audit["issues"])
    failed_roots = {issue["path"] for issue in issues if issue["path"] in audit["roots"]}
    for root in audit["roots"]:
        if root in failed_roots:
            continue
        try:
            inventory = ai_audit.inspect(root)
        except (OSError, ValueError) as error:
            issues.append({"path": root, "reason": str(error)})
            continue
        issues.extend(inventory["issues"])
        for match in inventory["matches"]:
            path = match["path"]
            if path not in rows:
                rows[path] = new_row(path, match["bytes"], match["modified"])
            row = rows[path]
            annotate(row, "ai", match["reason"])
            if match["category"] == "keep":
                protect(row, "建議保留的專案資產")
            elif match["category"] == "review":
                protect(row, "用途待確認")
            elif path not in audit["files"]:
                protect(row, "位於受保護或略過的資料夾")
            elif "protected" not in row["categories"]:
                row["selectable"] = True
                ai_temporary.add(path)

    home_device = cleaner.HOME.stat().st_dev
    for path, row in rows.items():
        if not row["selectable"] or path not in audit["files"]:
            continue
        info = audit["files"][path]["identity"]
        if info[6] != 1:
            protect(row, "檔案有硬連結")
        elif info[0] != home_device:
            protect(row, "只能移動使用者家目錄所在磁碟區的檔案")

    warnings = []
    if issues:
        warnings = ["掃描未完成，本次結果僅能檢視。"]
        warnings.extend(f"{item['path']} · {item['reason']}" for item in issues[:12])
        if len(issues) > 12:
            warnings.append(f"另有 {len(issues) - 12} 個項目無法掃描。")
        for row in rows.values():
            if row["selectable"]:
                protect(row, "掃描未完成，請重新掃描")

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


def update_receipt_backup(receipt, *, remove=False):
    configured = os.environ.get("FILE_CLEANER_HISTORY_DIR")
    if not configured:
        return
    history = cleaner.scan_root(cleaner.absolute(configured))
    payload = json.dumps(receipt, sort_keys=True, ensure_ascii=True).encode("utf-8")
    name = hashlib.sha256(payload).hexdigest() + ".json"
    with cleaner.directory_fd(history) as folder:
        info = os.fstat(folder)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError("操作紀錄備援目錄必須限本人存取")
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


def running_in_app_bundle():
    resources = Path(__file__).absolute().parent
    return (resources.name == "Resources" and resources.parent.name == "Contents"
            and resources.parent.parent.suffix == ".app")


def move_request(request):
    keys = request["paths"]
    if (not isinstance(keys, list)
            or any(not isinstance(path, str) or not Path(path).is_absolute() for path in keys)):
        raise ValueError("待清理清單包含無效的檔案路徑")
    keys = list(dict.fromkeys(keys))
    if not keys:
        return {"results": []}
    helper_available = BUNDLE_HELPER.is_file()
    if running_in_app_bundle() and (not helper_available or BUNDLE_HELPER.is_symlink()):
        message = "找不到垃圾桶元件，請重新下載 Obliterator。"
        return {"results": [outcome(path, "failed", message) for path in keys]}
    selected = set(keys)
    snapshot = request["snapshot"]
    if snapshot["version"] != SNAPSHOT_VERSION:
        raise ValueError("掃描版本不相容，請重新掃描")
    if not 0 <= time.time() - snapshot["scanned_at"] <= SNAPSHOT_TTL:
        return {"results": [outcome(path, "skipped", "掃描已過期，請重新掃描") for path in keys]}
    if not snapshot["complete"]:
        return {"results": [outcome(path, "skipped", "掃描未完成，請重新掃描") for path in keys]}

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
            results.append(outcome(key, "skipped", "此項目受保護或不在掃描的可清理範圍"))
            continue
        narrowed = audit
        group = groups.get(key)
        if group is not None:
            remaining = [path for path in group["paths"] if path not in selected]
            if not remaining:
                results.append(outcome(key, "skipped", "重複群組至少需保留一份"))
                continue
            narrowed = {**audit, "duplicates": [{**group, "paths": [key, *remaining]}]}
        warnings = []
        try:
            receipt = cleaner.move_to_trash(target, narrowed, protected, True,
                                            on_warning=warnings.append, **options)
        except cleaner.MovedWithoutReceipt as error:
            results.append(outcome(key, "moved", str(error)))
        except (ValueError, FileNotFoundError) as error:
            results.append(outcome(key, "skipped", cleaner.operation_error_message(error)))
        except subprocess.CalledProcessError as error:
            stderr = error.stderr
            if isinstance(stderr, bytes):
                stderr = stderr.decode("utf-8", "replace")
            detail = stderr.strip() if stderr else "macOS 未完成垃圾桶操作"
            results.append(outcome(key, "failed", detail))
        except OSError as error:
            detail = cleaner.operation_error_message(error, fallback="請確認檔案與垃圾桶可存取")
            results.append(outcome(key, "failed", f"垃圾桶操作失敗。{detail}"))
        else:
            message = "已移到垃圾桶"
            if warnings:
                message += f"，但{warnings[0]}請在操作紀錄還原這個檔案。"
            try:
                update_receipt_backup(receipt)
            except OSError as error:
                detail = cleaner.operation_error_message(error, fallback="請確認備援資料夾可存取")
                message += f"。備援紀錄未儲存 · {detail}"
            results.append(outcome(key, "moved", message, receipt))
    return {"results": results}


def restore_request(request):
    receipt = request["receipt"]
    original = receipt["original"]
    try:
        if path_is_private(cleaner.scan_root(cleaner.absolute(original))):
            raise ValueError("還原目的地受保護")
        with cleaner.trash_lock():
            cleaner.restore(receipt, cleaner.TRASH)
    except FileExistsError:
        result = outcome(original, "failed", "原路徑已有檔案，已保留兩邊的檔案")
    except (OSError, ValueError) as error:
        detail = cleaner.operation_error_message(error, fallback="無法還原，請確認檔案與資料夾可存取")
        result = outcome(original, "failed", detail)
    else:
        message = "已還原至原路徑"
        try:
            update_receipt_backup(receipt, remove=True)
        except OSError as error:
            detail = cleaner.operation_error_message(error, fallback="請確認備援資料夾可存取")
            message += f"。備援紀錄未更新 · {detail}"
        result = outcome(original, "restored", message)
    return {"results": [result]}


def main(argv):
    commands = {"scan": scan_request, "move": move_request, "restore": restore_request}
    if len(argv) != 2 or argv[1] not in commands:
        print("請指定 scan、move 或 restore", file=sys.stderr)
        return 2
    try:
        request = json.load(sys.stdin)
        result = commands[argv[1]](request)
        print(json.dumps(result, ensure_ascii=True, allow_nan=False))
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"操作失敗 · {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
