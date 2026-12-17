"""Verifies the full history behind exact commits. Not a publisher.

Every reachable commit is inspected. No historical baseline, date cut-off,
third-party or bot exception, signature exemption or automatic correction
exists. The caller chooses exact trusted commits. A pass is evidence about
commit metadata only. The expected author and committer come from the
BYLINE_IDENTITY environment variable, as "Name <email>". Without it the
verification stops.
"""

import argparse
import os
import re
import selectors
import subprocess
import sys
import time
from pathlib import Path

import message_rules

IDENTITY_VARIABLE_NAME = "BYLINE_IDENTITY"
MAXIMUM_COMMIT_SIZE = 1024 * 1024
MAXIMUM_OUTPUT_SIZE = 16 * 1024 * 1024


class VerificationError(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise VerificationError(reason)


def expected_identity(value=None):
    if value is None:
        value = os.environ.get(IDENTITY_VARIABLE_NAME, "")
    require(
        type(value) is str
        and re.fullmatch(r"[^<>\n]*[^<>\s] <[^<>\s@]+@[^<>\s@]+>", value),
        IDENTITY_VARIABLE_NAME + " must be set to the required Name <email>",
    )
    return value.encode("utf-8")


def verify_commit(commit_contents, expected_identity):
    """Verifies one raw commit object and returns its parents."""
    require(
        type(commit_contents) is bytes and len(commit_contents) <= MAXIMUM_COMMIT_SIZE,
        "commit size bound",
    )
    require(
        b"\0" not in commit_contents and b"\r" not in commit_contents,
        "ambiguous commit bytes",
    )
    require(b"\n\n" in commit_contents, "missing message boundary")
    header_block, message = commit_contents.split(b"\n\n", 1)
    headers = []
    for line in header_block.split(b"\n"):
        if line.startswith(b" "):
            require(headers and headers[-1][0] == b"gpgsig", "unqualified continuation")
            headers[-1][1].append(line[1:])
        else:
            require(b" " in line, "malformed header")
            name, value = line.split(b" ", 1)
            headers.append((name, [value]))
    header_names = [name for name, _ in headers]
    require(header_names and header_names[0] == b"tree", "tree header required first")
    require(
        header_names.count(b"tree")
        == header_names.count(b"author")
        == header_names.count(b"committer")
        == 1,
        "duplicate or missing identity/tree",
    )
    require(header_names.count(b"gpgsig") <= 1, "duplicate signature")
    require(
        all(
            name in {b"tree", b"parent", b"author", b"committer", b"gpgsig"}
            for name in header_names
        ),
        "unqualified commit header",
    )
    parents = []
    # 0: nothing read, 1: tree, 2: author, 3: committer, 4: signature
    headers_read = 0
    for name, values in headers:
        if name == b"tree":
            require(
                headers_read == 0 and re.fullmatch(rb"[0-9a-f]{40}", values[0]),
                "tree format",
            )
            headers_read = 1
        elif name == b"parent":
            require(
                headers_read == 1 and re.fullmatch(rb"[0-9a-f]{40}", values[0]),
                "parent order/format",
            )
            parents.append(values[0].decode("ascii"))
        elif name == b"author":
            require(headers_read == 1, "author header order")
            verify_identity(values[0], "author", expected_identity)
            headers_read = 2
        elif name == b"committer":
            require(headers_read == 2, "committer header order")
            verify_identity(values[0], "committer", expected_identity)
            headers_read = 3
        elif name == b"gpgsig":
            require(headers_read == 3 and len(values) >= 3, "signature structure/order")
            require(
                (values[0], values[-1])
                in {
                    (b"-----BEGIN PGP SIGNATURE-----", b"-----END PGP SIGNATURE-----"),
                    (b"-----BEGIN SSH SIGNATURE-----", b"-----END SSH SIGNATURE-----"),
                },
                "unqualified signature envelope",
            )
            # Preserving a signature is not verifying it, and never grants an
            # identity exception. Both actual identity headers were checked.
            headers_read = 4
    require(headers_read in {3, 4}, "incomplete identity headers")
    require(len(set(parents)) == len(parents), "duplicate parent")
    try:
        message_rules.verify_message(message)
    except message_rules.MessageNeedsReview as error:
        raise VerificationError(str(error)) from None
    return tuple(parents)


def verify_identity(header_value, role, expected_identity):
    match = re.fullmatch(rb"(.+>) ([0-9]{1,12}) ([+-][0-9]{4})", header_value)
    require(match is not None, role + " identity/timestamp format")
    require(
        match[1] == expected_identity,
        role + " must be " + expected_identity.decode("utf-8", "replace"),
    )
    require(
        int(match[3][1:3]) <= 23 and int(match[3][3:]) <= 59, role + " timestamp zone"
    )


def run_with_limits(command, environment, maximum_output_size, timeout=30):
    """Drains both pipes, enforcing a joint byte limit before keeping output."""
    require(
        type(maximum_output_size) is int
        and 0 < maximum_output_size <= MAXIMUM_OUTPUT_SIZE,
        "output bound",
    )
    deadline = time.monotonic() + timeout
    output = bytearray()
    bytes_read = 0
    try:
        with (
            subprocess.Popen(
                command,
                env=environment,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            ) as process,
            selectors.DefaultSelector() as selector,
        ):
            try:
                selector.register(process.stdout, selectors.EVENT_READ, True)
                selector.register(process.stderr, selectors.EVENT_READ, False)
                while selector.get_map():
                    time_left = deadline - time.monotonic()
                    require(time_left > 0, "native Git timed out")
                    for key, _ in selector.select(time_left):
                        chunk = os.read(
                            key.fd, min(65536, maximum_output_size - bytes_read + 1)
                        )
                        if not chunk:
                            selector.unregister(key.fileobj)
                            continue
                        bytes_read += len(chunk)
                        require(
                            bytes_read <= maximum_output_size,
                            "native Git output byte bound exceeded",
                        )
                        if key.data:
                            output.extend(chunk)
                time_left = deadline - time.monotonic()
                require(time_left > 0, "native Git timed out")
                require(process.wait(timeout=time_left) == 0, "native Git failed")
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
    except (subprocess.SubprocessError, OSError):
        raise VerificationError(
            "native Git unavailable, incomplete, or timed out"
        ) from None
    return bytes(output)


def run_git(repository, *arguments, maximum_output_size=MAXIMUM_OUTPUT_SIZE):
    environment = {
        name: value for name, value in os.environ.items() if not name.startswith("GIT_")
    }
    environment.update(
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_SYSTEM=os.devnull,
        GIT_CONFIG_GLOBAL=os.devnull,
        GIT_NO_REPLACE_OBJECTS="1",
        GIT_NO_LAZY_FETCH="1",
        GIT_TERMINAL_PROMPT="0",
    )
    return run_with_limits(
        ["/usr/bin/git", "--no-replace-objects", "-C", str(repository), *arguments],
        environment,
        maximum_output_size,
    )


def verify_history(repository, tips, expected_identity_value=None):
    """Verifies every commit reachable from the exact tips.

    Returns the number of commits inspected and a list of (commit, reason)
    pairs for the commits that failed.
    """
    identity = expected_identity(expected_identity_value)
    require(
        run_git(repository, "rev-parse", "--is-shallow-repository").strip() == b"false",
        "shallow history is not complete coverage",
    )
    git_directory = Path(
        run_git(repository, "rev-parse", "--path-format=absolute", "--git-common-dir")
        .decode()
        .strip()
    )
    require(
        not (git_directory / "info/grafts").exists(), "grafted history is not allowed"
    )
    require(
        not run_git(
            repository, "for-each-ref", "--format=%(refname)", "refs/replace"
        ).strip(),
        "replacement refs are not allowed",
    )
    require(
        0 < len(tips) <= 256
        and all(re.fullmatch(r"[0-9a-f]{40}", tip) for tip in tips),
        "exact commit OIDs required, not symbolic refs/options",
    )
    parents_by_commit = {}
    for tip in tips:
        require(
            run_git(repository, "cat-file", "-t", tip).strip() == b"commit",
            "tip is not a commit",
        )
        for line in run_git(
            repository, "rev-list", "--parents", tip, "--"
        ).splitlines():
            row = line.decode("ascii").split()
            require(
                row and all(re.fullmatch(r"[0-9a-f]{40}", commit) for commit in row),
                "ancestry format",
            )
            commit_id, parents = row[0], tuple(row[1:])
            if commit_id in parents_by_commit:
                require(
                    parents_by_commit[commit_id] == parents, "inconsistent ancestry"
                )
            parents_by_commit[commit_id] = parents
    require(
        parents_by_commit
        and all(
            parent in parents_by_commit
            for parents in parents_by_commit.values()
            for parent in parents
        ),
        "incomplete parent closure",
    )
    failures = []
    for commit_id, listed_parents in sorted(parents_by_commit.items()):
        try:
            commit_contents = run_git(
                repository,
                "cat-file",
                "commit",
                commit_id,
                maximum_output_size=MAXIMUM_COMMIT_SIZE,
            )
        except VerificationError as error:
            raise VerificationError(
                f"commit {commit_id}: inspection incomplete: {error}"
            ) from None
        try:
            recorded_parents = verify_commit(commit_contents, identity)
            require(recorded_parents == listed_parents, "raw parent graph differs")
        except VerificationError as error:
            failures.append((commit_id, str(error)))
    return len(parents_by_commit), failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repository", required=True)
    parser.add_argument("--tip", required=True, action="append")
    arguments = parser.parse_args()
    try:
        commit_count, failures = verify_history(arguments.repository, arguments.tip)
        print(f"Byline: checked {commit_count} commits, the full history")
        for commit_id, reason in failures:
            print(f"Byline: commit {commit_id} failed: {reason}")
        if failures:
            print(f"Byline: {len(failures)} commit(s) failed. Nothing was corrected.")
            return 1
        print("Byline: every commit passed")
        return 0
    except (VerificationError, UnicodeError, OSError) as error:
        print(f"Byline stopped: {error}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
