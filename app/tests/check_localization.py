#!/usr/bin/env python3
"""Check that every user-visible string in app/*.swift has a zh-Hant translation.

Usage: python3 -B app/tests/check_localization.py [--root APP_DIR] [--dump]

Extracts the literal keys the code looks up (Text, Label, Button, Section, Picker,
TextField, Menu, Toggle, ContentUnavailableView, Window, infoField, infoRow, .help,
.accessibilityLabel, .navigationTitle, .alert, String(localized:)), turns each
interpolation into a SwiftUI format specifier and compares with
zh-Hant.lproj/Localizable.strings. Exit code is 0 only when nothing is wrong.

Interpolation types cannot be read from the source alone, so they are inferred from
the expression text (STRING_RULES / INT_RULES below). An expression that matches
neither rule is an error: rewrite it into a recognisable form (for example put it
in a variable named like the rules expect) or add a rule with the reason.
"""
import argparse
import collections
import glob
import os
import plistlib
import re
import sys

FUNCTION_CALLS = [
    r"Text", r"Label", r"Button", r"Section", r"Picker", r"TextField", r"Menu", r"Toggle",
    r"ContentUnavailableView", r"Window", r"infoField", r"infoRow",
    r"String\s*\(\s*localized:",
]
MEMBER_CALLS = [r"help", r"accessibilityLabel", r"navigationTitle", r"alert", r"confirmationDialog"]
# Functions need an identifier boundary before the name; member calls start at the dot,
# whatever precedes it (self.help, view.accessibilityLabel, a closing parenthesis...).
CALL_RE = re.compile(
    r"(?:(?<!\w)(?:" + "|".join(FUNCTION_CALLS) + r")|\.(?:" + "|".join(MEMBER_CALLS) + r"))"
    r"\s*\(?\s*(?=#*\")")

# Interpolation type inference. Each rule is (regex on the expression, why).
STRING_RULES = [
    (r"\.formatted\(.*\)$", "Foundation .formatted() returns String"),
    (r"^(formatBytes|formatMemory|format|fileName|statusTitle|itemCount|identicalCount|noticeCount|pressureName)\(", "helper returning String"),
    (r"(^|\.)path$", "file path is a String"),
    (r"^(archiveName|rebuilt|pressure|ratioText|ratioLimit|known|name)$", "local String variable"),
]
INT_RULES = [
    (r"(^|\.)count$", "collection count is Int"),
    (r"^(count|days|rest|hours|hoursLimit|minutes|level|unreadable)$", "local Int variable"),
    (r"^Int\(", "explicit Int conversion"),
]
CJK = re.compile("[㐀-鿿]")


class SourceError(ValueError):
    def __init__(self, line, message):
        super().__init__(message)
        self.line = line


def blank_comments(src):
    """Replace comments with spaces, keeping string literals (and line numbers) intact."""
    out, i, n = [], 0, len(src)
    while i < n:
        two = src[i:i + 2]
        if two == "//":
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
        elif two == "/*":
            while i < n and src[i:i + 2] != "*/":
                out.append("\n" if src[i] == "\n" else " ")
                i += 1
            out.append("  ")
            i += 2
        elif re.match(r'#+"', src[i:i + 40]):
            # Raw string: kept as is; extract() reports it if a call uses it as a key.
            hashes = re.match(r"#+", src[i:]).group(0)
            end = src.find('"' + hashes, i + len(hashes) + 1)
            end = n - 1 if end < 0 else end + len(hashes)
            out.append(src[i:end + 1])
            i = end + 1
        elif src[i] == '"':
            if src[i:i + 3] == '"""':
                raise SourceError(src.count("\n", 0, i) + 1, "multi-line string literal is not supported")
            j = i + 1
            depth = 0
            while j < n:
                c = src[j]
                if c == "\\" and depth == 0:
                    if src[j + 1] == "(":
                        depth = 1
                        j += 2
                        continue
                    j += 2
                    continue
                if depth:
                    if c == "(":
                        depth += 1
                    elif c == ")":
                        depth -= 1
                    j += 1
                    continue
                if c == '"':
                    break
                j += 1
            out.append(src[i:j + 1])
            i = j + 1
        else:
            out.append(src[i])
            i += 1
    return "".join(out)


def parse_literal(code, start):
    """Parse the string literal at code[start] == '"'. Returns (segments, end index)."""
    segments, text, i = [], [], start + 1
    while True:
        c = code[i]
        if c == "\\":
            nxt = code[i + 1]
            if nxt == "(":
                depth, j = 1, i + 2
                while depth:
                    if code[j] == '"':
                        raise ValueError("string literal nested inside an interpolation")
                    depth += (code[j] == "(") - (code[j] == ")")
                    j += 1
                if text:
                    segments.append(("t", "".join(text)))
                    text = []
                segments.append(("e", code[i + 2:j - 1].strip()))
                i = j
                continue
            text.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'"}.get(nxt, nxt))
            i += 2
            continue
        if c == '"':
            if text:
                segments.append(("t", "".join(text)))
            return segments, i
        text.append(c)
        i += 1


def specifier(expr):
    for rule, _ in STRING_RULES:
        if re.search(rule, expr):
            return "%@"
    for rule, _ in INT_RULES:
        if re.search(rule, expr):
            return "%lld"
    return None


def extract(root, problems):
    keys = collections.OrderedDict()  # key -> list of "file:line"
    for path in sorted(glob.glob(os.path.join(root, "*.swift"))):
        name = os.path.basename(path)
        raw = open(path, encoding="utf-8").read()
        try:
            code = blank_comments(raw)
        except SourceError as error:
            problems.append(f"{name}:{error.line}: {error}")
            continue
        for number, line in enumerate(code.splitlines(), 1):
            if CJK.search(line):
                problems.append(f"{name}:{number}: Chinese text in Swift source (use an English key)")
        for match in CALL_RE.finditer(code):
            quote = match.end()
            line_no = code.count("\n", 0, quote) + 1
            if code[quote] == "#" or code.startswith('"""', quote):
                problems.append(f"{name}:{line_no}: unsupported string literal form (raw or multi-line) used as a key")
                continue
            try:
                segments, _ = parse_literal(code, quote)
            except ValueError as error:
                problems.append(f"{name}:{line_no}: {error}")
                continue
            key, bad = "", False
            for kind, value in segments:
                if kind == "t":
                    if "%" in value:
                        problems.append(f"{name}:{line_no}: literal '%' in key {value!r} (put it in a variable)")
                        bad = True
                    key += value
                else:
                    spec = specifier(value)
                    if spec is None:
                        problems.append(f"{name}:{line_no}: cannot infer the type of interpolation \\({value})")
                        bad = True
                    key += spec or "?"
            if bad or key == "":
                continue
            keys.setdefault(key, []).append(f"{name}:{line_no}")
    return keys


def read_strings(path, problems):
    if not os.path.exists(path):
        problems.append(f"missing file: {path}")
        return None
    data = open(path, "rb").read()
    text = data.decode("utf-16" if data[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8")
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"(?m)^\s*//.*$", "", text)
    table = {}
    pair = re.compile(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
    leftover = pair.sub("", text).strip()
    if leftover:
        problems.append(f"{path}: cannot parse: {leftover[:60]!r}")

    def unescape(value):
        return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), value)

    for m in pair.finditer(text):
        key, value = unescape(m.group(1)), unescape(m.group(2))
        if key in table:
            problems.append(f"{path}: duplicate key {key!r}")
        table[key] = value
    return table


PRINTF_RE = re.compile(
    r"%(?:(\d+)\$)?([-+ #0']*)(\d+|\*)?(?:\.(\d+|\*))?(hh|h|ll|l|q|z|t|j|L)?([@diuoxXfFeEgGaAcCsSpn])")


def parse_printf(value):
    """Return ([(position, full symbol)], [errors]). '%%' is a literal percent sign.
    Each specifier is %[n$][flags][width][.precision][length]conversion; the symbol keeps
    everything except the 'n$' part, so '%5lld' and '%lld' are different symbols.
    Unnumbered specifiers take positions 1, 2, 3 in order."""
    found, errors, index, i = [], [], 0, 0
    while True:
        i = value.find("%", i)
        if i < 0:
            return found, errors
        if value[i + 1:i + 2] == "%":
            i += 2
            continue
        match = PRINTF_RE.match(value, i)
        if not match:
            errors.append(f"cannot parse the '%' at offset {i}: {value[i:i + 6]!r}")
            i += 1
            continue
        index += 1
        position = int(match.group(1)) if match.group(1) else index
        symbol = "%" + "".join(g or "" for g in match.groups()[1:])
        found.append((position, symbol))
        i = match.end()


def compare_specs(key, value):
    """List the differences between the key's arguments and the translation's arguments."""
    source, source_errors = parse_printf(key)
    target, target_errors = parse_printf(value)
    errors = [f"{key!r}: source {e}" for e in source_errors] + [f"{key!r}: translation {e}" for e in target_errors]
    expected = dict(source)
    seen = {}
    for position, symbol in target:
        if position not in expected:
            errors.append(f"{key!r}: translation uses argument {position} ({symbol}) that the source does not have")
        elif symbol != expected[position]:
            errors.append(f"{key!r}: argument {position} is {symbol} in the translation, {expected[position]} in the source")
        if position in seen and seen[position] != symbol:
            errors.append(f"{key!r}: argument {position} appears as both {seen[position]} and {symbol}")
        seen.setdefault(position, symbol)
    for position, symbol in expected.items():
        if position not in seen:
            errors.append(f"{key!r}: argument {position} ({symbol}) is not used by the translation")
    return errors


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=os.path.dirname(here), help="the app folder (default: next to tests/)")
    parser.add_argument("--dump", action="store_true", help="print the extracted keys and exit")
    args = parser.parse_args()
    root = args.root
    problems = []

    keys = extract(root, problems)
    if args.dump:
        for key, where in keys.items():
            print(f"{key!r}\t{where[0]}")
        return 1 if problems else 0

    table = read_strings(os.path.join(root, "zh-Hant.lproj", "Localizable.strings"), problems)
    read_strings(os.path.join(root, "en.lproj", "Localizable.strings"), problems)
    if table is not None:
        for key, where in keys.items():
            if key not in table:
                problems.append(f"missing zh-Hant translation: {key!r} ({where[0]})")
            elif not table[key].strip():
                problems.append(f"empty zh-Hant translation: {key!r}")
            else:
                for error in compare_specs(key, table[key]):
                    problems.append(f"format specifiers differ: {error} (translation {table[key]!r})")
        for key in table:
            if key not in keys:
                problems.append(f"unused key in zh-Hant table: {key!r}")

    info_path = os.path.join(root, "Info.plist")
    with open(info_path, "rb") as handle:
        info = plistlib.load(handle)
    purposes = sorted(k for k in info if k.endswith("UsageDescription"))
    if len(purposes) != 5:
        problems.append(f"Info.plist: expected 5 usage descriptions, found {len(purposes)}")
    plist_table = read_strings(os.path.join(root, "zh-Hant.lproj", "InfoPlist.strings"), problems)
    if plist_table is not None:
        for key in purposes:
            if not plist_table.get(key, "").strip():
                problems.append(f"zh-Hant InfoPlist.strings is missing {key}")
    if info.get("CFBundleDevelopmentRegion") != "en":
        problems.append("Info.plist: CFBundleDevelopmentRegion must be en")
    if sorted(info.get("CFBundleLocalizations", [])) != ["en", "zh-Hant"]:
        problems.append("Info.plist: CFBundleLocalizations must be [en, zh-Hant]")

    for problem in problems:
        print(problem)
    if problems:
        print(f"FAIL: {len(problems)} problem(s)")
        return 1
    print(f"OK: {len(keys)} keys translated, {len(purposes)} usage descriptions")
    return 0


if __name__ == "__main__":
    sys.exit(main())
