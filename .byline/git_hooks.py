"""Entry point for local Git hooks. Not an installer or a publication grant."""

import argparse
import re
import sys
from pathlib import Path

import commit_history
import message_rules

MAXIMUM_REF_UPDATES_SIZE = 256 * 1024


def verify_message_file(path):
    with Path(path).open("rb") as source:
        message = source.read(commit_history.MAXIMUM_COMMIT_SIZE + 1)
    commit_history.require(
        len(message) <= commit_history.MAXIMUM_COMMIT_SIZE, "message size bound"
    )
    message_rules.verify_message(message)
    print(
        "Byline: the message passed. Its author, committer and parents "
        "are not checked yet."
    )


def verify_pushed_commits(repository, ref_updates):
    data = ref_updates.read(MAXIMUM_REF_UPDATES_SIZE + 1)
    commit_history.require(
        len(data) <= MAXIMUM_REF_UPDATES_SIZE, "pre-push input byte bound"
    )
    tips = []
    for line in data.splitlines():
        fields = line.split()
        commit_history.require(len(fields) == 4, "malformed pre-push ref record")
        local_ref, local_commit, remote_ref, remote_commit = fields
        commit_history.require(
            re.fullmatch(rb"[0-9a-f]{40}", local_commit)
            and re.fullmatch(rb"[0-9a-f]{40}", remote_commit),
            "pre-push exact SHA-1 objects required",
        )
        if local_commit == b"0" * 40:
            continue  # No new object. This is NOT permission to delete a ref.
        tip = local_commit.decode("ascii")
        commit_history.require(
            commit_history.run_git(repository, "cat-file", "-t", tip).strip()
            == b"commit",
            f"{local_ref!r} -> {remote_ref!r} {tip}: non-commit target unsupported; tagger policy unqualified",
        )
        tips.append(tip)
    if not tips:
        print("Byline: no new commits to check. This does not allow deleting a ref.")
        return 0
    commit_count, failures = commit_history.verify_history(repository, tips)
    print(f"Byline: checked {commit_count} commits behind every pushed tip")
    for commit_id, reason in failures:
        print(f"Byline: commit {commit_id} failed: {reason}")
    commit_history.require(
        not failures, "pre-push metadata rejected; no correction applied"
    )
    print("Byline: every pushed commit passed")
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("hook", choices=["commit-msg", "pre-push"])
    parser.add_argument("message_path", nargs="?")
    parser.add_argument("--repository", default=".")
    arguments = parser.parse_args()
    try:
        if arguments.hook == "commit-msg":
            commit_history.require(
                arguments.message_path is not None, "message file required"
            )
            verify_message_file(arguments.message_path)
            return 0
        return verify_pushed_commits(arguments.repository, sys.stdin.buffer)
    except (
        commit_history.VerificationError,
        message_rules.MessageNeedsReview,
        OSError,
        UnicodeError,
    ) as error:
        print(f"Byline hook stopped: {error}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
