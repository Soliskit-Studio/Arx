"use strict";
import {
  TEXT_FIELDS,
  areaEl,
  asFailure,
  busy,
  csrf,
  editing,
  editorDirty,
  editorText,
  el,
  inputEl,
  isItem,
  isListInfo,
  isRecord,
  listID,
  lists,
  nextPage,
  previousPage,
  readSession,
  rights,
  rows,
  selectEl,
  setCsrf,
  setEditing,
  setEditorDirty,
  setTimezoneTouched,
  setGroupSections,
  setListID,
  setLists,
  setNextPage,
  setPreviousPage,
  setRights,
  setRows,
  setSectionFilter,
  setSections,
  text,
  textControl,
  uncertainWrites,
  validateAdvancedJSON,
} from "./app-state.js";
import { api, clear, setStatus } from "./app-api.js";
import { dateValue, pageControls, run } from "./app-controls.js";
import {
  mutate,
  openEditor,
  restoreEditorFocus,
  setLastInvoker,
} from "./app-editor.js";
import { renderRows } from "./app-sections.js";
const BAD_RESPONSE = "Unexpected server response. Check the connector.";
const SESSION_END_TIMEOUT_MS = 10_000;
/** @type {Record<string, unknown>} */
let currentPage = {};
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
  setListID(target);
  // The controls point to adjacent pages, not the page we just loaded.
  currentPage = cursor;
  for (const button of el("lists").children) {
    if (button instanceof HTMLElement) {
      const selected = button.dataset.listId === listID;
      button.classList.toggle("selected", selected);
      if (selected) {
        button.setAttribute("aria-current", "true");
      } else {
        button.removeAttribute("aria-current");
      }
    }
  }
  setRows(items);
  setSections(page.sections);
  setNextPage(page.next);
  setPreviousPage(page.previous);
  el("pages").hidden = false;
  pageControls();
  renderRows(() => load(currentPage));
}
const reloadPage = () => load(currentPage);
async function refresh() {
  const state = readSession(await api("/api/session"));
  if (state === null) {
    throw Error(BAD_RESPONSE);
  }
  setCsrf(state.csrf);
  const granted = state.rights;
  setRights(granted);
  /** @type {unknown} */
  const listed = granted.read ? await api("/api/lists") : [];
  if (!Array.isArray(listed)) {
    throw Error(BAD_RESPONSE);
  }
  setLists(listed.filter(isListInfo));
  if (lists.length !== listed.length) {
    throw Error(BAD_RESPONSE);
  }
  el("workspace").hidden = false;
  el("pairing").hidden = true;
  if (!editorDirty) {
    el("editor").hidden = true;
  }
  el("lists").replaceChildren();
  for (const list of lists) {
    const b = text(
      "button",
      list.title + (list.writable ? "" : " (read-only)"),
    );
    b.type = "button";
    b.dataset.listId = list.id;
    b.className = list.id === listID ? "selected" : "";
    if (list.id === listID) {
      b.setAttribute("aria-current", "true");
    }
    b.addEventListener("click", () => {
      void run(() => load({}, list.id));
    });
    el("lists").append(b);
  }
  if (!lists.some((l) => l.id === listID)) {
    setListID("");
    setRows([]);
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
  setSectionFilter(parseFilter(value));
  renderRows(reloadPage);
});
el("group-sections").addEventListener("change", () => {
  setGroupSections(inputEl("group-sections").checked);
  renderRows(reloadPage);
});
el("forget").addEventListener("click", () => {
  void run(async () => {
    const disconnected =
      "Page cleared, but Arx could not confirm the session ended. Revoke this client in the Mac app to end access.";
    const ending = rights
      ? api("/api/session/end", {}, AbortSignal.timeout(SESSION_END_TIMEOUT_MS))
      : null;
    clear();
    if (ending === null) {
      setStatus(disconnected);
      return;
    }
    setStatus("Page cleared. Waiting for Arx to confirm the session ended.");
    try {
      const reply = await ending;
      setStatus(
        isRecord(reply) && reply.ended === true
          ? "Page cleared. This session has ended; pair again to reconnect."
          : disconnected,
      );
    } catch {
      setStatus(disconnected);
    }
  });
});
el("new").addEventListener("click", () => {
  setLastInvoker(el("new"));
  void run(() => {
    openEditor(null);
  });
});
el("cancel-edit").addEventListener("click", () => {
  setEditing(null);
  setEditorDirty(false);
  el("editor").hidden = true;
  restoreEditorFocus();
});
// Any form input means the editor holds unsaved text; paging must not drop it.
el("edit-form").addEventListener("input", () => {
  setEditorDirty(true);
});
el("edit-form").addEventListener("change", () => {
  setEditorDirty(true);
});
el("timezone").addEventListener("input", () => {
  setTimezoneTouched(true);
});
el("timezone").addEventListener("change", () => {
  setTimezoneTouched(true);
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
      reloadPage,
    );
  });
});
async function checkSession() {
  if (rights && !busy) {
    try {
      await api("/api/session");
    } catch (error) {
      const failure = asFailure(error);
      setStatus(
        el("workspace").hidden
          ? `Session ended. ${failure.message}`
          : failure.message,
      );
    }
  }
}
setInterval(() => {
  // A hidden tab pays for a poll nobody sees; check again when it returns.
  if (document.hidden) {
    return;
  }
  void checkSession();
}, 30000);
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) {
    void checkSession();
  }
});
async function start() {
  try {
    await refresh();
  } catch (error) {
    const failure = asFailure(error);
    if (rights === null) {
      clear();
      setStatus("Pair this browser from the Mac app to begin.");
    } else {
      setStatus(
        `Connected, but the page could not finish loading: ${failure.message} Refresh to try again.`,
      );
    }
  }
}
void run(start);

// The browser proofs evaluate these names in the page's global scope, the
// same way the classic script exposed them. The module keeps its own
// bindings and mirrors them here.
Object.defineProperties(window, {
  api: { value: api },
  busy: { get: () => busy },
  checkSession: { value: checkSession },
  csrf: {
    get: () => csrf,
    set: (/** @type {string} */ value) => {
      setCsrf(value);
    },
  },
  editing: { get: () => editing },
  el: { value: el },
  listID: { get: () => listID },
  lists: { get: () => lists },
  load: { value: load },
  nextPage: { get: () => nextPage },
  openEditor: { value: openEditor },
  rights: { get: () => rights },
  rows: { get: () => rows },
  run: { value: run },
  refresh: { value: refresh },
  start: { value: start },
  uncertainWrites: { value: uncertainWrites },
});
