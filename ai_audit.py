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

from cleaner import DATALESS, HOME, absolute, directory_fd, protected_path, scan_root, size_label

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
DELIVERY = re.compile(r"(?:^|[\W_])(?:final|deliverable|handoff|approved)(?:$|[\W_])|定稿|交付|成品", re.I)
COPY_SUFFIX = re.compile(r"(?:\s*\(\d+\)|[ _-]+(?:copy|副本|複本)(?:\s*\d+)?)$", re.I)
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


def classify(path, tool_context, ai_context, project_uses_ai):
    name = path.name.casefold()
    if name in RULE_FILES:
        return "keep", "AI 工作指引"
    name_hint = bool(AI_NAME.search(name))
    if not (tool_context or ai_context or name_hint):
        if not (project_uses_ai and DELIVERY.search(name)):
            return None
    if name == "readme.md" or path.suffix.casefold() in SOURCE_SUFFIXES:
        return "keep", "專案說明、程式原始碼或資料庫"
    if DELIVERY.search(name):
        return "keep", "檔名顯示可能是交付、定稿或交接檔"
    if tool_context:
        return "temporary", f"位於 {tool_context} 自動化產物目錄"
    if path.suffix.casefold() in TEMP_SUFFIXES:
        return "temporary", "AI 產物範圍內的暫存或日誌副檔名"
    if ai_context:
        return "review", f"位於 {ai_context} 產物目錄"
    return "review", "檔名包含 AI 工具或生成產物標記"


def inspect(root):
    root = scan_root(absolute(root))
    matches, issues = [], []
    copies = defaultdict(list)
    counts = Counter()
    if is_excluded(root) or any(private_name(parent) for parent in root.parents):
        raise ValueError("盤點根目錄受保護")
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
                        issues.append({"path": str(path), "reason": str(error)})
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
                        classification = classify(path, tool_context, ai_context, project_uses_ai)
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
            issues.append({"path": str(folder), "reason": str(error)})
    duplicate_suspects = [{"project": group, "paths": sorted(paths), "bytes_each": size}
                          for (group, _, _, size), paths in copies.items() if len(paths) > 1]
    matches.sort(key=lambda row: (row["category"], -row["bytes"], row["path"]))
    duplicate_suspects.sort(key=lambda row: (-row["bytes_each"], row["paths"]))
    issues.sort(key=lambda row: row["path"])
    return {"root": str(root), "counts": dict(counts), "matches": matches,
            "possible_copies": duplicate_suspects, "issues": issues}


def report(inventory):
    labels = {"temporary": "可能的暫存與自動化產物", "review": "用途或版本待確認",
              "keep": "建議保留的規則與交付檔"}
    root = Path(inventory["root"])
    rows = inventory["matches"]

    def relative(path):
        return str(Path(path).relative_to(root))

    projects = defaultdict(Counter)
    for row in rows:
        projects[row["project"]][row["category"]] += 1
    lines = ["# AI 與自動化產物唯讀盤點", "", f"掃描範圍 `{root}`。",
             f"檢查 {inventory['counts'].get('files_examined', 0):,} 個一般檔案的中繼資料。",
             "候選根據檔名、目錄及專案標記辨識，需由使用者確認來源和用途。", "",
             f"共 {len(rows):,} 個候選，分布在 {len(projects):,} 個專案或位置。",
             f"疑似副本 {len(inventory['possible_copies'])} 組。比對依專案、檔名及大小，內容尚待確認。",
             f"無法讀取的位置或檔案 {len(inventory['issues'])} 筆。", "",
             "## 專案與位置前 15 名", ""]
    for project, counts in sorted(projects.items(), key=lambda item: (-item[1].total(), item[0]))[:15]:
        summary = "，".join(f"{labels[key]} {count}" for key, count in sorted(counts.items()))
        lines.append(f"- {relative(project)!r} · {summary}")
    for key, label in labels.items():
        group = [row for row in rows if row["category"] == key]
        lines.extend(["", f"## {label}（{len(group)}）", ""])
        for row in group[:12]:
            modified = datetime.fromtimestamp(row["modified"]).date().isoformat()
            lines.append(f"- {relative(row['path'])!r} · {size_label(row['bytes'])} · {modified} · {row['reason']}")
    lines.extend(["", "## 疑似副本前 12 組", ""])
    for group in inventory["possible_copies"][:12]:
        lines.append(f"- 每份 {size_label(group['bytes_each'])}")
        lines.extend(f"  - {relative(path)!r}" for path in group["paths"])
    lines.extend(["", "## 整理方式", "",
                  "1. 每個專案用固定路徑存放 AI 產物。以 `artifacts/work/` 放比稿與過程，"
                  "`artifacts/deliverables/` 放核可交付，並明確標記版本或日期。",
                  "2. 在專案指引或交付清單記載來源、最終輸出路徑和保留理由。每次結案確認交付、"
                  "素材、腳本及可重現所需的檔案都已就位。",
                  "3. 可重建的瀏覽器截圖、日誌與測試輸出設獨立路徑和保留期限。"
                  "先抽查能否重跑，再用清理工具的唯讀報告比對內容，逐項選擇。",
                  "4. 這份 Markdown 載入部分範例；完整清單、分類依據和略過問題寫在同目錄的 JSON。"])
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description="唯讀盤點可能的 AI 與自動化產物")
    parser.add_argument("root", type=Path, nargs="?", default=HOME)
    parser.add_argument("--format", choices=["text", "json"], default="text")
    args = parser.parse_args()
    try:
        result = inspect(args.root)
    except (OSError, ValueError) as error:
        parser.exit(1, f"盤點失敗 · {error}\n")
    print(json.dumps(result, ensure_ascii=True, indent=2) if args.format == "json" else report(result),
          end="\n" if args.format == "json" else "")


if __name__ == "__main__":
    main()
