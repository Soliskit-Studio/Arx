"""Proposed hosted compile receipt checks. Never launches app or helper."""
from __future__ import annotations

import contextlib
import json
import os
import re
import sys
from pathlib import Path

MAX_HEADER_BYTES = 4096
MAX_REF_BYTES = 4096
MAX_PACKED_REFS_BYTES = 1024 * 1024
EXPECTED_HEADER_COUNT = 2
MAX_REVISION_LENGTH = 40
MANIFEST_LENGTH = 64
REVISION_PATTERN = r"[a-f0-9]{40}"



def read_ref_text(path: Path, limit: int) -> str:
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        with os.fdopen(descriptor, "rb") as stream:
            descriptor = None
            data = stream.read(limit + 1)
    finally:
        if descriptor is not None:
            os.close(descriptor)
    if len(data) > limit:
        raise ValueError("ref file exceeds bound")
    return data.decode("ascii")


def resolve_ref(git_dir: Path, ref: str) -> str:
    loose = git_dir / ref
    if loose.is_file() and not loose.is_symlink():
        text = read_ref_text(loose, MAX_REF_BYTES).strip()
        if not re.fullmatch(REVISION_PATTERN, text):
            raise ValueError("unsupported loose ref content")
        return text
    packed = git_dir / "packed-refs"
    if packed.is_file() and not packed.is_symlink():
        for line in read_ref_text(packed, MAX_PACKED_REFS_BYTES).splitlines():
            if line.startswith(("#", "^")):
                continue
            revision, _, name = line.partition(" ")
            if name.strip() == ref and re.fullmatch(
                    REVISION_PATTERN, revision):
                return revision
    raise ValueError("HEAD ref not resolvable")


def head_revision() -> str:
    # The runner can stall a fresh process for seconds right after a build,
    # so HEAD is resolved from the metadata files instead of spawning git.
    # Anything unexpected fails closed, exactly like a git error did.
    git_dir = Path(".git")
    if not git_dir.is_dir() or git_dir.is_symlink():
        raise ValueError("git metadata directory not usable")
    head = read_ref_text(git_dir / "HEAD", MAX_REF_BYTES).strip()
    if re.fullmatch(REVISION_PATTERN, head):
        return head
    if not head.startswith("ref: "):
        raise ValueError("unsupported HEAD content")
    ref = head[len("ref: "):].strip()
    if not re.fullmatch(r"refs/[A-Za-z0-9/_-]+", ref):
        raise ValueError("unsupported HEAD ref name")
    return resolve_ref(git_dir, ref)


def emit_observation(label: str, record: dict[str, object]) -> None:
    # New diagnostic output cannot replace the original verification result.
    with contextlib.suppress(OSError):
        print(label + json.dumps(record, sort_keys=True), flush=True)


mode, derived = sys.argv[1:]
if mode not in ("attributed", "ordinary"):
    raise ValueError("unknown qualification mode")
headers = list(Path(derived).glob("**/ArxSectionsBuildStamp.h"))
emit_observation("Sections stamp header scan: ", {"mode": mode, "count": len(headers)})
if len(headers) != EXPECTED_HEADER_COUNT:
    raise ValueError("expected exactly app and helper generated headers")
expected_revision = head_revision()
observed: list[tuple[str, str, str]] = []
for header in headers:
    if header.stat().st_size > MAX_HEADER_BYTES:
        raise ValueError("stamp header exceeds bound")
    text = header.read_text()
    revision = re.search(
        r'^#define ARX_SECTIONS_SOURCE_REVISION @"([a-f0-9]*)"$',
        text,
        re.MULTILINE,
    )
    manifest = re.search(
        r'^#define ARX_SECTIONS_SOURCE_MANIFEST @"([a-f0-9]*)"$',
        text,
        re.MULTILINE,
    )
    required = re.search(
        r"^#define ARX_SECTIONS_REQUIRES_ATTRIBUTION ([01])$",
        text,
        re.MULTILINE,
    )
    # Only bounded hex/bit fields, never the header body or path.
    receipt = {"slot": len(observed) + 1,
               "target": {"Arx.build": "app", "ArxSectionsWorker.build": "helper"}.get(
                   header.parent.parent.name, "other"),
               "expected_revision": expected_revision if re.fullmatch(
                   r"[a-f0-9]{40}", expected_revision) else "invalid",
               "revision": revision[1]
               if revision and len(revision[1]) <= MAX_REVISION_LENGTH
               else None,
               "revision_length": len(revision[1]) if revision else None,
               "manifest": manifest[1]
               if manifest and len(manifest[1]) <= MANIFEST_LENGTH
               else None,
               "manifest_length": len(manifest[1]) if manifest else None,
               "required": required[1] if required else None}
    emit_observation("Sections stamp header observation: ", receipt)
    if not all((revision, manifest, required)):
        raise ValueError("missing generated stamp field")
    # The all() check above proves all three matched.
    assert revision is not None
    assert manifest is not None
    assert required is not None
    values = (revision[1], manifest[1], required[1])
    if mode == "attributed":
        if (
            values[0] != expected_revision
            or len(values[1]) != MANIFEST_LENGTH
            or values[2] != "1"
        ):
            raise ValueError("attributed build did not produce expected source stamp")
    elif values != ("", "", "0"):
        raise ValueError("ordinary build unexpectedly requires attribution")
    observed.append(values)
if observed[0] != observed[1]:
    raise ValueError("app and helper compiled-source headers differ")
print("Generated-header compile receipt:", mode, "two matching headers", observed[0])
print("No app/helper execution or native membership assertion")
