#!/usr/bin/env python3
"""Inspect possible AI and automation outputs without reading file contents."""

import argparse
from collections import Counter, defaultdict
from datetime import datetime
import json
import os
from pathlib import Path
import re
import stat

from cleaner import (DATALESS, HOME, absolute, cli_lang, directory_fd, message,
                     operation_error_message, protected_path, scan_root, size_label)

TOOL_FOLDERS = {".playwright-mcp", "playwright-report", "test-results"}
AI_FOLDERS = {"ai-output", "ai-outputs", "ai-generated", "chatgpt exports", "codex-artifacts",
              "chatcut exports", "claude-artifacts"}
PROJECT_MARKERS = {".git", "agents.md", "claude.md", "package.json", "pyproject.toml", "cargo.toml",
                   "go.mod", "project.toml"}
RULE_FILES = {"agents.md", "claude.md", "gemini.md"}
PRUNED_FOLDERS = {
    "node_modules", "vendor", "venv", "__pycache__", "site-packages", "build", "dist", "target",
    "credentials", "credential", "secrets", "private keys", "keychains",
    "recovery keys", "passwords", "models", "caches",
}
SECRET_PATTERN = re.compile(r"(credential|password|secret|access[_ -]?token|api[_ -]?key|id_rsa|id_ed25519)", re.I)
SECRET_NAMES = {"token", "tokens", "cookie", "cookies", "storagestate", "storage-state",
                "storage_state", "login-data"}
SECRET_SUFFIXES = {".pem", ".key", ".p12", ".pfx", ".mobileprovision", ".kdbx", ".keystore"}
AI_NAME = re.compile(r"(?:^|[\W_])(?:chatgpt|claude|codex|chatcut|gemini|ai[ _-](?:output|generated))[\W_]", re.I)
# The Traditional Chinese filename markers mean "final draft", "deliverable", and "finished product".
DELIVERY = re.compile(
    r"(?:^|[\W_])(?:final|deliverable|handoff|approved)(?:$|[\W_])|\u5b9a\u7a3f|\u4ea4\u4ed8|\u6210\u54c1",
    re.I,
)
# The Traditional Chinese filename suffixes mean "copy" and "duplicate", respectively.
COPY_SUFFIX = re.compile(r"(?:\s*\(\d+\)|[ _-]+(?:copy|\u526f\u672c|\u8907\u672c)(?:\s*\d+)?)$", re.I)
TEMP_SUFFIXES = {".tmp", ".temp", ".log", ".bak", ".partial"}
SOURCE_SUFFIXES = {".py", ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".swift",
                   ".java", ".rb", ".go", ".rs", ".sh", ".sql", ".db", ".sqlite", ".sqlite3"}


def private_name(path):
    return (path.name.casefold() in PRUNED_FOLDERS
            or path.stem.casefold() in SECRET_NAMES
            or path.suffix.casefold() in SECRET_SUFFIXES
            or bool(SECRET_PATTERN.search(path.name)))


def is_excluded(path):
    return (protected_path(path, (), file_leaf=True, visible_dot_dirs={".playwright-mcp"})
            or private_name(path))


def classify(path, tool_context, ai_context, project_uses_ai, *, lang="en"):
    name = path.name.casefold()
    if name in RULE_FILES:
        return "keep", message("ai_instructions", lang)
    name_hint = bool(AI_NAME.search(name))
    if not (tool_context or ai_context or name_hint):
        if not (project_uses_ai and DELIVERY.search(name)):
            return None
    if name == "readme.md" or path.suffix.casefold() in SOURCE_SUFFIXES:
        return "keep", message("ai_project_source", lang)
    if DELIVERY.search(name):
        return "keep", message("ai_delivery_name", lang)
    if tool_context:
        return "temporary", message("ai_tool_folder", lang, folder=tool_context)
    if path.suffix.casefold() in TEMP_SUFFIXES:
        return "temporary", message("ai_temp_suffix", lang)
    if ai_context:
        return "review", message("ai_output_folder", lang, folder=ai_context)
    return "review", message("ai_name_hint", lang)


def inspect(root, *, lang="en"):
    root = scan_root(absolute(root))
    matches, issues = [], []
    copies = defaultdict(list)
    counts = Counter()
    if is_excluded(root) or any(private_name(parent) for parent in root.parents):
        raise ValueError(message("ai_protected_root", lang))
    with directory_fd(root) as fd:
        device = os.fstat(fd).st_dev
    pending = [(root, None, None, None, False)]
    while pending:
        folder, inherited_project, tool_context, ai_context, inherited_ai = pending.pop()
        try:
            with directory_fd(folder) as fd, os.scandir(fd) as entries:
                entries = list(entries)
                names = {entry.name.casefold() for entry in entries}
                folder_name = folder.name.casefold()
                project = str(folder) if names & PROJECT_MARKERS else inherited_project
                project_uses_ai = bool(names & RULE_FILES) or inherited_ai
                if folder_name in TOOL_FOLDERS:
                    tool_context = folder_name
                if folder_name in AI_FOLDERS:
                    ai_context = folder_name
                for entry in entries:
                    path = folder / entry.name
                    if is_excluded(path) or (entry.name.startswith(".") and entry.name != ".playwright-mcp"):
                        counts["protected_or_out_of_scope"] += 1
                        continue
                    try:
                        info = entry.stat(follow_symlinks=False)
                    except OSError as error:
                        issues.append({"path": str(path), "reason": operation_error_message(error, lang=lang)})
                        continue
                    if info.st_dev != device or info.st_flags & DATALESS:
                        counts["other_device_or_dataless"] += 1
                    elif stat.S_ISDIR(info.st_mode):
                        if protected_path(path, (), visible_dot_dirs={".playwright-mcp"}):
                            counts["protected_or_out_of_scope"] += 1
                            continue
                        pending.append((path, project, tool_context, ai_context, project_uses_ai))
                    elif stat.S_ISREG(info.st_mode):
                        counts["files_examined"] += 1
                        classification = classify(path, tool_context, ai_context, project_uses_ai, lang=lang)
                        if classification is None:
                            continue
                        category, reason = classification
                        relative = path.relative_to(root)
                        fallback = root / relative.parts[0] if len(relative.parts) > 1 else root
                        group = project or str(fallback)
                        match = {"path": str(path), "category": category, "reason": reason,
                                 "project": group, "bytes": info.st_size, "modified": info.st_mtime}
                        matches.append(match)
                        if category == "review" and info.st_size > 0 and info.st_nlink == 1:
                            base = COPY_SUFFIX.sub("", path.stem.casefold())
                            copies[(group, base, path.suffix.casefold(), info.st_size)].append(match["path"])
                    else:
                        counts["links_or_special_files"] += 1
        except OSError as error:
            issues.append({"path": str(folder), "reason": operation_error_message(error, lang=lang)})
    duplicate_suspects = [{"project": group, "paths": sorted(paths), "bytes_each": size}
                          for (group, _, _, size), paths in copies.items() if len(paths) > 1]
    matches.sort(key=lambda row: (row["category"], -row["bytes"], row["path"]))
    duplicate_suspects.sort(key=lambda row: (-row["bytes_each"], row["paths"]))
    issues.sort(key=lambda row: row["path"])
    return {"root": str(root), "counts": dict(counts), "matches": matches,
            "possible_copies": duplicate_suspects, "issues": issues}


def report(inventory, *, lang="en"):
    labels = {
        "temporary": message("ai_temporary_label", lang),
        "review": message("ai_review_label", lang),
        "keep": message("ai_keep_label", lang),
    }
    root = Path(inventory["root"])
    rows = inventory["matches"]

    def relative(path):
        return str(Path(path).relative_to(root))

    projects = defaultdict(Counter)
    for row in rows:
        projects[row["project"]][row["category"]] += 1
    lines = [message("ai_report_heading", lang), "", message("ai_scan_root", lang, root=root),
             message("ai_examined", lang, count=inventory["counts"].get("files_examined", 0)),
             message("ai_detection_note", lang), "",
             message("ai_candidate_count", lang, count=len(rows), projects=len(projects)),
             message("ai_copy_count", lang, count=len(inventory["possible_copies"])),
             message("ai_issue_count", lang, count=len(inventory["issues"])), "",
             message("ai_top_projects", lang), ""]
    separator = message("list_separator", lang)
    for project, counts in sorted(projects.items(), key=lambda item: (-item[1].total(), item[0]))[:15]:
        summary = separator.join(f"{labels[key]} {count}" for key, count in sorted(counts.items()))
        lines.append(f"- {relative(project)!r} · {summary}")
    for key, label in labels.items():
        group = [row for row in rows if row["category"] == key]
        lines.extend(["", message("ai_group_heading", lang, label=label, count=len(group)), ""])
        for row in group[:12]:
            modified = datetime.fromtimestamp(row["modified"]).date().isoformat()
            lines.append(f"- {relative(row['path'])!r} · {size_label(row['bytes'])} · {modified} · {row['reason']}")
    lines.extend(["", message("ai_top_copies", lang), ""])
    for group in inventory["possible_copies"][:12]:
        lines.append(message("group_item_size", lang, size=size_label(group["bytes_each"])))
        lines.extend(f"  - {relative(path)!r}" for path in group["paths"])
    lines.extend(["", message("ai_organization", lang), "",
                  message("ai_organize_folders", lang),
                  message("ai_organize_sources", lang),
                  message("ai_organize_expiry", lang),
                  message("ai_organize_json", lang)])
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description="Inventory possible AI and automation outputs without writing files.")
    parser.add_argument("--lang", choices=("en", "zh-Hant"))
    parser.add_argument("root", type=Path, nargs="?", default=HOME)
    parser.add_argument("--format", choices=["text", "json"], default="text")
    args = parser.parse_args()
    lang = cli_lang(args.lang)
    try:
        result = inspect(args.root, lang=lang)
    except (OSError, ValueError) as error:
        parser.exit(1, message("ai_inspect_failed", lang, detail=operation_error_message(error, lang=lang)) + "\n")
    print(json.dumps(result, ensure_ascii=True, indent=2) if args.format == "json" else report(result, lang=lang),
          end="\n" if args.format == "json" else "")


if __name__ == "__main__":
    main()
