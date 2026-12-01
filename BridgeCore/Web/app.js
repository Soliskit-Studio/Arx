"use strict";
/**
 * @typedef {DateParts & { hour?: number, minute?: number, timeZone?: string }} DateFields
 * @typedef {{
 *   title: string,
 *   notes?: string,
 *   url?: string,
 *   location?: string,
 *   priority: number,
 *   completed: boolean,
 *   due?: DateFields,
 *   start?: DateFields,
 *   alarms: unknown[],
 *   repeats: unknown[],
 * }} Fields
 * @typedef {{ id: string, fields: Fields, unsupportedAlarms?: boolean }} Item
 * @typedef {{ id: string, title: string, writable: boolean }} ListInfo
 * @typedef {{ read: boolean, manage: boolean, delete: boolean, lists: string[] }} Rights
 * @typedef {{ itemId?: string, action?: string }} ReturnFocus
 * @typedef {"title" | "notes" | "url" | "location"} TextField
 */
/** @type {readonly TextField[]} */
const TEXT_FIELDS = ["title", "notes", "url", "location"];
/** A request failure that carries what the server reported about the write. */
class RequestFailure extends Error {
  /** @type {number | undefined} */
  status = undefined;
  /** @type {unknown} */
  code = undefined;
  /** @type {unknown} */
  writeOutcome = undefined;
  reported = false;
}
/**
 * @param {unknown} error
 * @returns {RequestFailure}
 */
const asFailure = (error) => {
  if (error instanceof RequestFailure) {
    return error;
  }
  return new RequestFailure(
    error instanceof Error ? error.message : String(error),
  );
};
let csrf = "";
/** @type {Rights | null} */
let rights = null;
/** @type {ListInfo[]} */
let lists = [];
let listID = "";
/** @type {Item[]} */
let rows = [];
/** @type {Item | null} */
let editing = null;
let busy = false;
/** @type {unknown} */
let nextPage = null;
/** @type {unknown} */
let previousPage = null;
/** @type {unknown} */
let sections = {};
/** @type {SectionFilter} */
let sectionFilter = { kind: "all" };
let groupSections = false;
/** @type {{ at: string, action: string, message: string }[]} */
const uncertainWrites = [];
/** @type {Partial<Record<TextField, string>>} */
let editorText = {};
/**
 * @param {string} id
 * @returns {HTMLElement}
 */
const el = (id) => {
  const node = document.getElementById(id);
  if (node === null) {
    throw Error(`The page is missing its ${id} control.`);
  }
  return node;
};
/**
 * @template {HTMLElement} T
 * @param {string} id
 * @param {new () => T} kind
 * @returns {T}
 */
const typedEl = (id, kind) => {
  const node = el(id);
  if (!(node instanceof kind)) {
    throw Error(`The page's ${id} control has an unexpected type.`);
  }
  return node;
};
/** @param {string} id */
const inputEl = (id) => typedEl(id, HTMLInputElement);
/** @param {string} id */
const areaEl = (id) => typedEl(id, HTMLTextAreaElement);
/** @param {string} id */
const selectEl = (id) => typedEl(id, HTMLSelectElement);
/** @param {string} id */
const formEl = (id) => typedEl(id, HTMLFormElement);
/**
 * @template {keyof HTMLElementTagNameMap} K
 * @param {K} tag
 * @param {string} value
 * @returns {HTMLElementTagNameMap[K]}
 */
const text = (tag, value) => {
  const node = document.createElement(tag);
  node.textContent = value;
  return node;
};
// Pure logic is served separately by /logic.js so node --test can run it
// without a browser. index.html loads logic.js before this file.
const {
  formatDate,
  formatTime,
  validSession,
  validateAdvancedJSON,
  sectionLabel,
  sectionText,
  sectionChoices,
  arrangeBySection,
} = ArxLogic;
/**
 * @param {unknown} value
 * @returns {value is Record<string, unknown>}
 */
const isRecord = (value) =>
  value !== null && typeof value === "object" && !Array.isArray(value);
/**
 * @param {unknown} value
 * @returns {value is DateFields}
 */
const isDateFields = (value) =>
  isRecord(value) &&
  typeof value.year === "number" &&
  typeof value.month === "number" &&
  typeof value.day === "number" &&
  (value.hour === undefined || typeof value.hour === "number") &&
  (value.minute === undefined || typeof value.minute === "number") &&
  (value.timeZone === undefined || typeof value.timeZone === "string");
/**
 * @param {unknown} value
 * @returns {value is Item}
 */
const isItem = (value) => {
  if (!isRecord(value) || typeof value.id !== "string") {
    return false;
  }
  const fields = value.fields;
  return (
    isRecord(fields) &&
    typeof fields.title === "string" &&
    typeof fields.priority === "number" &&
    typeof fields.completed === "boolean" &&
    Array.isArray(fields.alarms) &&
    Array.isArray(fields.repeats) &&
    ["notes", "url", "location"].every(
      (key) => fields[key] === undefined || typeof fields[key] === "string",
    ) &&
    (fields.due === undefined || isDateFields(fields.due)) &&
    (fields.start === undefined || isDateFields(fields.start))
  );
};
/**
 * @param {unknown} value
 * @returns {value is ListInfo}
 */
const isListInfo = (value) =>
  isRecord(value) &&
  typeof value.id === "string" &&
  typeof value.title === "string" &&
  typeof value.writable === "boolean";
/**
 * @param {unknown} state
 * @returns {{ csrf: string, rights: Rights } | null}
 */
const readSession = (state) => {
  if (!validSession(state) || !isRecord(state)) {
    return null;
  }
  const granted = state.rights;
  if (
    !isRecord(granted) ||
    typeof state.csrf !== "string" ||
    !Array.isArray(granted.lists)
  ) {
    return null;
  }
  return {
    csrf: state.csrf,
    rights: {
      read: granted.read === true,
      manage: granted.manage === true,
      delete: granted.delete === true,
      lists: granted.lists.filter((id) => typeof id === "string"),
    },
  };
};
/**
 * @param {TextField} name
 * @returns {HTMLInputElement | HTMLTextAreaElement}
 */
const textControl = (name) => {
  const node = el(name);
  if (node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement) {
    return node;
  }
  throw Error(`The page's ${name} control has an unexpected type.`);
};
/** @param {DateFields} due */
const dueLine = (due) =>
  `Due: ${formatDate(due)}${due.hour === undefined ? "" : ` ${formatTime(due)}`}`;

function setStatus(/** @type {string} */ value) {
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
function clear() {
  nextPage = null;
  previousPage = null;
  el("pages").hidden = true;
  csrf = "";
  rights = null;
  lists = [];
  rows = [];
  sections = {};
  sectionFilter = { kind: "all" };
  groupSections = false;
  listID = "";
  editing = null;
  editorText = {};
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
/** @returns {Promise<"active" | "denied" | "unknown">} */
async function sessionAlive() {
  try {
    const probe = await fetch("/api/session", {
      credentials: "same-origin",
      cache: "no-store",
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
 * @returns {Promise<unknown>}
 */
async function api(path, body) {
  /** @type {RequestInit} */
  const options = {
    credentials: "same-origin",
    cache: "no-store",
    headers: {},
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
        path === "/api/session" || path === "/api/pair"
          ? "denied"
          : await sessionAlive();
      if (session !== "active") {
        clear();
        if (session === "unknown") {
          message =
            "Access could not be verified. Refresh to check your session before pairing again.";
        }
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
function pageControls() {
  typedEl("next", HTMLButtonElement).disabled = busy || !nextPage;
  typedEl("previous", HTMLButtonElement).disabled = busy || !previousPage;
}
/** @param {boolean} value */
function controlsBusy(value) {
  for (const button of document.querySelectorAll("button")) {
    button.disabled = value;
  }
  pageControls();
}
/** @param {() => unknown} action */
async function run(action) {
  if (busy) {
    setStatus(
      "Still working on the previous request. Nothing new was sent. Try again in a moment.",
    );
    return;
  }
  busy = true;
  controlsBusy(true);
  try {
    await action();
  } catch (error) {
    const failure = asFailure(error);
    if (!failure.reported) {
      setStatus(failure.message);
    }
  } finally {
    busy = false;
    controlsBusy(false);
  }
}
/**
 * @param {"start" | "due"} name
 * @param {DateFields | undefined} original
 * @returns {DateFields | undefined}
 */
function dateValue(name, original) {
  const date = inputEl(`${name}-date`).value,
    time = inputEl(`${name}-time`).value;
  if (!date) {
    if (time) {
      throw Error("A time needs its date.");
    }
    return undefined;
  }
  // Preserve a field's own timezone if its controls are unchanged.
  if (
    original &&
    date === formatDate(original) &&
    time === formatTime(original) &&
    inputEl("timezone").value ===
      (editing?.fields.due?.timeZone ||
        editing?.fields.start?.timeZone ||
        Intl.DateTimeFormat().resolvedOptions().timeZone)
  ) {
    return original;
  }
  const [year = NaN, month = NaN, day = NaN] = date.split("-").map(Number);
  /** @type {DateFields} */
  const value = { year, month, day };
  if (time) {
    const [hour = NaN, minute = NaN] = time.split(":").map(Number);
    Object.assign(value, {
      hour,
      minute,
      timeZone: inputEl("timezone").value,
    });
  }
  return value;
}
/** @type {ReturnFocus} */
let editorReturnFocus = {};
/** @type {HTMLElement | null} */
let lastInvoker = null;
let focusAfterRerender = false;
/** @param {string} message */
function editorError(message) {
  let line = document.getElementById("editor-error");
  if (!line) {
    line = document.createElement("p");
    line.id = "editor-error";
    line.className = "error";
    line.setAttribute("role", "alert");
    el("save").insertAdjacentElement("beforebegin", line);
  }
  line.textContent = message;
  line.hidden = !message;
}
function restoreEditorFocus() {
  const target = editorReturnFocus.itemId
    ? document.querySelector(
        `button[data-item-id="${CSS.escape(editorReturnFocus.itemId)}"][data-action="${editorReturnFocus.action ?? ""}"]`,
      )
    : null;
  const button =
    target instanceof HTMLButtonElement
      ? target
      : typedEl("new", HTMLButtonElement);
  // The click's busy pass disabled every button; this one is moments from re-enabling.
  button.disabled = false;
  button.focus();
}
/** @returns {ReturnFocus} */
function invokerFocus() {
  const itemId = lastInvoker?.dataset.itemId;
  return itemId ? { itemId, action: lastInvoker?.dataset.action } : {};
}
/**
 * @param {Item} item
 * @returns {Promise<string | null>}
 */
function confirmDelete(item) {
  return new Promise((resolve) => {
    const title = item.fields.title;
    editorReturnFocus = invokerFocus();
    const overlay = document.createElement("div");
    overlay.className = "dialog-backdrop";
    const dialog = document.createElement("div");
    dialog.setAttribute("role", "dialog");
    dialog.setAttribute("aria-modal", "true");
    dialog.setAttribute("aria-labelledby", "delete-heading");
    const heading = text("h2", "Delete this reminder?");
    heading.id = "delete-heading";
    dialog.append(heading);
    const context = document.createElement("div");
    context.className = "delete-context";
    context.append(text("h3", title));
    if (item.fields.due) {
      context.append(text("p", dueLine(item.fields.due)));
    }
    if (item.fields.notes) {
      context.append(text("p", item.fields.notes));
    }
    dialog.append(context);
    if (item.fields.repeats.length) {
      const note = text(
        "p",
        "This reminder repeats. EventKit controls the resulting recurrence behavior; review Reminders afterward.",
      );
      note.className = "hint";
      dialog.append(note);
    }
    const label = text(
      "label",
      "Type the reminder title exactly to confirm deletion.",
    );
    label.setAttribute("for", "delete-confirmation");
    dialog.append(label);
    const input = document.createElement("textarea");
    input.id = "delete-confirmation";
    input.rows = 2;
    input.autocomplete = "off";
    dialog.append(input);
    const error = text("p", "");
    error.className = "error";
    error.setAttribute("role", "alert");
    error.hidden = true;
    dialog.append(error);
    const buttons = document.createElement("div");
    buttons.className = "actions";
    const cancel = text("button", "Cancel");
    cancel.type = "button";
    const confirm = text("button", "Delete reminder");
    confirm.type = "button";
    confirm.className = "danger";
    buttons.append(cancel, confirm);
    dialog.append(buttons);
    overlay.append(dialog);
    /** @param {string | null} value */
    const close = (value) => {
      for (const sibling of document.body.children) {
        if (sibling instanceof HTMLElement) {
          sibling.inert = false;
        }
      }
      overlay.remove();
      restoreEditorFocus();
      // A confirmed delete rerenders the list; restore again once it lands.
      focusAfterRerender = value !== null;
      resolve(value);
    };
    cancel.addEventListener("click", () => {
      close(null);
    });
    overlay.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        close(null);
        return;
      }
      if (event.key === "Tab") {
        const focusable = [...dialog.querySelectorAll("textarea, button")];
        const first = focusable[0];
        const last = focusable[focusable.length - 1];
        if (
          event.shiftKey &&
          document.activeElement === first &&
          last instanceof HTMLElement
        ) {
          event.preventDefault();
          last.focus();
        } else if (
          !event.shiftKey &&
          document.activeElement === last &&
          first instanceof HTMLElement
        ) {
          event.preventDefault();
          first.focus();
        }
      }
    });
    confirm.addEventListener("click", () => {
      if (input.value === title) {
        close(input.value);
      } else {
        error.textContent = "The title does not match. Nothing was deleted.";
        error.hidden = false;
        input.focus();
      }
    });
    for (const sibling of document.body.children) {
      if (sibling instanceof HTMLElement) {
        sibling.inert = true;
      }
    }
    document.body.append(overlay);
    input.focus();
  });
}
/** @param {Item | null} item */
function openEditor(item) {
  editorReturnFocus = invokerFocus();
  editing = item;
  editorError("");
  /** @type {Fields} */
  const f = item?.fields ?? {
    title: "",
    priority: 0,
    completed: false,
    alarms: [],
    repeats: [],
  };
  for (const name of TEXT_FIELDS) {
    const field = textControl(name);
    field.value = f[name] ?? "";
    editorText[name] = field.value;
  }
  selectEl("priority").value = String(f.priority);
  inputEl("timezone").value =
    f.due?.timeZone ||
    f.start?.timeZone ||
    Intl.DateTimeFormat().resolvedOptions().timeZone;
  for (const name of /** @type {const} */ (["start", "due"])) {
    const value = f[name];
    const date = value ? formatDate(value) : "";
    const time = value ? formatTime(value) : "";
    inputEl(`${name}-date`).value = date;
    inputEl(`${name}-time`).value = time;
    // Observed in WebKit: after one programmatic clear of a real date/time
    // value the form's validity stays stale and blocks the submit event;
    // clearing again makes validity consistent and lets the submit dispatch.
    if (!date) {
      inputEl(`${name}-date`).value = "";
    }
    if (!time) {
      inputEl(`${name}-time`).value = "";
    }
  }
  areaEl("alarms").value = JSON.stringify(f.alarms, null, 2);
  areaEl("repeats").value = JSON.stringify(f.repeats, null, 2);
  el("advanced-warning").textContent = item?.unsupportedAlarms
    ? "This reminder has unsupported alarm actions. Leave alarms unchanged."
    : "";
  el("edit-heading").textContent = item ? "Edit reminder" : "New reminder";
  el("save").textContent = item ? "Save changes" : "Create reminder";
  el("editor").hidden = false;
  el("title").focus();
}
/**
 * @param {string} action
 * @param {Item | null} item
 * @param {Record<string, unknown>} extra
 * @param {() => Promise<void>} reload
 */
async function mutate(action, item, extra, reload) {
  const command = {
    operationID: crypto.randomUUID(),
    action,
    listID,
    itemID: item?.id,
    base: item,
    ...extra,
  };
  /** @type {unknown} */
  let result;
  try {
    result = await api("/api/mutate", command);
  } catch (caught) {
    const error = asFailure(caught);
    const refused = error.writeOutcome === "refused";
    const committed = error.writeOutcome === "committed";
    if (!refused) {
      el("editor").hidden = true;
      restoreEditorFocus();
    }
    if (!refused && !committed) {
      uncertainWrites.push({
        at: new Date().toLocaleTimeString(),
        action,
        message: error.message,
      });
    }
    let message = `${error.message} This ${action} may or may not have been saved. Check Reminders before repeating it.`;
    if (refused) {
      message = `${error.message} Nothing was changed.`;
    }
    if (committed) {
      message = `Change saved, but the result could not be reloaded: ${error.message}`;
    }
    if (refused) {
      editorError(message);
      if (error.code === "sessionFull") {
        el("pairing").hidden = false;
      }
    }
    setStatus(message);
    error.reported = true;
    throw error;
  }
  try {
    await reload();
  } catch (caught) {
    const error = asFailure(caught);
    setStatus(
      `Change saved, but the list could not be reloaded: ${error.message}`,
    );
    error.reported = true;
    throw error;
  }
  /** @type {unknown} */
  const saved = isRecord(result) ? result.reminder : undefined;
  setStatus(
    isRecord(saved) &&
      saved.listID === listID &&
      !rows.some((row) => row.id === saved.id)
      ? "Change saved. The reminder is in this list but not on the page shown."
      : "Change saved. Review the refreshed result.",
  );
}
// Section controls and cards. Re-rendering after a filter change does not
// fetch again, so the page position stays where it is.
/** @param {SectionFilter} c */
const filterKey = (c) => (c.kind === "named" ? `n:${c.name}` : "unknown");
function syncSectionControls() {
  const choices = sectionChoices(rows, sections);
  if (
    sectionFilter.kind !== "all" &&
    !choices.some((c) => filterKey(c) === filterKey(sectionFilter))
  ) {
    sectionFilter = { kind: "all" };
  }
  const select = selectEl("section-filter");
  select.replaceChildren();
  const all = text("option", "All sections");
  all.value = "all";
  select.append(all);
  for (const c of choices) {
    const option = text("option", c.kind === "named" ? c.name : "Unknown");
    option.value = filterKey(c);
    select.append(option);
  }
  select.value =
    sectionFilter.kind === "all" ? "all" : filterKey(sectionFilter);
  inputEl("group-sections").checked = groupSections;
  el("section-tools").hidden = rows.length === 0;
}
/** @param {() => Promise<void>} reload */
function renderRows(reload) {
  if (rights === null) {
    throw Error("Pair this browser from the Mac app to begin.");
  }
  const granted = rights;
  syncSectionControls();
  const editorWasOpen = !el("editor").hidden;
  el("editor").hidden = true;
  const current = lists.find((l) => l.id === listID);
  el("list-title").textContent = current?.title || "Selected list";
  el("new").hidden = !granted.manage || !current?.writable;
  const container = el("reminders");
  container.replaceChildren();
  if (!rows.length) {
    container.append(
      text(
        "p",
        nextPage || previousPage
          ? "No current reminders on this page. Continue or refresh."
          : "This list has no reminders.",
      ),
    );
  }
  const arranged = arrangeBySection(
    rows,
    sections,
    sectionFilter,
    groupSections,
  );
  if (rows.length && !arranged.some((g) => g.rows.length)) {
    container.append(text("p", "No reminders on this page match the filter."));
  }
  for (const group of arranged) {
    /** @type {HTMLElement} */
    let parent = container;
    if (groupSections) {
      parent = document.createElement("section");
      parent.className = "section-group";
      parent.setAttribute("aria-label", `Section ${group.title}`);
      parent.append(text("h3", group.title));
      container.append(parent);
    }
    for (const item of group.rows) {
      const card = document.createElement("article");
      card.className = "reminder";
      card.append(
        text("h3", (item.fields.completed ? "✓ " : "") + item.fields.title),
      );
      const sectionLine = text(
        "p",
        `Section: ${sectionText(sectionLabel(sections, item.id))}`,
      );
      sectionLine.className = "section-name";
      card.append(sectionLine);
      if (item.fields.notes) {
        card.append(text("p", item.fields.notes));
      }
      if (item.fields.due) {
        card.append(text("p", dueLine(item.fields.due)));
      }
      const actions = document.createElement("div");
      actions.className = "actions";
      /**
       * @param {string} label
       * @param {() => unknown} action
       * @param {boolean} [danger]
       * @param {string} [name]
       */
      const button = (
        label,
        action,
        danger = false,
        name = label.toLowerCase(),
      ) => {
        const b = text("button", label);
        b.type = "button";
        b.disabled = busy;
        b.className = danger ? "danger" : "";
        b.setAttribute("aria-label", `${label} ${item.fields.title}`);
        b.dataset.itemId = item.id;
        b.dataset.action = name;
        b.addEventListener("click", () => {
          lastInvoker = b;
          void run(action);
        });
        actions.append(b);
      };
      const writable = current?.writable;
      if (granted.manage && writable) {
        button("Edit", () => {
          openEditor(item);
        });
        button(
          item.fields.completed ? "Reopen" : "Complete",
          () =>
            mutate(
              item.fields.completed ? "reopen" : "complete",
              item,
              {},
              reload,
            ),
          false,
          "complete",
        );
        const dest = document.createElement("select");
        dest.setAttribute("aria-label", `Move ${item.fields.title} to list`);
        for (const l of lists.filter(
          (candidate) => candidate.id !== listID && candidate.writable,
        )) {
          const option = text("option", l.title);
          option.value = l.id;
          dest.append(option);
        }
        if (dest.options.length) {
          actions.append(dest);
          button("Move", () =>
            mutate("move", item, { destination: dest.value }, reload),
          );
        }
      }
      if (granted.delete && writable) {
        button(
          "Delete",
          async () => {
            const confirmation = await confirmDelete(item);
            if (confirmation !== null) {
              await mutate("delete", item, { confirmation }, reload);
            }
          },
          true,
          "delete",
        );
      }
      card.append(actions);
      parent.append(card);
    }
  }
  if (editorWasOpen || focusAfterRerender) {
    restoreEditorFocus();
  }
  focusAfterRerender = false;
}
const BAD_RESPONSE = "Unexpected server response. Check the connector.";
/**
 * @param {Record<string, unknown>} [cursor]
 * @param {string} [target]
 * @returns {Promise<void>}
 */
async function load(cursor = {}, target = listID) {
  const page = await api("/api/read", { listID: target, ...cursor });
  if (!isRecord(page) || !Array.isArray(page.items)) {
    throw Error(BAD_RESPONSE);
  }
  const items = page.items.filter(isItem);
  if (items.length !== page.items.length) {
    throw Error(BAD_RESPONSE);
  }
  // Switch lists only once the new list has actually loaded.
  listID = target;
  for (const button of el("lists").children) {
    if (button instanceof HTMLElement) {
      button.classList.toggle("selected", button.dataset.listId === listID);
    }
  }
  rows = items;
  sections = page.sections;
  nextPage = page.next;
  previousPage = page.previous;
  el("pages").hidden = false;
  pageControls();
  renderRows(load);
}
async function refresh() {
  const state = readSession(await api("/api/session"));
  if (state === null) {
    throw Error(BAD_RESPONSE);
  }
  csrf = state.csrf;
  const granted = state.rights;
  rights = granted;
  /** @type {unknown} */
  const listed = granted.read ? await api("/api/lists") : [];
  if (!Array.isArray(listed)) {
    throw Error(BAD_RESPONSE);
  }
  lists = listed.filter(isListInfo);
  if (lists.length !== listed.length) {
    throw Error(BAD_RESPONSE);
  }
  el("workspace").hidden = false;
  el("pairing").hidden = true;
  el("editor").hidden = true;
  el("lists").replaceChildren();
  for (const list of lists) {
    const b = text(
      "button",
      list.title + (list.writable ? "" : " (read-only)"),
    );
    b.type = "button";
    b.dataset.listId = list.id;
    b.className = list.id === listID ? "selected" : "";
    b.addEventListener("click", () => {
      void run(() => load({}, list.id));
    });
    el("lists").append(b);
  }
  if (!lists.some((l) => l.id === listID)) {
    listID = "";
    rows = [];
    el("reminders").replaceChildren();
    el("list-title").textContent = lists.length
      ? "Choose a list"
      : "No lists shared";
    el("new").hidden = true;
    el("pages").hidden = true;
  } else {
    await load();
  }
  setStatus(
    granted.read
      ? "Connected. Only your granted lists and actions are shown."
      : "Connected. No lists or actions have been shared with this browser.",
  );
}
el("next").addEventListener("click", () => {
  void run(() => load({ after: nextPage }));
});
el("previous").addEventListener("click", () => {
  void run(() => load({ before: previousPage }));
});
el("pair-form").addEventListener("submit", (event) => {
  event.preventDefault();
  void run(async () => {
    const secret = inputEl("secret").value;
    inputEl("secret").value = "";
    await api("/api/pair", { secret });
    await refresh();
  });
});
el("refresh").addEventListener("click", () => {
  void run(refresh);
});
/**
 * @param {string} value
 * @returns {SectionFilter}
 */
function parseFilter(value) {
  if (value === "all") {
    return { kind: "all" };
  }
  if (value === "unknown") {
    return { kind: "unknown" };
  }
  return { kind: "named", name: value.slice(2) };
}
el("section-filter").addEventListener("change", () => {
  const value = selectEl("section-filter").value;
  sectionFilter = parseFilter(value);
  renderRows(load);
});
el("group-sections").addEventListener("change", () => {
  groupSections = inputEl("group-sections").checked;
  renderRows(load);
});
el("forget").addEventListener("click", () => {
  clear();
  setStatus(
    "Page cleared. Revoke this client in the Mac app to end its session.",
  );
});
el("new").addEventListener("click", () => {
  lastInvoker = el("new");
  void run(() => {
    openEditor(null);
  });
});
el("cancel-edit").addEventListener("click", () => {
  editing = null;
  el("editor").hidden = true;
  restoreEditorFocus();
});
el("edit-form").addEventListener("submit", (event) => {
  event.preventDefault();
  void run(async () => {
    /** @type {Partial<Fields>} */
    const f = structuredClone(editing?.fields ?? { completed: false });
    for (const name of TEXT_FIELDS) {
      if (!editing || textControl(name).value !== editorText[name]) {
        f[name] = textControl(name).value || undefined;
      }
    }
    f.priority = Number(selectEl("priority").value);
    f.start = dateValue("start", editing?.fields.start);
    f.due = dateValue("due", editing?.fields.due);
    /** @type {unknown} */
    const alarms = JSON.parse(areaEl("alarms").value);
    /** @type {unknown} */
    const repeats = JSON.parse(areaEl("repeats").value);
    validateAdvancedJSON(alarms, repeats);
    await mutate(
      editing ? "edit" : "create",
      editing,
      { fields: { ...f, alarms, repeats } },
      load,
    );
  });
});
setInterval(() => {
  if (rights && !busy) {
    api("/api/session").catch(() => {
      // A failed background check is not shown; the next action re-checks.
    });
  }
}, 30000);
void run(async () => {
  try {
    await refresh();
  } catch {
    clear();
    setStatus("Pair this browser from the Mac app to begin.");
  }
});
