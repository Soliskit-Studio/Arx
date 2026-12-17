"""Commit message rules. No Git invocation, network or credentials.

The rules look for the shape of a credit line, never for a product or a
person's name. A refused message needs review; it is not declared
malicious, and nothing is corrected automatically.
"""

import re

ALLOWED_FIELD_NAMES = frozenset({"why", "how", "tags"})
MAXIMUM_NESTING_DEPTH = 20

# A Git trailer key: one token of letters, digits, "-" or "_", then ":" and a
# space or the end of the line. "og:image" and "two things: a" are prose.
TRAILER_FIELD = re.compile(r"([a-z0-9][a-z0-9_-]{0,80})\s*:(?:\s|$)")
KEY_ASSIGNMENT = re.compile(r"[a-z][a-z0-9_-]{0,80}\s*=")
# A co-author label in any spelling, anywhere on the line.
CO_AUTHOR_LABEL = re.compile(r"(?<![a-z0-9])co[ -]?author(?:ed)?[ -]?by(?![a-z0-9])")
# A hyphenated "-by" label followed by ":", anywhere on the line.
HYPHENATED_BY_LABEL = re.compile(r"(?<![a-z0-9-])[a-z]+(?:-[a-z]+)*-by\s*:")
# A spaced "... by" label at the start of the line, followed by ":".
SPACED_BY_LABEL = re.compile(r"[a-z]+(?: [a-z]+){0,3} by\s*:")
# A tool footer, such as "Generated with ..." or "Made by ...", at the start
# of a line after any punctuation, quoting or symbols.
TOOL_FOOTER = re.compile(
    r"[^a-z0-9]*(?:generated|made|created|written|built|produced|assisted|authored)"
    r"[ -](?:with|by|using)(?![a-z0-9])"
)
EMAIL_ADDRESS = re.compile(r"[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+")
NO_REPLY_MAILBOXES = frozenset({"noreply", "no-reply"})


class MessageNeedsReview(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise MessageNeedsReview(reason)


def _line_without_allowed_fields(line):
    for _ in range(MAXIMUM_NESTING_DEPTH):
        match = re.match(r"([a-z][a-z0-9 _-]{0,80})\s*:\s*(.*)$", line)
        if not match or match[1].strip() not in ALLOWED_FIELD_NAMES:
            return line
        line = match[2].strip()
    raise MessageNeedsReview("excessive nested fields")


def _contains_no_reply_address(line):
    for address in EMAIL_ADDRESS.findall(line):
        address_parts = re.split(r"[.@+]", address)
        if NO_REPLY_MAILBOXES.intersection(address_parts):
            return True
    return False


def verify_message(message):
    require(
        message.strip() and b"\0" not in message and b"\r" not in message,
        "empty or ambiguous message",
    )
    try:
        text = message.decode("utf-8", "strict")
    except UnicodeError as error:
        raise MessageNeedsReview("unqualified message encoding") from error
    for original_line in text.splitlines():
        line = _line_without_allowed_fields(original_line.strip().casefold())
        require(
            not (
                CO_AUTHOR_LABEL.search(line)
                or HYPHENATED_BY_LABEL.search(line)
                or SPACED_BY_LABEL.match(line)
            ),
            "credit marker requires review",
        )
        require(not TOOL_FOOTER.match(line), "tool credit footer requires review")
        require(
            not _contains_no_reply_address(line), "no-reply address requires review"
        )
        require(
            not (TRAILER_FIELD.match(line) or KEY_ASSIGNMENT.match(line)),
            "unrecognized message field requires review",
        )
