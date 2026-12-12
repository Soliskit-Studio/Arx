"use strict";
import {
  RequestFailure,
  csrf,
  el,
  formEl,
  inputEl,
  isRecord,
  setCsrf,
  setEditing,
  setEditorDirty,
  setEditorText,
  setGroupSections,
  setListID,
  setLists,
  setNextPage,
  setPreviousPage,
  setRights,
  setRows,
  setSectionFilter,
  setSections,
  uncertainWrites,
  validSession,
} from "./app-state.js";
export function setStatus(/** @type {string} */ value) {
  const warnings = uncertainWrites
    .map(
      (failure) =>
        `At ${failure.at} a ${failure.action} did not confirm: ${failure.message}`,
    )
    .join(" ");
  el("status").textContent = warnings
    ? `${value} Unresolved writes: ${warnings} Check Reminders before repeating them.`
    : value;
}
export function clear() {
  setNextPage(null);
  setPreviousPage(null);
  el("pages").hidden = true;
  setCsrf("");
  setRights(null);
  setLists([]);
  setRows([]);
  setSections({});
  setSectionFilter({ kind: "all" });
  setGroupSections(false);
  setListID("");
  setEditing(null);
  setEditorText({});
  setEditorDirty(false);
  el("workspace").hidden = true;
  el("editor").hidden = true;
  formEl("edit-form").reset();
  el("list-title").textContent = "Choose a list";
  el("advanced-warning").textContent = "";
  el("pairing").hidden = false;
  inputEl("secret").value = "";
  el("lists").replaceChildren();
  el("reminders").replaceChildren();
}
/**
 * @param {AbortSignal} [signal]
 * @returns {Promise<"active" | "denied" | "unknown">}
 */
async function sessionAlive(signal) {
  try {
    const probe = await fetch("/api/session", {
      credentials: "same-origin",
      cache: "no-store",
      ...(signal ? { signal } : {}),
    });
    if (probe.ok) {
      /** @type {unknown} */
      const state = await probe.json();
      return validSession(state) ? "active" : "unknown";
    }
    return probe.status === 403 ? "denied" : "unknown";
  } catch {
    return "unknown";
  }
}
/**
 * @param {string} path
 * @param {unknown} [body]
 * @param {AbortSignal} [signal]
 * @returns {Promise<unknown>}
 */
export async function api(path, body, signal) {
  /** @type {RequestInit} */
  const options = {
    credentials: "same-origin",
    cache: "no-store",
    headers: {},
    ...(signal ? { signal } : {}),
  };
  if (body !== undefined) {
    const encoded = JSON.stringify(body);
    options.method = "POST";
    options.headers = {
      "Content-Type": "application/json",
      "X-CSRF-Token": csrf,
    };
    options.body = encoded;
    if (
      path === "/api/mutate" &&
      new TextEncoder().encode(encoded).byteLength > 1_048_576
    ) {
      const failure = new RequestFailure(
        "This reminder request exceeds 1 MiB, including its original copy. Shorten the notes.",
      );
      failure.writeOutcome = "refused"; // Nothing was sent for this new operation ID.
      throw failure;
    }
  }
  const response = await fetch(path, options);
  /** @type {unknown} */
  let result;
  try {
    result = await response.json();
  } catch {
    if (response.ok) {
      if (path === "/api/session") {
        clear();
      }
      throw Error(
        "Unexpected server response. Access could not be verified. Check the connector.",
      );
    }
    result = { error: "Unexpected server response. Check the connector." };
  }
  if (!response.ok) {
    const reported = isRecord(result) ? result : {};
    let message =
      typeof reported.error === "string" && reported.error
        ? reported.error
        : "Request failed.";
    if (response.status === 403) {
      const session =
        path === "/api/session" ? "denied" : await sessionAlive(signal);
      if (session !== "active") {
        clear();
        if (session === "unknown") {
          message =
            "Access could not be verified. Refresh to check your session before pairing again.";
        }
      } else if (path === "/api/pair") {
        message =
          "The pairing secret was not accepted. The current session is unchanged.";
      } else {
        message =
          "That list or reminder is no longer available to this client. Refresh to review.";
      }
    }
    const failure = new RequestFailure(message);
    failure.status = response.status;
    failure.code = reported.code;
    failure.writeOutcome = reported.writeOutcome;
    throw failure;
  }
  if (path === "/api/session" && !validSession(result)) {
    clear();
    throw Error(
      "Access could not be verified. The session response was invalid. Refresh before pairing again.",
    );
  }
  return result;
}
