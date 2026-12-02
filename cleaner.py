#!/usr/bin/env python3
"""Read-only disk audits and individually confirmed macOS Trash moves."""

import argparse
from collections import Counter, defaultdict
from contextlib import ExitStack, contextmanager
import ctypes
import errno
import fcntl
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import shlex
import stat
import subprocess
import sys
import tempfile
import time
from typing import Literal
import unicodedata

HOME = Path.home()
DEFAULT_ROOT = HOME / "Downloads"
TRASH = HOME / ".Trash"
MIB = 1024 ** 2
LARGE = 250 * MIB
OLD = 90 * 86400
DATALESS = 0x40000000
PACKAGES = {".app", ".bundle", ".framework", ".photoslibrary", ".sparsebundle",
            ".backupbundle", ".pkg", ".playground", ".xcodeproj", ".xcworkspace",
            ".rtfd", ".fcpbundle", ".musiclibrary", ".imovielibrary", ".vmwarevm"}
INSTALLERS = {".dmg", ".pkg", ".mpkg"}
ARCHIVES = {".zip", ".rar", ".7z", ".tar", ".gz", ".bz2", ".xz", ".tgz"}
SYSTEM = tuple(Path(p) for p in (
    "/System", "/Applications", "/Library", "/bin", "/sbin", "/usr",
    "/private/etc", "/private/var/db", "/private/var/root", "/private/var/log",
    str(HOME / "Library"), str(HOME / "Applications"),
))
LIBC = ctypes.CDLL(None, use_errno=True)
LIBC.flistxattr.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
LIBC.flistxattr.restype = ctypes.c_ssize_t
LIBC.fgetxattr.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t,
                          ctypes.c_uint32, ctypes.c_int]
LIBC.fgetxattr.restype = ctypes.c_ssize_t
LIBC.renameatx_np.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int,
                              ctypes.c_char_p, ctypes.c_uint]
LIBC.renameatx_np.restype = ctypes.c_int
LIBC.acl_get_fd_np.argtypes = [ctypes.c_int, ctypes.c_int]
LIBC.acl_get_fd_np.restype = ctypes.c_void_p
LIBC.acl_to_text.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ssize_t)]
LIBC.acl_to_text.restype = ctypes.c_void_p
LIBC.acl_free.argtypes = [ctypes.c_void_p]
LIBC.acl_free.restype = ctypes.c_int
LIBC.confstr.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_size_t]
LIBC.confstr.restype = ctypes.c_size_t
ACL_TYPE_EXTENDED = 0x100
DARWIN_USER_TEMP_DIR = 65537


EN = {
    'reason_separator': ' ',
    'warning_item': '{path}: {reason}',
    'list_separator': ', ',
    'root_separator': ', ',
    'ai_group_heading': '## {label} ({count})',
    'access_denied': 'Permission denied. Check access to the file or folder.',
    'invalid_path_component': 'The path contains a symbolic link or a component that is not a folder.',
    'source_access_denied': 'Permission denied. Check access to the source path.',
    'invalid_source_component': 'The source path contains a symbolic link or a component that is not a folder.',
    'path_missing': 'The file or folder no longer exists.',
    'trash_unopenable': 'Cannot open the Trash.',
    'trash_unopenable_detail': 'Cannot open the Trash. {detail}',
    'xattr_too_large': 'Extended attributes exceed the safe comparison limit.',
    'xattr_changed': 'Extended attributes changed during the scan.',
    'changed_during_scan': 'The file changed during the scan.',
    'protected_scan_root': 'The scan folder is protected.',
    'local_regular_only': 'Only local regular files are supported.',
    'protected_path': 'The path is protected.',
    'not_in_scan': 'The file is outside this scan.',
    'file_changed': 'File changed. Rescan and try again.',
    'hard_link': 'This file has hard links.',
    'move_volume': 'Only files on the home folder’s volume can be moved to the Trash.',
    'no_surviving_copy': 'Could not verify a remaining copy.',
    'metadata_mismatch': 'Files have the same contents but different attributes. Keep them for review.',
    'candidate_required': 'Keep a copy or use --candidate to select another item from the report.',
    'confirm_trash': 'Move {path!r} to the macOS Trash. Type TRASH to confirm.',
    'lock_unavailable': 'Could not safely lock the cleanup operation.',
    'trash_volume': 'The Trash is on a different volume from the home folder.',
    'moved_no_location': 'macOS moved the file to the Trash without returning its location. Restore it in Finder.',
    'moved_unexpected_location': 'File moved to {moved}. Restore it in Finder.',
    'moved_no_receipt': 'File moved to {moved}. The receipt could not be created. Restore it in Finder.',
    'moved_unverified': 'File moved to {moved}. Its identity could not be verified. Restore it in Finder.',
    'survivor_changed': 'The remaining copy changed or no longer exists.',
    'restore_outside_scope': 'The restore source or destination is outside the allowed folders.',
    'original_folder_missing': 'The original folder no longer exists.',
    'trash_item_missing': 'The file is no longer in the Trash. The Trash may have been emptied.',
    'trash_item_changed': 'The file in the Trash changed.',
    'audit_heading': 'Read-only Mac File Audit',
    'audit_roots': 'Scanned locations: {roots}.',
    'audit_size': 'Scanned {count:,} files with a logical size of {size}.',
    'audit_savings': 'Exact copies account for {size} of potential logical savings.',
    'audit_space_note': 'Shared APFS blocks and the Trash affect actual disk space recovered.',
    'folder_sizes': 'Folder sizes',
    'largest_files': 'Largest files',
    'old_installers': 'Installers at least 90 days old',
    'archives': 'Archives',
    'identical_copies': 'Exact copies',
    'attribute_variants': 'Same contents, different attributes',
    'audit_group_heading': '## {heading} ({count} groups)',
    'group_item_size': '- {size} each',
    'scan_issues': 'Skipped items and scan issues',
    'protected_label': 'Protected path',
    'different_device_or_dataless': 'On another volume or not downloaded',
    'hard_link_label': 'Hard link (excluded from duplicate comparison)',
    'special_file_label': 'Symbolic link or special file',
    'report_incompatible': 'This report is incompatible. Run a new scan.',
    'incomplete_report': 'The scan is incomplete. Run scan to review the report.',
    'survivor_path': 'Remaining copy: {path!r}.',
    'candidate_without_copy': 'You selected a cleanup candidate with no matching copy in the report.',
    'restore_command': 'Moved to the Trash. Restore command:',
    'cli_survivor_warning': 'Warning: {warning} Use the command above to restore this file.',
    'restored_path': 'Restored {path}.',
    'cli_moved_without_receipt': 'Moved to the Trash without a restore receipt. {detail}',
    'operation_failed': 'Operation failed. {detail}',
    'trash_helper_failed': 'macOS could not complete the Trash operation.',
    'file_large': 'The file is at least 250 MiB.',
    'installer_old': 'The installer is more than 90 days old.',
    'file_archive': 'This file is a compressed archive.',
    'select_local_folder': 'Select at least one local folder.',
    'duplicate_reason': 'Contents and attributes match. Keep at least one copy.',
    'metadata_reason': 'Contents match but attributes differ. Keep these files for review.',
    'keep_project_asset': 'Keep this project asset.',
    'review_file_purpose': 'Confirm what this file is for.',
    'protected_or_skipped_folder': 'This file is in a protected or skipped folder.',
    'row_hard_link': 'The file has hard links.',
    'row_other_volume': 'Only files on the home folder’s volume can be moved.',
    'scan_read_only': 'The scan is incomplete. Results are view-only.',
    'more_scan_issues': '{count} more items could not be scanned.',
    'scan_incomplete': 'The scan is incomplete. Rescan and try again.',
    'private_backup_folder': 'Only your account may access the backup folder.',
    'invalid_move_paths': 'The cleanup list contains an invalid file path.',
    'helper_missing': 'The Trash helper is missing. Download Obliterator again.',
    'scan_version': 'This scan version is incompatible. Rescan and try again.',
    'scan_expired': 'The scan has expired. Rescan and try again.',
    'outside_cleanup_scope': 'This item is protected or outside the scanned cleanup scope.',
    'keep_one_copy': 'Keep at least one copy from this duplicate group.',
    'check_trash_access': 'Check access to the file and the Trash.',
    'trash_failed': 'Trash operation failed. {detail}',
    'moved': 'Moved to the Trash.',
    'moved_with_warning': 'Moved to the Trash. {warning} Restore the file from History.',
    'restore_destination_protected': 'The restore destination is protected.',
    'restore_destination_exists': 'A file already exists at the original path. Both files were kept.',
    'restore_failed': 'Could not restore the file. Check access to the file and folder.',
    'restored_original': 'Restored to the original path.',
    'backup_unsaved': '{result} Backup receipt could not be saved. {detail}',
    'backup_not_updated': '{result} Backup receipt could not be updated. {detail}',
    'backup_check_access': 'Check access to the backup folder.',
    'command_required': 'Specify scan, move, or restore.',
    'request_object_required': 'Provide a JSON request object.',
    'ai_instructions': 'AI project instructions.',
    'ai_project_source': 'Project documentation, source code, or a database.',
    'ai_delivery_name': 'The name suggests a deliverable, final draft, or handoff.',
    'ai_tool_folder': 'In the {folder} automation output folder.',
    'ai_temp_suffix': 'Temporary file or log in an AI output folder.',
    'ai_output_folder': 'In the {folder} output folder.',
    'ai_name_hint': 'The name mentions an AI tool or generated output.',
    'ai_protected_root': 'The inventory folder is protected.',
    'ai_temporary_label': 'Possible temporary files and automation output',
    'ai_review_label': 'Files whose purpose or version needs review',
    'ai_keep_label': 'Project rules and deliverables to keep',
    'ai_report_heading': '# Read-only AI and Automation Inventory',
    'ai_scan_root': 'Scanned `{root}`.',
    'ai_examined': 'Checked metadata for {count:,} regular files.',
    'ai_detection_note': 'The scan uses filenames, folders, and project markers. Confirm each item’s source and purpose.',
    'ai_candidate_count': 'Found {count:,} candidates across {projects:,} projects or locations.',
    'ai_copy_count': 'Found {count} possible copy groups by project, filename, and size. Check the contents.',
    'ai_issue_count': 'Could not read {count} locations or files.',
    'ai_top_projects': '## Top 15 projects and locations',
    'ai_top_copies': '## Top 12 possible copy groups',
    'ai_organization': '## Organizing outputs',
    'ai_organize_folders': '1. Use consistent paths for AI outputs. Put drafts and working files in `artifacts/work/` and approved deliverables in `artifacts/deliverables/`. Label versions or dates.',
    'ai_organize_sources': '2. Record the source, final path, and reason for keeping outputs in project instructions or the delivery list. Confirm deliverables, assets, scripts, and reproducibility files at handoff.',
    'ai_organize_expiry': '3. Give rebuildable screenshots, logs, and test outputs their own location and retention period. Check that they can be reproduced, then review the read-only report and select files individually.',
    'ai_organize_json': '4. This Markdown report shows examples. See the JSON in the same folder for the full inventory, classification reasons, and scan issues.',
    'ai_inspect_failed': 'Inventory failed. {detail}',
}

ZH_HANT = {
    'reason_separator': ' · ',
    'warning_item': '{path} · {reason}',
    'list_separator': '，',
    'root_separator': '、',
    'ai_group_heading': '## {label}（{count}）',
    'access_denied': '權限不足，無法存取檔案或資料夾',
    'invalid_path_component': '路徑包含符號連結或非目錄項目',
    'source_access_denied': '權限不足，無法存取來源路徑',
    'invalid_source_component': '來源路徑包含符號連結或非目錄項目',
    'path_missing': '檔案或資料夾已不存在',
    'trash_unopenable': '垃圾桶無法開啟',
    'trash_unopenable_detail': '垃圾桶無法開啟。{detail}',
    'xattr_too_large': '延伸屬性超過可安全比對的上限',
    'xattr_changed': '延伸屬性在掃描期間變更',
    'changed_during_scan': '檔案在掃描期間變更',
    'protected_scan_root': '掃描根目錄受保護',
    'local_regular_only': '只支援本機一般檔案',
    'protected_path': '路徑受保護',
    'not_in_scan': '檔案不在這次掃描的範圍',
    'file_changed': '檔案已變更，請重新掃描',
    'hard_link': '此檔案有硬連結',
    'move_volume': '垃圾桶操作限使用者家目錄所在的磁碟區',
    'no_surviving_copy': '無法確認仍有可保留的副本',
    'metadata_mismatch': '相同內容帶有不同檔案屬性，請保留並人工檢查',
    'candidate_required': '需要有可保留的副本，或使用 --candidate 指定報告中的其他清理候選',
    'confirm_trash': '將 {path!r} 移到 macOS 垃圾桶。輸入 TRASH 確認：',
    'lock_unavailable': '無法安全鎖定清理操作',
    'trash_volume': '垃圾桶不在使用者家目錄所在的磁碟區',
    'moved_no_location': '檔案已移到垃圾桶，但 macOS 沒有回傳位置。請從 Finder 還原。',
    'moved_unexpected_location': '檔案已移至 {moved}，請從 Finder 還原',
    'moved_no_receipt': '檔案已移至 {moved}，無法建立回條，請從 Finder 還原',
    'moved_unverified': '檔案已移至 {moved}，無法驗證其身分，請從 Finder 還原',
    'survivor_changed': '保留副本已不存在或已變更。',
    'restore_outside_scope': '還原來源或目的地超出允許範圍',
    'original_folder_missing': '原資料夾已不存在',
    'trash_item_missing': '垃圾桶中已找不到這個檔案（可能已清空垃圾桶）',
    'trash_item_changed': '垃圾桶中的檔案已變更',
    'audit_heading': 'Mac 檔案唯讀健檢',
    'audit_roots': '掃描位置 {roots}',
    'audit_size': '掃描 {count:,} 個檔案，邏輯大小 {size}。',
    'audit_savings': '完全相同的副本預估可減少 {size} 的邏輯大小。',
    'audit_space_note': '磁碟實際釋放量會受 APFS 共用區塊與垃圾桶影響。',
    'folder_sizes': '資料夾容量',
    'largest_files': '最大檔案',
    'old_installers': '舊安裝檔（至少 90 天）',
    'archives': '壓縮檔',
    'identical_copies': '完全相同的副本',
    'attribute_variants': '內容相同、檔案屬性不同',
    'audit_group_heading': '## {heading}（{count} 組）',
    'group_item_size': '- 每份 {size}',
    'scan_issues': '略過項目與掃描問題',
    'protected_label': '保護路徑',
    'different_device_or_dataless': '跨磁碟區或未下載',
    'hard_link_label': '硬連結（略過重複比對）',
    'special_file_label': '符號連結或特殊檔案',
    'report_incompatible': '報告版本與工具不相容',
    'incomplete_report': '掃描有未完成的項目，請先執行 scan 檢視報告',
    'survivor_path': '保留副本 {path!r}',
    'candidate_without_copy': '你指定的清理候選，報告沒有可保留的對應副本',
    'restore_command': '已移到垃圾桶。還原命令：',
    'cli_survivor_warning': '警告：{warning}請使用上方命令還原這個檔案。',
    'restored_path': '已還原 {path}',
    'cli_moved_without_receipt': '已移到垃圾桶，但沒有還原回條。{detail}',
    'operation_failed': '操作失敗 · {detail}',
    'trash_helper_failed': 'macOS 未完成垃圾桶操作',
    'file_large': '檔案至少有 250 MiB',
    'installer_old': '安裝檔已超過 90 天',
    'file_archive': '此檔案是壓縮封存檔',
    'select_local_folder': '請選擇至少一個本機資料夾',
    'duplicate_reason': '內容與檔案屬性相同，群組至少保留一份',
    'metadata_reason': '內容相同但檔案屬性不同，請保留並人工檢查',
    'keep_project_asset': '建議保留的專案資產',
    'review_file_purpose': '用途待確認',
    'protected_or_skipped_folder': '位於受保護或略過的資料夾',
    'row_hard_link': '檔案有硬連結',
    'row_other_volume': '只能移動使用者家目錄所在磁碟區的檔案',
    'scan_read_only': '掃描未完成，本次結果僅能檢視。',
    'more_scan_issues': '另有 {count} 個項目無法掃描。',
    'scan_incomplete': '掃描未完成，請重新掃描',
    'private_backup_folder': '操作紀錄備援目錄必須限本人存取',
    'invalid_move_paths': '待清理清單包含無效的檔案路徑',
    'helper_missing': '找不到垃圾桶元件，請重新下載 Obliterator。',
    'scan_version': '掃描版本不相容，請重新掃描',
    'scan_expired': '掃描已過期，請重新掃描',
    'outside_cleanup_scope': '此項目受保護或不在掃描的可清理範圍',
    'keep_one_copy': '重複群組至少需保留一份',
    'check_trash_access': '請確認檔案與垃圾桶可存取',
    'trash_failed': '垃圾桶操作失敗。{detail}',
    'moved': '已移到垃圾桶',
    'moved_with_warning': '已移到垃圾桶，但{warning}請在操作紀錄還原這個檔案。',
    'restore_destination_protected': '還原目的地受保護',
    'restore_destination_exists': '原路徑已有檔案，已保留兩邊的檔案',
    'restore_failed': '無法還原，請確認檔案與資料夾可存取',
    'restored_original': '已還原至原路徑',
    'backup_unsaved': '{result}。備援紀錄未儲存 · {detail}',
    'backup_not_updated': '{result}。備援紀錄未更新 · {detail}',
    'backup_check_access': '請確認備援資料夾可存取',
    'command_required': '請指定 scan、move 或 restore',
    'request_object_required': '請提供 JSON 請求物件',
    'ai_instructions': 'AI 工作指引',
    'ai_project_source': '專案說明、程式原始碼或資料庫',
    'ai_delivery_name': '檔名顯示可能是交付、定稿或交接檔',
    'ai_tool_folder': '位於 {folder} 自動化產物目錄',
    'ai_temp_suffix': 'AI 產物範圍內的暫存或日誌副檔名',
    'ai_output_folder': '位於 {folder} 產物目錄',
    'ai_name_hint': '檔名包含 AI 工具或生成產物標記',
    'ai_protected_root': '盤點根目錄受保護',
    'ai_temporary_label': '可能的暫存與自動化產物',
    'ai_review_label': '用途或版本待確認',
    'ai_keep_label': '建議保留的規則與交付檔',
    'ai_report_heading': '# AI 與自動化產物唯讀盤點',
    'ai_scan_root': '掃描範圍 `{root}`。',
    'ai_examined': '檢查 {count:,} 個一般檔案的中繼資料。',
    'ai_detection_note': '候選根據檔名、目錄及專案標記辨識，需由使用者確認來源和用途。',
    'ai_candidate_count': '共 {count:,} 個候選，分布在 {projects:,} 個專案或位置。',
    'ai_copy_count': '疑似副本 {count} 組。比對依專案、檔名及大小，內容尚待確認。',
    'ai_issue_count': '無法讀取的位置或檔案 {count} 筆。',
    'ai_top_projects': '## 專案與位置前 15 名',
    'ai_top_copies': '## 疑似副本前 12 組',
    'ai_organization': '## 整理方式',
    'ai_organize_folders': '1. 每個專案用固定路徑存放 AI 產物。以 `artifacts/work/` 放比稿與過程，`artifacts/deliverables/` 放核可交付，並明確標記版本或日期。',
    'ai_organize_sources': '2. 在專案指引或交付清單記載來源、最終輸出路徑和保留理由。每次結案確認交付、素材、腳本及可重現所需的檔案都已就位。',
    'ai_organize_expiry': '3. 可重建的瀏覽器截圖、日誌與測試輸出設獨立路徑和保留期限。先抽查能否重跑，再用清理工具的唯讀報告比對內容，逐項選擇。',
    'ai_organize_json': '4. 這份 Markdown 載入部分範例；完整清單、分類依據和略過問題寫在同目錄的 JSON。',
    'ai_inspect_failed': '盤點失敗 · {detail}',
}


def normalize_lang(value: object) -> Literal["en", "zh-Hant"]:
    return "zh-Hant" if isinstance(value, str) and value == "zh-Hant" else "en"


def cli_lang(explicit):
    if explicit is not None:
        return normalize_lang(explicit)
    locale = next((value for name in ("LC_ALL", "LC_MESSAGES", "LANG")
                   if (value := os.environ.get(name))), "")
    return "zh-Hant" if locale.startswith(("zh_TW", "zh_HK", "zh_MO", "zh-Hant", "zh_Hant")) else "en"


def message(key, lang, **args) -> str:
    table = ZH_HANT if normalize_lang(lang) == "zh-Hant" else EN
    return table[key].format(**args)


def absolute(path):
    return Path(os.path.abspath(Path(path).expanduser()))


@lru_cache(maxsize=1024)
def normalized_parts(path):
    return tuple(unicodedata.normalize("NFD", p).casefold() for p in path.parts)


def under(path, parent):
    prefix = normalized_parts(parent)
    return normalized_parts(path)[:len(prefix)] == prefix


def protected_path(path, custom, file_leaf=False, visible_dot_dirs=()):
    if path == Path("/") or any(under(path, p) for p in (*SYSTEM, *custom)):
        return True
    for index, part in enumerate(path.parts[1:], 1):
        name = part.casefold()
        if ((name.startswith(".") and name not in visible_dot_dirs)
                or name.startswith(("onedrive", "dropbox", "box drive", "icloud drive",
                             "google drive", "google-drive", "com~apple~clouddocs"))
                or name in {"backup", "backups", "backups.backupdb", "cloudstorage",
                            "mobile documents", "box", "synologydrive"}
                or (Path(name).suffix in PACKAGES
                    and not (file_leaf and index == len(path.parts) - 1))):
            return True
    return False


@contextmanager
def directory_fd(path):
    # Walk every ancestor without following symlinks, including those changed mid-scan.
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with ExitStack() as stack:
        fd = os.open("/", flags)
        stack.callback(os.close, fd)
        for part in path.parts[1:]:
            fd = os.open(part, flags, dir_fd=fd)
            stack.callback(os.close, fd)
        yield fd


def operation_error_message(error, *, fallback=None, lang="en"):
    if isinstance(error, OSError):
        if error.errno in {errno.EACCES, errno.EPERM}:
            return message("access_denied", lang)
        if error.errno in {errno.ELOOP, errno.ENOTDIR}:
            return message("invalid_path_component", lang)
        if fallback is not None and error.errno is not None:
            return fallback
        if error.errno == errno.ENOENT:
            return message("path_missing", lang)
    return str(error)


@contextmanager
def source_path_errors(lang):
    # Keep source revalidation errors distinct from failures opening or using the Trash.
    try:
        yield
    except OSError as error:
        if error.errno in {errno.EACCES, errno.EPERM}:
            raise ValueError(message("source_access_denied", lang)) from error
        if error.errno in {errno.ELOOP, errno.ENOTDIR}:
            raise ValueError(message("invalid_source_component", lang)) from error
        raise


@contextmanager
def trash_directory_fd(path, *, lang="en"):
    # Translate opening errors without masking errors from the operation itself.
    with ExitStack() as stack:
        try:
            fd = stack.enter_context(directory_fd(path))
        except OSError as error:
            detail = operation_error_message(error, fallback="", lang=lang) if error.errno is not None else ""
            text = message("trash_unopenable", lang)
            if detail:
                text = message("trash_unopenable_detail", lang, detail=detail)
            raise ValueError(text) from error
        yield fd


def scan_root(path):
    # macOS exposes these temporary directories as system aliases.
    if path.parts[1:2] in {("tmp",), ("var",)}:
        return Path("/private") / path.relative_to("/")
    return path


def identity(info):
    return [info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns,
            info.st_mode, info.st_nlink, info.st_flags, info.st_uid, info.st_gid]


def safe_regular(info):
    return stat.S_ISREG(info.st_mode) and not info.st_flags & DATALESS


def read_xattr(fd, name=None, *, lang="en"):
    if name is None:
        def read(buffer, length):
            return LIBC.flistxattr(fd, buffer, length, 0)
    else:
        def read(buffer, length):
            return LIBC.fgetxattr(fd, name, buffer, length, 0, 0)
    length = read(None, 0)
    if length < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if length > 4 * MIB:
        raise OSError(message("xattr_too_large", lang))
    buffer = ctypes.create_string_buffer(length)
    if read(buffer, length) != length:
        raise OSError(message("xattr_changed", lang))
    return buffer.raw


def read_acl(fd):
    acl = LIBC.acl_get_fd_np(fd, ACL_TYPE_EXTENDED)
    if not acl:
        error = ctypes.get_errno()
        if error == errno.ENOENT:
            return b""
        raise OSError(error, os.strerror(error))
    try:
        length = ctypes.c_ssize_t()
        text = LIBC.acl_to_text(acl, ctypes.byref(length))
        if not text:
            error = ctypes.get_errno()
            raise OSError(error, os.strerror(error))
        try:
            return ctypes.string_at(text, length.value)
        finally:
            LIBC.acl_free(text)
    finally:
        LIBC.acl_free(acl)


def fingerprint(path, expected, *, lang="en"):
    with directory_fd(path.parent) as parent:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        fd = os.open(path.name, flags, dir_fd=parent)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not safe_regular(info) or identity(info) != expected:
                raise OSError(message("changed_during_scan", lang))
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
            attrs = read_xattr(fd, lang=lang).split(b"\x00")
            metadata = hashlib.sha256(repr((info.st_mode, info.st_uid, info.st_gid,
                                            info.st_flags)).encode("ascii"))
            metadata.update(hashlib.sha256(read_acl(fd)).digest())
            for name in sorted(filter(None, attrs)):
                value = read_xattr(fd, name, lang=lang)
                metadata.update(name + b"\x00")
                metadata.update(hashlib.sha256(value).digest())
            if identity(os.fstat(fd)) != expected:
                raise OSError(message("changed_during_scan", lang))
    return digest, metadata.hexdigest()


def scan(roots, protected=(), *, exclude=None, lang="en"):
    roots = list(dict.fromkeys(scan_root(absolute(path)) for path in roots))
    custom = [scan_root(absolute(path)) for path in protected]
    files, issues, skipped = {}, [], Counter()
    by_size, folders = defaultdict(list), Counter()
    seen_inodes = set()
    taken_at = time.time()
    for root in roots:
        if protected_path(root, custom) or (exclude is not None and exclude(root)):
            issues.append({"path": str(root), "reason": message("protected_scan_root", lang)})
            continue
        try:
            with directory_fd(root) as fd:
                root_device = os.fstat(fd).st_dev
        except OSError as error:
            issues.append({"path": str(root), "reason": operation_error_message(error, lang=lang)})
            continue
        pending = [root]
        while pending:
            folder = pending.pop()
            try:
                with directory_fd(folder) as fd, os.scandir(fd) as entries:
                    for entry in entries:
                        path = folder / entry.name
                        if protected_path(path, custom, file_leaf=True) or (exclude is not None and exclude(path)):
                            skipped["protected"] += 1
                            continue
                        try:
                            info = entry.stat(follow_symlinks=False)
                        except OSError as error:
                            issues.append({"path": str(path), "reason": operation_error_message(error, lang=lang)})
                            continue
                        if info.st_dev != root_device or info.st_flags & DATALESS:
                            skipped["other_device_or_dataless"] += 1
                        elif stat.S_ISDIR(info.st_mode):
                            if path.suffix.lower() in PACKAGES:
                                skipped["protected"] += 1
                            else:
                                pending.append(path)
                        elif stat.S_ISREG(info.st_mode) and str(path) not in files:
                            inode = (info.st_dev, info.st_ino)
                            if info.st_nlink == 1 and inode in seen_inodes:
                                continue
                            seen_inodes.add(inode)
                            key = str(path)
                            files[key] = {"path": key, "bytes": info.st_size,
                                          "identity": identity(info)}
                            relative = path.relative_to(root)
                            bucket = root / relative.parts[0] if len(relative.parts) > 1 else root
                            folders[str(bucket)] += info.st_size
                            if info.st_nlink == 1:
                                by_size[info.st_size].append(key)
                            else:
                                skipped["hard_links_for_deduplication"] += 1
                        elif not stat.S_ISREG(info.st_mode):
                            skipped["links_or_special_files"] += 1
            except OSError as error:
                issues.append({"path": str(folder), "reason": operation_error_message(error, lang=lang)})

    duplicates, metadata_variants = [], []
    for size, paths in by_size.items():
        if len(paths) < 2:
            continue
        by_digest = defaultdict(lambda: defaultdict(list))
        for path in paths:
            try:
                digest, attrs = fingerprint(Path(path), files[path]["identity"], lang=lang)
            except OSError as error:
                issues.append({"path": path, "reason": operation_error_message(error, lang=lang)})
                continue
            by_digest[digest][attrs].append(path)
        for digest, variants in by_digest.items():
            if len(variants) > 1:
                metadata_variants.append({"bytes_each": size,
                                          "paths": sorted(p for group in variants.values() for p in group)})
            for attrs, copies in variants.items():
                if len(copies) > 1:
                    duplicates.append({"bytes_each": size, "paths": sorted(copies),
                                       "logical_savings": size * (len(copies) - 1),
                                       "fingerprint": [digest, attrs]})
    biggest = sorted(files.values(), key=lambda f: (-f["bytes"], f["path"]))
    duplicates.sort(key=lambda group: (-group["logical_savings"], group["paths"]))
    return {
        "version": 2,
        "roots": [str(root) for root in roots],
        "protected": [str(path) for path in custom],
        "files_scanned": len(files),
        "logical_bytes": sum(f["bytes"] for f in biggest),
        "folder_bytes": dict(folders.most_common()),
        "largest": biggest[:20],
        "large_files": [f for f in biggest if f["bytes"] >= LARGE],
        "old_installers": [f for f in biggest if Path(f["path"]).suffix.lower() in INSTALLERS
                           and taken_at - f["identity"][3] / 1e9 >= OLD],
        "archives": [f for f in biggest if Path(f["path"]).suffix.lower() in ARCHIVES],
        "duplicates": duplicates,
        "metadata_variants": metadata_variants,
        "duplicate_logical_bytes": sum(group["logical_savings"] for group in duplicates),
        "skipped": dict(skipped),
        "issues": issues,
        "files": files,
    }


def current_identity(path, *, lang="en"):
    with directory_fd(path.parent) as parent:
        info = os.stat(path.name, dir_fd=parent, follow_symlinks=False)
        if not safe_regular(info):
            raise ValueError(message("local_regular_only", lang))
        return identity(info)


def duplicate_group(path, audit):
    return next((group for group in audit["duplicates"] if path in group["paths"]), None)


def check_selection(path, audit, protected, candidate=False, *, additional_candidates=(), lang="en"):
    if protected_path(path, protected, file_leaf=True):
        raise ValueError(message("protected_path", lang))
    key = str(path)
    file = audit["files"].get(key)
    if file is None:
        raise ValueError(message("not_in_scan", lang))
    with source_path_errors(lang):
        current = current_identity(path, lang=lang)
    if current != file["identity"]:
        raise ValueError(message("file_changed", lang))
    if current[6] != 1:
        raise ValueError(message("hard_link", lang))
    if current[0] != HOME.stat().st_dev:
        raise ValueError(message("move_volume", lang))
    group = duplicate_group(key, audit)
    if group is not None:
        expected = group["fingerprint"]
        with source_path_errors(lang):
            if list(fingerprint(path, current, lang=lang)) != expected:
                raise ValueError(message("file_changed", lang))
        for other in group["paths"]:
            peer = Path(other)
            if key == other or protected_path(peer, protected, file_leaf=True):
                continue
            peer_identity = audit["files"][other]["identity"]
            if peer_identity[:2] == current[:2] or peer_identity[6] != 1:
                continue
            try:
                if list(fingerprint(peer, peer_identity, lang=lang)) == expected:
                    return peer
            except OSError:
                continue
        raise ValueError(message("no_surviving_copy", lang))
    if any(key in group["paths"] for group in audit["metadata_variants"]):
        raise ValueError(message("metadata_mismatch", lang))
    if candidate and (key in additional_candidates or any(
            f["path"] == key for name in ("large_files", "old_installers", "archives") for f in audit[name])):
        return
    raise ValueError(message("candidate_required", lang))


def confirm_move(path, file_bytes=None, reason=None, *, lang="en"):
    if not sys.stdin.isatty():
        return False
    if reason is not None:
        print(f"{size_label(file_bytes)} · {reason}", file=sys.stderr)
    print(message("confirm_trash", lang, path=str(path)), file=sys.stderr)
    return sys.stdin.readline().strip() == "TRASH"


def trash_lock_path(*, lang="en"):
    size = LIBC.confstr(DARWIN_USER_TEMP_DIR, None, 0)
    if not size:
        raise ValueError(message("lock_unavailable", lang))
    buffer = ctypes.create_string_buffer(size)
    written = LIBC.confstr(DARWIN_USER_TEMP_DIR, buffer, size)
    directory = Path(os.fsdecode(buffer.value))
    if not 0 < written <= size or not directory.is_absolute():
        raise ValueError(message("lock_unavailable", lang))
    return directory / f"stanley-file-cleaner-{os.getuid()}.lock"


@contextmanager
def trash_lock(*, lang="en"):
    fd = os.open(trash_lock_path(lang=lang), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o600):
            raise ValueError(message("lock_unavailable", lang))
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


class MovedWithoutReceipt(ValueError):
    """The operating system moved the item but its restore receipt is unavailable."""


@contextmanager
def trash_helper(native_helper):
    if native_helper is not None:
        yield native_helper
        return
    with tempfile.TemporaryDirectory(prefix="file-cleaner-") as work:
        binary = Path(work) / "trash"
        subprocess.run(["/usr/bin/clang", "-fobjc-arc", "-framework", "Foundation",
                        str(Path(__file__).with_name("trash.m")), "-o", str(binary)], check=True)
        yield binary


def trash_helper_error(error, lang):
    detail = error.stderr
    if isinstance(detail, bytes):
        detail = detail.decode("utf-8", "replace")
    detail = detail.removesuffix("\n") if detail else ""
    if detail == "changed":
        return message("file_changed", lang)
    return detail or message("trash_helper_failed", lang)


def move_to_trash(path, audit, protected, candidate, *, native_helper=None, additional_candidates=(),
                  on_warning=None, lang="en"):
    with trash_lock(lang=lang):
        survivor = check_selection(path, audit, protected, candidate,
                                   additional_candidates=additional_candidates, lang=lang)
        with trash_directory_fd(TRASH, lang=lang) as trash_fd:
            trash_location = os.fstat(trash_fd)
            if trash_location.st_dev != HOME.stat().st_dev:
                raise ValueError(message("trash_volume", lang))
            original = audit["files"][str(path)]["identity"]
            with trash_helper(native_helper) as binary:
                with source_path_errors(lang):
                    if current_identity(path, lang=lang) != original:
                        raise ValueError(message("file_changed", lang))
                command = [str(binary), os.fsencode(path), *map(str, original)]
                result = subprocess.check_output(command, stderr=subprocess.PIPE)
            if not result:
                raise MovedWithoutReceipt(message("moved_no_location", lang))
            moved = Path(os.fsdecode(result))
            if moved.parent != TRASH:
                raise MovedWithoutReceipt(message("moved_unexpected_location", lang, moved=moved))
            try:
                moved_identity = current_identity(moved, lang=lang)
            except (OSError, ValueError) as error:
                raise MovedWithoutReceipt(message("moved_no_receipt", lang, moved=moved)) from error
            if moved_identity[:3] != original[:3]:
                raise MovedWithoutReceipt(message("moved_unverified", lang, moved=moved))
            if survivor is not None:
                expected = duplicate_group(str(path), audit)["fingerprint"]
                try:
                    still_matches = list(fingerprint(
                        survivor, audit["files"][str(survivor)]["identity"], lang=lang)) == expected
                except OSError:
                    still_matches = False
                if not still_matches and on_warning is not None:
                    on_warning(message("survivor_changed", lang))
    return {"original": str(path), "trash": str(moved), "identity": moved_identity}


def restore(receipt, trash, protected=(), *, lang="en"):
    original = scan_root(absolute(receipt["original"]))
    source = absolute(receipt["trash"])
    if source.parent != trash or protected_path(original, protected, file_leaf=True):
        raise ValueError(message("restore_outside_scope", lang))
    with trash_directory_fd(trash, lang=lang) as source_fd, ExitStack() as stack:
        try:
            destination_fd = stack.enter_context(directory_fd(original.parent))
        except FileNotFoundError as error:
            raise ValueError(message("original_folder_missing", lang)) from error
        except OSError as error:
            if error.errno in {errno.ENOTDIR, errno.ELOOP}:
                raise ValueError(operation_error_message(error, lang=lang)) from error
            raise
        try:
            info = os.stat(source.name, dir_fd=source_fd, follow_symlinks=False)
        except FileNotFoundError as error:
            raise ValueError(message("trash_item_missing", lang)) from error
        if not safe_regular(info) or info.st_nlink != 1 or identity(info) != receipt["identity"]:
            raise ValueError(message("trash_item_changed", lang))
        # Darwin RENAME_EXCL fails atomically if the original path has been reused.
        result = LIBC.renameatx_np(source_fd, os.fsencode(source.name), destination_fd,
                                   os.fsencode(original.name), 0x00000004)
        if result != 0:
            error = ctypes.get_errno()
            raise OSError(error, os.strerror(error), str(original))
    return original


def size_label(size):
    if size >= MIB:
        return f"{size / MIB:,.1f} MiB"
    return f"{size:,} B"


def report_text(audit, *, lang="en"):
    separator = message("root_separator", lang)
    lines = ["# " + message("audit_heading", lang), "",
             message("audit_roots", lang, roots=separator.join(audit["roots"])), "",
             message("audit_size", lang, count=audit["files_scanned"], size=size_label(audit["logical_bytes"])),
             message("audit_savings", lang, size=size_label(audit["duplicate_logical_bytes"])),
             message("audit_space_note", lang), ""]
    sections = (
        (message("folder_sizes", lang), audit["folder_bytes"].items()),
        (message("largest_files", lang), ((f["path"], f["bytes"]) for f in audit["largest"])),
        (message("old_installers", lang),
         ((f["path"], f["bytes"]) for f in audit["old_installers"])),
        (message("archives", lang), ((f["path"], f["bytes"]) for f in audit["archives"])),
    )
    for heading, rows in sections:
        lines.extend([f"## {heading}", ""])
        lines.extend(f"- {size_label(size)} · {path!r}" for path, size in rows)
        lines.append("")
    for heading, key in ((message("identical_copies", lang), "duplicates"),
                         (message("attribute_variants", lang), "metadata_variants")):
        lines.extend([message("audit_group_heading", lang, heading=heading, count=len(audit[key])), ""])
        for group in audit[key]:
            lines.append(message("group_item_size", lang, size=size_label(group["bytes_each"])))
            lines.extend(f"  - {path!r}" for path in group["paths"])
        lines.append("")
    if audit["issues"] or audit["skipped"]:
        lines.extend(["## " + message("scan_issues", lang), ""])
        labels = {
            "protected": message("protected_label", lang),
            "other_device_or_dataless": message("different_device_or_dataless", lang),
            "hard_links_for_deduplication": message("hard_link_label", lang),
            "links_or_special_files": message("special_file_label", lang),
        }
        lines.extend(f"- {labels[key]} · {value}" for key, value in audit["skipped"].items())
        lines.extend(f"- {issue['path']!r} · {issue['reason']}" for issue in audit["issues"])
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Scan Mac files and review Trash operations.")
    parser.add_argument("--lang", choices=("en", "zh-Hant"))
    commands = parser.add_subparsers(dest="command", required=True)
    audit_command = commands.add_parser("scan", help="Run a read-only scan")
    audit_command.add_argument("roots", nargs="*", type=Path)
    audit_command.add_argument("--format", choices=["text", "json"], default="text")
    trash_command = commands.add_parser("trash", help="Move an individually confirmed file to the Trash")
    trash_command.add_argument("file", type=Path)
    trash_command.add_argument("--report", required=True, type=Path)
    trash_command.add_argument("--candidate", action="store_true")
    restore_command = commands.add_parser("restore", help="Restore a file using its Trash receipt")
    restore_command.add_argument("receipt", type=json.loads)
    for command in (audit_command, trash_command, restore_command):
        command.add_argument("--protect", action="append", type=Path, default=[])
    args = parser.parse_args(argv)
    lang = cli_lang(args.lang)
    protected = [scan_root(absolute(path)) for path in args.protect]
    try:
        if args.command == "scan":
            audit = scan(args.roots or [DEFAULT_ROOT], protected, lang=lang)
            print(json.dumps(audit, ensure_ascii=True, indent=2) if args.format == "json"
                  else report_text(audit, lang=lang))
            return 1 if audit["issues"] else 0
        if args.command == "trash":
            path = scan_root(absolute(args.file))
            with args.report.open(encoding="utf-8") as stream:
                audit = json.load(stream)
            if audit["version"] != 2:
                raise ValueError(message("report_incompatible", lang))
            protected.extend(scan_root(absolute(p)) for p in audit["protected"])
            if audit["issues"]:
                raise ValueError(message("incomplete_report", lang))
            survivor = check_selection(path, audit, protected, args.candidate, lang=lang)
            reason = (message("survivor_path", lang, path=str(survivor)) if survivor is not None
                      else message("candidate_without_copy", lang))
            if not confirm_move(path, audit["files"][str(path)]["bytes"], reason, lang=lang):
                return 0
            warnings = []
            receipt = move_to_trash(path, audit, protected, args.candidate, on_warning=warnings.append, lang=lang)
            print(message("restore_command", lang))
            print(shlex.join([sys.executable, str(Path(__file__).resolve()), "restore",
                              json.dumps(receipt, ensure_ascii=True)]))
            if warnings:
                print(message("cli_survivor_warning", lang, warning=warnings[0]), file=sys.stderr)
                return 3
        else:
            with trash_lock(lang=lang):
                path = restore(args.receipt, TRASH, protected, lang=lang)
            print(message("restored_path", lang, path=path))
    except MovedWithoutReceipt as error:
        print(message("cli_moved_without_receipt", lang, detail=error), file=sys.stderr)
        return 3
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        detail = (trash_helper_error(error, lang) if isinstance(error, subprocess.CalledProcessError)
                  else operation_error_message(error, lang=lang))
        print(message("operation_failed", lang, detail=detail), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
