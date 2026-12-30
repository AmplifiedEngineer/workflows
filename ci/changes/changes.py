"""Print false when a pull request needs no build, else true. Logs go to stderr."""

import fnmatch
import json
import os
import posixpath
import subprocess
import sys
from urllib.parse import quote

CARGO_FILES = ("Cargo.toml", "Cargo.lock")


def log(message):
    print(message, file=sys.stderr, flush=True)


def gh_api(*args):
    return subprocess.run(["gh", "api", *args], check=True, stdout=subprocess.PIPE).stdout.decode()


def changed_files():
    repo, number = os.environ["REPO"], os.environ["PR"]
    out = gh_api("--paginate", f"repos/{repo}/pulls/{number}/files",
                 "--jq", ".[] | {status, filename, previous_filename}")
    return [json.loads(line) for line in out.splitlines()]


def is_ignored(path, patterns):
    return any(fnmatch.fnmatchcase(path, pattern) for pattern in patterns)


def merge_base():
    repo = os.environ["REPO"]
    span = f"{os.environ['BASE_SHA']}...{os.environ['HEAD_SHA']}"
    return gh_api(f"repos/{repo}/compare/{span}", "--jq", ".merge_base_commit.sha").strip()


def read_toml(path, ref):
    # Imported here so that a runner without tomllib can still skip a docs-only pull request.
    import tomllib

    return tomllib.loads(gh_api("-H", "Accept: application/vnd.github.raw+json",
                                f"repos/{os.environ['REPO']}/contents/{quote(path)}?ref={ref}"))


def mask_version(table):
    # Only a literal version is masked, so adding, removing or inheriting one still counts.
    if isinstance(table, dict) and isinstance(table.get("version"), str):
        table["version"] = ""


def without_own_versions(path, document):
    if posixpath.basename(path) == "Cargo.toml":
        mask_version(document.get("package"))
        workspace = document.get("workspace")
        if isinstance(workspace, dict):
            mask_version(workspace.get("package"))
    else:
        for package in document.get("package", []):
            if "source" not in package:
                mask_version(package)
    # Compared as JSON text because Python treats true, 1 and 1.0 as equal.
    return json.dumps(document, sort_keys=True, default=repr)


def only_version_changed(path, base_ref, head_ref):
    before, after = (without_own_versions(path, read_toml(path, ref)) for ref in (base_ref, head_ref))
    return before == after


def build_needed():
    patterns = [line for line in os.environ["IGNORE"].splitlines() if line.strip()]
    log("Listing the changed files")
    files = changed_files()
    if not files:
        log("The file list is empty")
        return True

    cargo = []
    for file in files:
        names = [name for name in (file["filename"], file.get("previous_filename")) if name]
        if all(is_ignored(name, patterns) for name in names):
            continue
        if file["status"] != "modified" or posixpath.basename(file["filename"]) not in CARGO_FILES:
            log(f"Needs a build: {file['filename']} ({file['status']})")
            return True
        cargo.append(file["filename"])

    if not cargo:
        return False
    log("Finding the merge base")
    base_ref, head_ref = merge_base(), os.environ["HEAD_SHA"]
    for path in cargo:
        log(f"Comparing {path}")
        if not only_version_changed(path, base_ref, head_ref):
            log(f"Needs a build: {path} changes more than the version")
            return True
    return False


if __name__ == "__main__":
    print("true" if build_needed() else "false")
