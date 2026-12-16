"""Commit message credit rules. No Git invocation, network or credentials.

The rules look for the shape of a credit line, never for a product or a
person's name. A refused message STOPS FOR REVIEW; it is not declared
malicious, and nothing is corrected automatically.
"""

import re

ORDINARY = frozenset({"why", "how", "tags"})
MAX_NESTING = 20

# A Git trailer key: one token of letters, digits, "-" or "_", then ":" and a
# space or the end of the line. "og:image" and "two things: a" are prose.
FIELD = re.compile(r"([a-z0-9][a-z0-9_-]{0,80})\s*:(?:\s|$)")
ASSIGNMENT = re.compile(r"[a-z][a-z0-9_-]{0,80}\s*=")
# A co-author label in any spelling, anywhere on the line.
CO_AUTHOR = re.compile(r"(?<![a-z0-9])co[ -]?author(?:ed)?[ -]?by(?![a-z0-9])")
# A hyphenated "-by" label followed by ":", anywhere on the line.
BY_LABEL = re.compile(r"(?<![a-z0-9-])[a-z]+(?:-[a-z]+)*-by\s*:")
# A spaced "... by" label at the start of the line, followed by ":".
SPACED_BY_LABEL = re.compile(r"[a-z]+(?: [a-z]+){0,3} by\s*:")
# A tool footer, such as "Generated with ..." or "Made by ...", at the start
# of a line after any punctuation, quoting or symbols.
FOOTER = re.compile(
    r"[^a-z0-9]*(?:generated|made|created|written|built|produced|assisted|authored)"
    r"[ -](?:with|by|using)(?![a-z0-9])"
)
EMAIL = re.compile(r"[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+")
NO_REPLY = frozenset({"noreply", "no-reply"})


class StopForReview(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise StopForReview(reason)


def _unwrap(line):
    for _ in range(MAX_NESTING):
        match = re.match(r"([a-z][a-z0-9 _-]{0,80})\s*:\s*(.*)$", line)
        if not match or match[1].strip() not in ORDINARY:
            return line
        line = match[2].strip()
    raise StopForReview("excessive nested fields")


def _no_reply_address(line):
    for address in EMAIL.findall(line):
        parts = re.split(r"[.@+]", address)
        if NO_REPLY.intersection(parts):
            return True
    return False


def full_message(message):
    require(
        message.strip() and b"\0" not in message and b"\r" not in message,
        "empty or ambiguous message",
    )
    try:
        text = message.decode("utf-8", "strict")
    except UnicodeError as error:
        raise StopForReview("unqualified message encoding") from error
    for original in text.splitlines():
        line = _unwrap(original.strip().casefold())
        require(
            not (
                CO_AUTHOR.search(line)
                or BY_LABEL.search(line)
                or SPACED_BY_LABEL.match(line)
            ),
            "credit marker requires review",
        )
        require(not FOOTER.match(line), "tool credit footer requires review")
        require(not _no_reply_address(line), "no-reply address requires review")
        require(
            not (FIELD.match(line) or ASSIGNMENT.match(line)),
            "unrecognized message field requires review",
        )
