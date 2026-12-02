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


def operation_error_message(error, *, fallback=None):
    if isinstance(error, OSError):
        if error.errno in {errno.EACCES, errno.EPERM}:
            return "權限不足，無法存取檔案或資料夾"
        if error.errno in {errno.ELOOP, errno.ENOTDIR}:
            return "路徑包含符號連結或非目錄項目"
        if fallback is not None and error.errno is not None:
            return fallback
        if error.errno == errno.ENOENT:
            return "檔案或資料夾已不存在"
    return str(error)


@contextmanager
def trash_directory_fd(path):
    # Translate opening errors without masking errors from the operation itself.
    with ExitStack() as stack:
        try:
            fd = stack.enter_context(directory_fd(path))
        except OSError as error:
            message = "垃圾桶無法開啟"
            detail = operation_error_message(error, fallback="") if error.errno is not None else ""
            if detail:
                message += f"。{detail}"
            raise ValueError(message) from error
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


def read_xattr(fd, name=None):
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
        raise OSError("延伸屬性超過可安全比對的上限")
    buffer = ctypes.create_string_buffer(length)
    if read(buffer, length) != length:
        raise OSError("延伸屬性在掃描期間變更")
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


def fingerprint(path, expected):
    with directory_fd(path.parent) as parent:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        fd = os.open(path.name, flags, dir_fd=parent)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not safe_regular(info) or identity(info) != expected:
                raise OSError("檔案在掃描期間變更")
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
            attrs = read_xattr(fd).split(b"\x00")
            metadata = hashlib.sha256(repr((info.st_mode, info.st_uid, info.st_gid,
                                            info.st_flags)).encode("ascii"))
            metadata.update(hashlib.sha256(read_acl(fd)).digest())
            for name in sorted(filter(None, attrs)):
                value = read_xattr(fd, name)
                metadata.update(name + b"\x00")
                metadata.update(hashlib.sha256(value).digest())
            if identity(os.fstat(fd)) != expected:
                raise OSError("檔案在掃描期間變更")
    return digest, metadata.hexdigest()


def scan(roots, protected=(), *, exclude=None):
    roots = list(dict.fromkeys(scan_root(absolute(path)) for path in roots))
    custom = [scan_root(absolute(path)) for path in protected]
    files, issues, skipped = {}, [], Counter()
    by_size, folders = defaultdict(list), Counter()
    seen_inodes = set()
    taken_at = time.time()
    for root in roots:
        if protected_path(root, custom) or (exclude is not None and exclude(root)):
            issues.append({"path": str(root), "reason": "掃描根目錄受保護"})
            continue
        try:
            with directory_fd(root) as fd:
                root_device = os.fstat(fd).st_dev
        except OSError as error:
            issues.append({"path": str(root), "reason": str(error)})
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
                            issues.append({"path": str(path), "reason": str(error)})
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
                issues.append({"path": str(folder), "reason": str(error)})

    duplicates, metadata_variants = [], []
    for size, paths in by_size.items():
        if len(paths) < 2:
            continue
        by_digest = defaultdict(lambda: defaultdict(list))
        for path in paths:
            try:
                digest, attrs = fingerprint(Path(path), files[path]["identity"])
            except OSError as error:
                issues.append({"path": path, "reason": str(error)})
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


def current_identity(path):
    with directory_fd(path.parent) as parent:
        info = os.stat(path.name, dir_fd=parent, follow_symlinks=False)
        if not safe_regular(info):
            raise ValueError("只支援本機一般檔案")
        return identity(info)


def duplicate_group(path, audit):
    return next((group for group in audit["duplicates"] if path in group["paths"]), None)


def check_selection(path, audit, protected, candidate=False, *, additional_candidates=()):
    if protected_path(path, protected, file_leaf=True):
        raise ValueError("路徑受保護")
    key = str(path)
    file = audit["files"].get(key)
    if file is None:
        raise ValueError("檔案不在這次掃描的範圍")
    current = current_identity(path)
    if current != file["identity"]:
        raise ValueError("檔案已變更，請重新掃描")
    if current[6] != 1:
        raise ValueError("此檔案有硬連結")
    if current[0] != HOME.stat().st_dev:
        raise ValueError("垃圾桶操作限使用者家目錄所在的磁碟區")
    group = duplicate_group(key, audit)
    if group is not None:
        expected = group["fingerprint"]
        if list(fingerprint(path, current)) != expected:
            raise ValueError("檔案已變更，請重新掃描")
        for other in group["paths"]:
            peer = Path(other)
            if key == other or protected_path(peer, protected, file_leaf=True):
                continue
            peer_identity = audit["files"][other]["identity"]
            if peer_identity[:2] == current[:2] or peer_identity[6] != 1:
                continue
            try:
                if list(fingerprint(peer, peer_identity)) == expected:
                    return peer
            except OSError:
                continue
        raise ValueError("無法確認仍有可保留的副本")
    if any(key in group["paths"] for group in audit["metadata_variants"]):
        raise ValueError("相同內容帶有不同檔案屬性，請保留並人工檢查")
    if candidate and (key in additional_candidates or any(
            f["path"] == key for name in ("large_files", "old_installers", "archives") for f in audit[name])):
        return
    raise ValueError("需要有可保留的副本，或使用 --candidate 指定報告中的其他清理候選")


def confirm_move(path, file_bytes=None, reason=None):
    if not sys.stdin.isatty():
        return False
    if reason is not None:
        print(f"{size_label(file_bytes)} · {reason}", file=sys.stderr)
    print(f"將 {str(path)!r} 移到 macOS 垃圾桶。輸入 TRASH 確認：", file=sys.stderr)
    return sys.stdin.readline().strip() == "TRASH"


def trash_lock_path():
    size = LIBC.confstr(DARWIN_USER_TEMP_DIR, None, 0)
    if not size:
        raise ValueError("無法安全鎖定清理操作")
    buffer = ctypes.create_string_buffer(size)
    written = LIBC.confstr(DARWIN_USER_TEMP_DIR, buffer, size)
    directory = Path(os.fsdecode(buffer.value))
    if not 0 < written <= size or not directory.is_absolute():
        raise ValueError("無法安全鎖定清理操作")
    return directory / f"stanley-file-cleaner-{os.getuid()}.lock"


@contextmanager
def trash_lock():
    fd = os.open(trash_lock_path(), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o600):
            raise ValueError("無法安全鎖定清理操作")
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


def move_to_trash(path, audit, protected, candidate, *, native_helper=None, additional_candidates=(),
                  on_warning=None):
    with trash_lock():
        survivor = check_selection(path, audit, protected, candidate,
                                   additional_candidates=additional_candidates)
        with trash_directory_fd(TRASH) as trash_fd:
            trash_location = os.fstat(trash_fd)
            if trash_location.st_dev != HOME.stat().st_dev:
                raise ValueError("垃圾桶不在使用者家目錄所在的磁碟區")
            original = audit["files"][str(path)]["identity"]
            with trash_helper(native_helper) as binary:
                if current_identity(path) != original:
                    raise ValueError("檔案已變更，請重新掃描")
                command = [str(binary), os.fsencode(path), *map(str, original)]
                result = subprocess.check_output(command, stderr=subprocess.PIPE)
            if not result:
                raise MovedWithoutReceipt("檔案已移到垃圾桶，但 macOS 沒有回傳位置。請從 Finder 還原。")
            moved = Path(os.fsdecode(result))
            if moved.parent != TRASH:
                raise MovedWithoutReceipt(f"檔案已移至 {moved}，請從 Finder 還原")
            try:
                moved_identity = current_identity(moved)
            except (OSError, ValueError) as error:
                raise MovedWithoutReceipt(f"檔案已移至 {moved}，無法建立回條，請從 Finder 還原") from error
            if moved_identity[:3] != original[:3]:
                raise MovedWithoutReceipt(f"檔案已移至 {moved}，無法驗證其身分，請從 Finder 還原")
            if survivor is not None:
                expected = duplicate_group(str(path), audit)["fingerprint"]
                try:
                    still_matches = list(fingerprint(
                        survivor, audit["files"][str(survivor)]["identity"])) == expected
                except OSError:
                    still_matches = False
                if not still_matches and on_warning is not None:
                    on_warning("保留副本已不存在或已變更。")
    return {"original": str(path), "trash": str(moved), "identity": moved_identity}


def restore(receipt, trash, protected=()):
    original = scan_root(absolute(receipt["original"]))
    source = absolute(receipt["trash"])
    if source.parent != trash or protected_path(original, protected, file_leaf=True):
        raise ValueError("還原來源或目的地超出允許範圍")
    with trash_directory_fd(trash) as source_fd, ExitStack() as stack:
        try:
            destination_fd = stack.enter_context(directory_fd(original.parent))
        except FileNotFoundError as error:
            raise ValueError("原資料夾已不存在") from error
        except OSError as error:
            if error.errno in {errno.ENOTDIR, errno.ELOOP}:
                raise ValueError(operation_error_message(error)) from error
            raise
        info = os.stat(source.name, dir_fd=source_fd, follow_symlinks=False)
        if not safe_regular(info) or info.st_nlink != 1 or identity(info) != receipt["identity"]:
            raise ValueError("垃圾桶中的檔案已變更")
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


def report_text(audit):
    lines = ["# Mac 檔案唯讀健檢", "",
             "掃描位置 " + "、".join(audit["roots"]), "",
             f"掃描 {audit['files_scanned']:,} 個檔案，邏輯大小 {size_label(audit['logical_bytes'])}。",
             f"完全相同的副本預估可減少 {size_label(audit['duplicate_logical_bytes'])} 的邏輯大小。",
             "磁碟實際釋放量會受 APFS 共用區塊與垃圾桶影響。", ""]
    sections = (
        ("資料夾容量", audit["folder_bytes"].items()),
        ("最大檔案", ((f["path"], f["bytes"]) for f in audit["largest"])),
        ("舊安裝檔（至少 90 天）", ((f["path"], f["bytes"]) for f in audit["old_installers"])),
        ("壓縮檔", ((f["path"], f["bytes"]) for f in audit["archives"])),
    )
    for heading, rows in sections:
        lines.extend([f"## {heading}", ""])
        lines.extend(f"- {size_label(size)} · {path!r}" for path, size in rows)
        lines.append("")
    for heading, key in (("完全相同的副本", "duplicates"),
                         ("內容相同、檔案屬性不同", "metadata_variants")):
        lines.extend([f"## {heading}（{len(audit[key])} 組）", ""])
        for group in audit[key]:
            lines.append(f"- 每份 {size_label(group['bytes_each'])}")
            lines.extend(f"  - {path!r}" for path in group["paths"])
        lines.append("")
    if audit["issues"] or audit["skipped"]:
        lines.extend(["## 略過項目與掃描問題", ""])
        labels = {"protected": "保護路徑", "other_device_or_dataless": "跨磁碟區或未下載",
                  "hard_links_for_deduplication": "硬連結（略過重複比對）",
                  "links_or_special_files": "符號連結或特殊檔案"}
        lines.extend(f"- {labels[key]} · {value}" for key, value in audit["skipped"].items())
        lines.extend(f"- {issue['path']!r} · {issue['reason']}" for issue in audit["issues"])
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description="掃描 Mac 檔案並審核垃圾桶操作")
    commands = parser.add_subparsers(dest="command", required=True)
    audit_command = commands.add_parser("scan", help="唯讀掃描")
    audit_command.add_argument("roots", nargs="*", type=Path)
    audit_command.add_argument("--format", choices=["text", "json"], default="text")
    trash_command = commands.add_parser("trash", help="逐項確認後移到垃圾桶")
    trash_command.add_argument("file", type=Path)
    trash_command.add_argument("--report", required=True, type=Path)
    trash_command.add_argument("--candidate", action="store_true")
    restore_command = commands.add_parser("restore", help="使用垃圾桶操作回條還原檔案")
    restore_command.add_argument("receipt", type=json.loads)
    for command in (audit_command, trash_command, restore_command):
        command.add_argument("--protect", action="append", type=Path, default=[])
    args = parser.parse_args(argv)
    protected = [scan_root(absolute(path)) for path in args.protect]
    try:
        if args.command == "scan":
            audit = scan(args.roots or [DEFAULT_ROOT], protected)
            print(json.dumps(audit, ensure_ascii=True, indent=2) if args.format == "json"
                  else report_text(audit))
            return 1 if audit["issues"] else 0
        if args.command == "trash":
            path = scan_root(absolute(args.file))
            with args.report.open(encoding="utf-8") as stream:
                audit = json.load(stream)
            if audit["version"] != 2:
                raise ValueError("報告版本與工具不相容")
            protected.extend(scan_root(absolute(p)) for p in audit["protected"])
            if audit["issues"]:
                raise ValueError("掃描有未完成的項目，請先執行 scan 檢視報告")
            survivor = check_selection(path, audit, protected, args.candidate)
            reason = (f"保留副本 {str(survivor)!r}" if survivor is not None
                      else "你指定的清理候選，報告沒有可保留的對應副本")
            if not confirm_move(path, audit["files"][str(path)]["bytes"], reason):
                return 0
            warnings = []
            receipt = move_to_trash(path, audit, protected, args.candidate, on_warning=warnings.append)
            print("已移到垃圾桶。還原命令：")
            print(shlex.join([sys.executable, str(Path(__file__).resolve()), "restore",
                              json.dumps(receipt, ensure_ascii=True)]))
            if warnings:
                print(f"警告：{warnings[0]}請使用上方命令還原這個檔案。", file=sys.stderr)
                return 3
        else:
            with trash_lock():
                path = restore(args.receipt, TRASH, protected)
            print(f"已還原 {path}")
    except MovedWithoutReceipt as error:
        print(f"已移到垃圾桶，但沒有還原回條。{error}", file=sys.stderr)
        return 3
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        detail = (os.fsdecode(error.stderr).strip()
                  if isinstance(error, subprocess.CalledProcessError) and error.stderr
                  else operation_error_message(error))
        print(f"操作失敗 · {detail}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
