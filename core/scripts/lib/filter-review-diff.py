"""Filter GitHub's patch using file classifications from the local PR base tree."""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path


LOCKFILES = {
    b"package-lock.json", b"pnpm-lock.yaml", b"yarn.lock", b"Cargo.lock",
    b"poetry.lock", b"composer.lock", b"go.sum",
}
SECTION = re.compile(rb"^diff --git (.*)$", re.MULTILINE)
ESCAPE = re.compile(rb"\\([0-7]{3}|[abfnrtv\\\"])")
C_ESCAPES = dict(zip(b'abfnrtv\\"', b'\a\b\f\n\r\t\v\\"'))


def unquote(path):
    if not path.startswith(b'"') or not path.endswith(b'"'):
        return path

    def unescape(match):
        escape = match[1]
        value = int(escape, 8) if len(escape) == 3 else C_ESCAPES[escape[0]]
        return bytes([value])

    return ESCAPE.sub(unescape, path[1:-1])


def patch_paths(header, patch):
    # Extended rename and copy headers record each name on its own line. Ordinary
    # diff headers repeat the same name, potentially with unquoted internal spaces.
    metadata = patch.partition(b"\n@@")[0].partition(b"\nGIT binary patch\n")[0]
    for label in (b"rename", b"copy"):
        paths = re.search(rb"^" + label + rb" from (.*)\n" + label + rb" to (.*)$",
                          metadata, re.MULTILINE)
        if paths:
            return tuple(unquote(path) for path in paths.groups())

    middle = len(header) // 2
    if header[middle:middle + 1] == b" ":
        old, new = unquote(header[:middle]), unquote(header[middle + 1:])
        if old.startswith(b"a/") and new.startswith(b"b/") and old[2:] == new[2:]:
            return (old[2:],)
    # Preserve any section whose paths cannot be identified confidently.
    return ()


def generated_paths(workdir, base, paths):
    def warn(reason):
        print(f"warning: {reason}; retaining generated file diffs", file=sys.stderr)
        return set()

    # Discovery is allowed to fail when called outside a checkout.
    root = subprocess.run(["git", "-C", workdir, "rev-parse", "--show-toplevel"],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if root.returncode:
        return warn("no Git checkout for generated file attributes")
    if not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", base):
        return warn("no valid PR base commit for generated file attributes")
    if not paths:
        return set()

    # Populate a disposable index from the exact base commit. Reading attributes
    # from the active index/worktree would let the PR declare its own changes generated.
    git = ["git", "-C", os.fsdecode(root.stdout[:-1])]
    with tempfile.TemporaryDirectory(prefix="review-attrs-") as temp:
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(temp, "index"))
        try:
            subprocess.run(git + ["read-tree", f"{base}^{{tree}}"], env=env, check=True)
            output = subprocess.run(
                git + ["check-attr", "--cached", "-z", "--stdin", "linguist-generated"],
                input=b"\0".join(paths) + b"\0", stdout=subprocess.PIPE, env=env, check=True,
            ).stdout
        except subprocess.CalledProcessError:
            return warn(f"could not read generated file attributes from PR base {base}")

    fields = output.split(b"\0")
    return {path for path, attr, value in zip(fields[::3], fields[1::3], fields[2::3])
            if attr == b"linguist-generated" and value in (b"set", b"true")}


def display_path(path):
    path = path.decode("utf-8", errors="backslashreplace")
    return path if path.isprintable() else repr(path)


def write_diff(diff, workdir, base):
    sections = list(SECTION.finditer(diff))
    starts = [section.start() for section in sections] + [len(diff)]
    patches = zip(sections, starts[1:])
    entries = [(section.start(), end, patch_paths(section[1], diff[section.end():end]))
               for section, end in patches]
    generated = generated_paths(workdir, base, {path for _, _, paths in entries for path in paths})

    output = sys.stdout.buffer
    output.write(diff[:starts[0]])
    for start, end, paths in entries:
        basenames = [path.rsplit(b"/", 1)[-1] for path in paths]
        if basenames and all(name in LOCKFILES for name in basenames):
            continue
        patch = diff[start:end]
        if paths and b".gitattributes" not in basenames and all(path in generated for path in paths):
            # Only count hunk lines. The ---/+++ file headers are before the first hunk.
            hunks = patch.partition(b"\n@@")[2]
            added = hunks.count(b"\n+")
            removed = hunks.count(b"\n-")
            names = " -> ".join(map(display_path, paths))
            output.write(f"skipped (generated): {names}, +{added} lines, -{removed} lines\n".encode())
        else:
            output.write(patch)


if __name__ == "__main__":
    write_diff(Path(sys.argv[1]).read_bytes(), sys.argv[2], sys.argv[3])
