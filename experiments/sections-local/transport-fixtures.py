"""Transport checks against the Foundation-only worker fixture, never native app."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time

binary = sys.argv[1]
assert binary.endswith("/local-worker-fixture")
count = [0]

# The worker now emits fixed stage markers as raw lines before the result JSON.
# A marker proves only that execution REACHED that point.
INPUT_BEFORE = b"stage=input.read.before\n"
INPUT_AFTER = b"stage=input.read.after\n"
ENCODE_BEFORE = b"stage=reply.encode.before\n"
ENCODE_AFTER = b"stage=reply.encode.after\n"

MAX_STDOUT = 2048
EXIT_ALARM = 124
ALARM_MIN_SECONDS = 8
ALARM_MAX_SECONDS = 14

# The invoked path must be a literal, so the fixture under test is linked
# into a fixed directory outside the checkout and run from there.
FIXTURE_DIR = os.path.join(tempfile.gettempdir(), "arx-transport-fixture")
os.makedirs(FIXTURE_DIR, exist_ok=True)
link = os.path.join(FIXTURE_DIR, "local-worker-fixture")
if os.path.lexists(link):
    os.unlink(link)
os.symlink(os.path.abspath(binary), link)


def check(data: bytes, code: int) -> subprocess.CompletedProcess[bytes]:
    result = subprocess.run(
        ["./local-worker-fixture"],
        cwd=FIXTURE_DIR,
        input=data,
        capture_output=True,
        timeout=15,
        check=False,
    )
    assert result.returncode == code, (result.returncode, code, result.stderr)
    assert len(result.stdout) <= MAX_STDOUT
    assert not result.stderr
    count[0] += 1
    return result


# Malformed or refused input dies after only the input.read.before marker.
for data in [b"", b"{", b"[]", b"x" * 4097, b'{"action":"wrong"}']:
    result = check(data, 64)
    assert result.stdout == INPUT_BEFORE, result.stdout
scope = {
    "action": "read",
    "scratchConfirmed": "yes",
    "sourceID": "fixture-source",
    "listID": "fixture-list",
    "reminderID": "fixture-item",
    "expectedSection": "Fixture section",
}
for key in scope:
    bad: object
    for bad in [None, "", [], 42, "x" * 257]:
        result = check(json.dumps({**scope, key: bad}).encode(), 64)
        assert result.stdout == INPUT_BEFORE, result.stdout
# A complete run of the fixture emits the reached markers then the result JSON.
expected_prefix = INPUT_BEFORE + INPUT_AFTER + ENCODE_BEFORE + ENCODE_AFTER
fixture_reply = b'{"reason":"fixture_no_provider","state":"unknown"}'
# The removed action is refused even with valid list identity and nonce fields.
nonce = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
labels = {**scope, "action": "labels", "requestNonce": nonce}
result = check(json.dumps(labels).encode(), 64)
assert result.stdout == INPUT_BEFORE, result.stdout
sections = {
    "action": "sections",
    "sourceID": scope["sourceID"],
    "listID": scope["listID"],
}
for key in ("sourceID", "listID"):
    missing_identity = {k: v for k, v in sections.items() if k != key}
    assert check(json.dumps(missing_identity).encode(), 64).stdout == INPUT_BEFORE
result = check(json.dumps(sections).encode(), 69)
assert result.stdout == expected_prefix + fixture_reply, result.stdout
result = check(json.dumps(scope).encode(), 69)
assert result.stdout == expected_prefix + fixture_reply, result.stdout
assert json.loads(result.stdout[len(expected_prefix) :]) == {
    "state": "unknown",
    "reason": "fixture_no_provider",
}
locate = {
    key: value
    for key, value in scope.items()
    if key not in ["reminderID", "expectedSection"]
}
locate["action"] = "locate"
result = check(json.dumps(locate).encode(), 69)
assert result.stdout.startswith(expected_prefix), result.stdout
# Optional on the wire for fixture compatibility; production parent requires it.
for action in ["sections", "locate", "read"]:
    request = {**scope, "action": action, "requestNonce": nonce}
    result = check(json.dumps(request).encode(), 69)
    reply = json.loads(result.stdout[len(expected_prefix) :])
    assert reply["requestNonce"] == nonce
for invalid in [42, "", "not-a-uuid", nonce.lower()]:
    result = check(json.dumps({**scope, "requestNonce": invalid}).encode(), 64)
    assert result.stdout == INPUT_BEFORE
started = time.monotonic()
process = subprocess.Popen(
    ["./local-worker-fixture"],
    cwd=FIXTURE_DIR,
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
)
try:
    process.wait(timeout=15)
    elapsed = time.monotonic() - started
    assert process.returncode == EXIT_ALARM
    assert ALARM_MIN_SECONDS <= elapsed <= ALARM_MAX_SECONDS
    # The child dies at its own alarm after emitting only the first marker.
    assert process.stdout is not None
    assert process.stdout.read() == INPUT_BEFORE
    assert process.stderr is not None
    assert process.stderr.read() == b""
    count[0] += 1
finally:
    if process.poll() is None:
        process.kill()
        process.wait()
    assert process.stdin is not None
    process.stdin.close()
print(f"Local worker fixture transport checks: {count[0]} PASS")
