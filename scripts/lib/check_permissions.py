#!/usr/bin/env python3
"""Check that a caller workflow grants what the reusable workflow it calls needs.

    check_permissions.py CALLER.yml REUSABLE.yml

GitHub fails a run at startup when a called workflow asks for more token
permission than its calling job grants. A caller job grants its own
`permissions` when set, else the caller's workflow-level ones. The called
workflow asks for its workflow-level `permissions` and, for each job, that
job's own (a job without any inherits the workflow level). Levels order
write > read > none; a scope missing from an explicit map is none;
`read-all` and `write-all` cover every scope; `{}` is none.

Every job of CALLER whose `uses:` names REUSABLE's file is checked. Exit 0
when all are covered, 1 on a shortfall (each printed), 2 on bad input: no
caller job found, unreadable YAML, or PyYAML missing. It never skips.
"""
import sys

try:
    import yaml
except ImportError:
    sys.exit("check_permissions: PyYAML is required (pip install pyyaml); refusing to skip the check")

SCOPES = (
    "actions", "attestations", "checks", "contents", "deployments", "discussions",
    "id-token", "issues", "models", "packages", "pages", "pull-requests",
    "repository-projects", "security-events", "statuses",
)
LEVEL = {"none": 0, "read": 1, "write": 2}


def levels(perms):
    """Map every scope to 0/1/2. None means 'not set', handled by callers."""
    if perms == "read-all":
        return {s: 1 for s in SCOPES}
    if perms == "write-all":
        return {s: 2 for s in SCOPES}
    if not isinstance(perms, dict):
        sys.exit(f"check_permissions: unsupported permissions value: {perms!r}")
    out = {s: 0 for s in SCOPES}
    for scope, level in perms.items():
        if scope not in SCOPES:
            sys.exit(f"check_permissions: unknown permission scope: {scope!r}")
        if level not in LEVEL:
            sys.exit(f"check_permissions: unknown level {level!r} for {scope!r}")
        out[scope] = LEVEL[level]
    return out


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f)
    except (OSError, yaml.YAMLError) as e:
        sys.exit(f"check_permissions: cannot read {path}: {e}")
    if not isinstance(doc, dict) or not isinstance(doc.get("jobs"), dict):
        sys.exit(f"check_permissions: {path} has no jobs")
    return doc


def requests(called):
    """(where, levels) for the workflow level and each job of the called file."""
    top = called.get("permissions")
    found = []
    if top is not None:
        found.append(("workflow", levels(top)))
    for name, job in called["jobs"].items():
        perms = job.get("permissions", top) if isinstance(job, dict) else top
        if perms is not None and "permissions" in (job or {}):
            found.append((f"job {name}", levels(perms)))
    return found


def main(argv):
    if len(argv) != 3:
        sys.exit("usage: check_permissions.py CALLER.yml REUSABLE.yml")
    caller_path, reusable_path = argv[1], argv[2]
    caller, called = load(caller_path), load(reusable_path)
    target = reusable_path.rsplit("/", 1)[-1]
    asked = requests(called)
    bad = checked = 0
    for name, job in caller["jobs"].items():
        uses = str(job.get("uses", "")) if isinstance(job, dict) else ""
        if uses.split("@")[0].rsplit("/", 1)[-1] != target:
            continue
        checked += 1
        grant_raw = job.get("permissions", caller.get("permissions"))
        grant = levels(grant_raw) if grant_raw is not None else {s: 0 for s in SCOPES}
        for where, want in asked:
            for scope in SCOPES:
                if want[scope] > grant[scope]:
                    bad += 1
                    need = [k for k, v in LEVEL.items() if v == want[scope]][0]
                    have = [k for k, v in LEVEL.items() if v == grant[scope]][0]
                    print(f"{caller_path}: job {name} grants {scope}: {have}, "
                          f"but {target} ({where}) needs {scope}: {need}")
    if checked == 0:
        sys.exit(f"check_permissions: no job in {caller_path} calls {target}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
