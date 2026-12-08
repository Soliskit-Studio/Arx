"use strict";
import {
  arrangeBySection,
  busy,
  dueLine,
  editorDirty,
  el,
  groupSections,
  inputEl,
  listID,
  lists,
  nextPage,
  previousPage,
  rights,
  rows,
  sectionChoices,
  sectionFilter,
  sectionLabel,
  sectionText,
  sections,
  selectEl,
  setSectionFilter,
  text,
} from "./app-state.js";
import { run } from "./app-controls.js";
import {
  confirmDelete,
  focusAfterRerender,
  mutate,
  openEditor,
  restoreEditorFocus,
  setFocusAfterRerender,
  setLastInvoker,
} from "./app-editor.js";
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
    setSectionFilter({ kind: "all" });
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
export function renderRows(reload) {
  if (rights === null) {
    throw Error("Pair this browser from the Mac app to begin.");
  }
  const granted = rights;
  syncSectionControls();
  const editorWasOpen = !el("editor").hidden;
  const keepEditorOpen = editorWasOpen && editorDirty;
  el("editor").hidden = !keepEditorOpen;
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
          setLastInvoker(b);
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
  if ((editorWasOpen && !keepEditorOpen) || focusAfterRerender) {
    restoreEditorFocus();
  }
  setFocusAfterRerender(false);
}
