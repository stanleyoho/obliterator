import json
import os
import sys
from pathlib import Path

HARD = ("font-size", "page-overflow")
SOFT = ("covered", "misaligned")
VIEWPORTS = ["950x580", "1160x760", "1440x900"]


def screen_key(result):
    return tuple(result[name] for name in ("route", "locale", "viewport"))


def issue_key(issue):
    return issue["rule"], issue["selector"]


def index(report):
    if not isinstance(report["head_sha"], str) or not isinstance(report["results"], list):
        raise ValueError("invalid report")
    indexed = {}
    for result in report["results"]:
        key = screen_key(result)
        if not all(isinstance(value, str) for value in (*key, result["actual"])):
            raise ValueError("invalid screen")
        if key in indexed:
            raise ValueError("duplicate screen")
        indexed[key] = result
        for field, rules in (("violations", HARD), ("candidates", SOFT)):
            issues = result[field]
            if not isinstance(issues, list):
                raise ValueError("invalid issues")
            for issue in issues:
                if not all(isinstance(issue[name], str) for name in ("rule", "selector")) or issue["rule"] not in rules:
                    raise ValueError("invalid issue")
            if key[0] == "line" and issues:
                raise ValueError("invalid line issues")
        if key[0] == "line":
            for rule in HARD + SOFT:
                count = result["counts"][rule]
                if type(count) is not int or count < 0:
                    raise ValueError("invalid count")
    return indexed


def paths(out, baseline):
    out.mkdir(parents=True, exist_ok=True)
    if baseline.name == "ui-check.json" and baseline.parent.exists() and os.path.samefile(out, baseline.parent):
        raise ValueError("基準不得是輸出檔")
    if baseline.is_symlink() and not baseline.exists() or baseline.exists() and not baseline.is_file():
        raise ValueError(f"invalid baseline: {baseline}")


def compare(report, out, baseline, expected=None):
    paths(out, baseline)
    current = index(report)
    exists = baseline.exists()
    if exists:
        try:
            previous = json.loads(baseline.read_text())
            old = index(previous)
        except (ValueError, KeyError, TypeError, OSError, AttributeError) as error:
            raise ValueError(f"{baseline}: {error}") from error
        if expected is not None and expected != previous["head_sha"]:
            raise ValueError(f"基準過期 {expected} {previous['head_sha']}")
        if old.keys() != current.keys():
            raise ValueError(f"基準畫面不同 {old.keys() ^ current.keys()}")
        for key, result in current.items():
            if result["actual"] != old[key]["actual"]:
                raise ValueError(f"基準環境不同 {key} {old[key]['actual']} {result['actual']}")
    else:
        previous, old = report, current
    violations = candidates = 0
    for key, result in current.items():
        if key[0] == "line":
            for rule in HARD:
                increase = max(0, result["counts"][rule] - old[key]["counts"][rule])
                violations += increase
                if increase:
                    print(rule, *key, increase)
            continue
        for field in ("violations", "candidates"):
            prior = {issue_key(issue) for issue in old[key][field]}
            for issue in result[field]:
                issue["new"] = issue_key(issue) not in prior
                if issue["new"]:
                    if field == "violations":
                        violations += 1
                        print(issue["rule"], *key, issue["selector"], issue["value"])
                    else:
                        candidates += 1
    report.update(base_sha=previous["head_sha"], new_violations=violations, new_candidates=candidates)
    payload = json.dumps(report, indent=2, ensure_ascii=False) + "\n"
    if not exists:
        baseline.parent.mkdir(parents=True, exist_ok=True)
        with baseline.open("x") as stream:
            stream.write(payload)
        print("建立基準", baseline)
    (out / "ui-check.json").write_text(payload)
    return int(violations > 0)


def main():
    out = Path(os.environ["UI_CHECK_OUT"])
    baseline = Path(os.environ["UI_CHECK_BASELINE"])
    if sys.argv[1] == "paths":
        paths(out, baseline)
        return 0
    report = {"head_sha": os.environ["UI_CHECK_HEAD_SHA"], "viewports": VIEWPORTS,
              "results": [json.loads(Path(name).read_text()) for name in sys.argv[1:]]}
    return compare(report, out, baseline, os.environ.get("UI_CHECK_BASE_SHA"))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, KeyError, TypeError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
