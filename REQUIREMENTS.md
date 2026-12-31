# Arx requirements

## Reminder access

The native app shows Reminders lists with their source labels and writability. The app requests Reminders only. It does not manage lists, install a service or prevent sleep. Tags, subtasks, attachments, assignments and Smart Lists are outside the supported interface. Email and file/URL-opening alarm actions are excluded.

Apple grants full Reminders access. Arx's server enforces the selected-list and action grants. The browser supports reading, creating, editing, moving, completing, reopening and deleting reminders. Each client starts with no grants. Changing a paired client's grants requires revocation and a new pairing. Read-only provider lists remain read-only even with a change grant. Moves need both lists granted and writable. Deletion needs its own grant and exact-title confirmation. For an untitled reminder, type `DELETE` instead.

## Reads and sections

Reads show up to 100 reminders per page, with Previous/Next controls and no total list-size cap. EventKit fetches the selected list natively because it has no paged API; Arx retains identifiers and converts only one page to response snapshots. At most four reads run concurrently, one per client. Every page rechecks the session, grant and current list membership. External changes can shift pages; Refresh restarts from the beginning.

Section names are read only. Each reminder in a page read carries its Reminders section name, or Unknown when Arx cannot confirm the section. Every paired client that already has read access to a list receives that list's section names. Arx never writes sections and never reports a section it could not verify as an absent one. The browser shows the section beside each reminder and can group or filter the page by section. Each reply must answer its own request. Lists with more than about 200 incomplete reminders read Unknown (Arx skips above 200 by its own count of incomplete reminders, and the helper enforces the same count, so the two cannot diverge; completed reminders are still listed and can be reopened, but their sections read Unknown). Names are read fresh for each page, one helper run at a time, and nothing is cached, so moves made in Reminders show on the next read. A read that cannot start within 10 seconds is dropped and its page shows Unknown, so the section part of a page takes at most about 45 seconds (10 seconds for its turn plus one helper run of up to 35 seconds), typically a few seconds; the reminder fetch before it is extra. A client that disconnects while waiting keeps its place until that 10 second limit. Arx sets no request timeout of its own, and limits of any HTTPS proxy in front of it are not checked here.

## Connection and sessions

The listener binds to `127.0.0.1`. Pairing authenticates clients.

Pairing secrets are single-use and expire after two minutes. Copy pairing secret marks the copied secret as concealed so clipboard history apps skip it, and Arx clears it from the clipboard when the secret is hidden, used or expires, unless something else was copied since. Cookies are Secure, HttpOnly and SameSite=Strict. Sessions expire after 24 hours or 30 idle minutes; status checks do not extend the idle limit.

## Writes and conflicts

Before saving, Arx compares the client's displayed original values with a fresh store snapshot. A detected mismatch requires refresh and review. EventKit has no atomic compare-and-swap for these saves: iCloud or another app can still change an item after comparison.

Missing/stale identifiers fail closed. The app never reconnects an old grant or pending edit by a matching name. Unchanged unsupported recurrence/alarm state is preserved rather than silently simplified. Unsupported edits fail with an error.

Mutation operation IDs limit duplicate application within a session. A session can retain up to 500 recorded or uncertain operation IDs. The bridge refuses new operations once that limit is reached; pair again to start a new session.

When the browser cannot confirm whether a new or edited reminder was saved, the editor stays open with the typed text and Save turned off. Check Reminders, then open a new editor to save again. Cancelling the editor or losing access still discards the text.

## Stop and revoke

- **Revoke** removes one client's grant/session. Revocation blocks new requests, not copies already seen or changes already saved.
- **Stop all sharing** immediately clears all grants/sessions and begins listener shutdown. Start stays disabled as **Stopping listener** until teardown finishes. The next start uses the same loopback port without restoring old clients. A second active listener must still be refused. Restart clears all grants and sessions.
