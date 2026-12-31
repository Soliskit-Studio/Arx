'use strict'
import {
  TEXT_FIELDS,
  areaEl,
  asFailure,
  busy,
  dueLine,
  editing,
  editorText,
  el,
  formatDate,
  formatTime,
  inputEl,
  isRecord,
  listID,
  lists,
  rows,
  saveLocked,
  selectEl,
  setEditing,
  setEditorDirty,
  setSaveLocked,
  setTimezoneTouched,
  text,
  textControl,
  typedEl,
  uncertainWrites
} from './app-state.js'
import { api, setStatus } from './app-api.js'
/** @type {ReturnFocus} */
let editorReturnFocus = {}
let editorListID = ''
/** @type {HTMLElement | null} */
export let lastInvoker = null
export let focusAfterRerender = false
/** @param {string} message */
function editorError(message) {
  let line = document.getElementById('editor-error')
  if (!line) {
    line = document.createElement('p')
    line.id = 'editor-error'
    line.className = 'error'
    line.setAttribute('role', 'alert')
    el('save').insertAdjacentElement('beforebegin', line)
  }
  line.textContent = message
  line.hidden = !message
}
export function restoreEditorFocus() {
  const target = editorReturnFocus.itemId
    ? document.querySelector(
        `button[data-item-id="${CSS.escape(editorReturnFocus.itemId)}"][data-action="${editorReturnFocus.action ?? ''}"]`
      )
    : null
  const button =
    target instanceof HTMLButtonElement
      ? target
      : typedEl('new', HTMLButtonElement)
  // The click's busy pass disabled every button; this one is moments from re-enabling.
  button.disabled = false
  button.focus()
}
/** @returns {ReturnFocus} */
function invokerFocus() {
  const itemId = lastInvoker?.dataset.itemId
  const action = lastInvoker?.dataset.action
  if (!itemId) {
    return {}
  }
  return action === undefined ? { itemId } : { itemId, action }
}
/**
 * @param {Item} item
 * @returns {Promise<string | null>}
 */
export function confirmDelete(item) {
  return new Promise((resolve) => {
    const title = item.fields.title
    const expected = title === '' ? 'DELETE' : title
    editorReturnFocus = invokerFocus()
    const overlay = document.createElement('div')
    overlay.className = 'dialog-backdrop'
    const dialog = document.createElement('div')
    dialog.setAttribute('role', 'dialog')
    dialog.setAttribute('aria-modal', 'true')
    dialog.setAttribute('aria-labelledby', 'delete-heading')
    const heading = text('h2', 'Delete this reminder?')
    heading.id = 'delete-heading'
    dialog.append(heading)
    const context = document.createElement('div')
    context.className = 'delete-context'
    context.append(text('h3', title || 'Untitled reminder'))
    if (item.fields.due) {
      context.append(text('p', dueLine(item.fields.due)))
    }
    if (item.fields.notes) {
      context.append(text('p', item.fields.notes))
    }
    dialog.append(context)
    if (item.fields.repeats.length) {
      const note = text(
        'p',
        'This reminder repeats. EventKit controls the resulting recurrence behavior; review Reminders afterward.'
      )
      note.className = 'hint'
      dialog.append(note)
    }
    const label = text(
      'label',
      title === ''
        ? 'Type DELETE to confirm deletion of this untitled reminder.'
        : 'Type the reminder title exactly to confirm deletion.'
    )
    label.setAttribute('for', 'delete-confirmation')
    dialog.append(label)
    const input = document.createElement('textarea')
    input.id = 'delete-confirmation'
    input.rows = 2
    input.autocomplete = 'off'
    dialog.append(input)
    const error = text('p', '')
    error.className = 'error'
    error.setAttribute('role', 'alert')
    error.hidden = true
    dialog.append(error)
    const buttons = document.createElement('div')
    buttons.className = 'actions'
    const cancel = text('button', 'Cancel')
    cancel.type = 'button'
    const confirm = text('button', 'Delete reminder')
    confirm.type = 'button'
    confirm.className = 'danger'
    buttons.append(cancel, confirm)
    dialog.append(buttons)
    overlay.append(dialog)
    /** @param {string | null} value */
    const close = (value) => {
      for (const sibling of document.body.children) {
        if (sibling instanceof HTMLElement) {
          sibling.inert = false
        }
      }
      overlay.remove()
      restoreEditorFocus()
      // A confirmed delete rerenders the list; restore again once it lands.
      focusAfterRerender = value !== null
      resolve(value)
    }
    cancel.addEventListener('click', () => {
      close(null)
    })
    overlay.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') {
        close(null)
        return
      }
      if (event.key === 'Tab') {
        const focusable = [...dialog.querySelectorAll('textarea, button')]
        const first = focusable[0]
        const last = focusable[focusable.length - 1]
        if (
          event.shiftKey &&
          document.activeElement === first &&
          last instanceof HTMLElement
        ) {
          event.preventDefault()
          last.focus()
        } else if (
          !event.shiftKey &&
          document.activeElement === last &&
          first instanceof HTMLElement
        ) {
          event.preventDefault()
          first.focus()
        }
      }
    })
    confirm.addEventListener('click', () => {
      if (input.value === expected) {
        close(input.value)
      } else {
        error.textContent =
          title === ''
            ? 'Type DELETE exactly. Nothing was deleted.'
            : 'The title does not match. Nothing was deleted.'
        error.hidden = false
        input.focus()
      }
    })
    for (const sibling of document.body.children) {
      if (sibling instanceof HTMLElement) {
        sibling.inert = true
      }
    }
    document.body.append(overlay)
    input.focus()
  })
}
/** @param {Item | null} item */
export function openEditor(item) {
  editorReturnFocus = invokerFocus()
  editorListID = listID
  setEditing(item)
  setEditorDirty(false)
  setTimezoneTouched(false)
  editorError('')
  setSaveLocked(false)
  typedEl('save', HTMLButtonElement).disabled = busy
  /** @type {Fields} */
  const f = item?.fields ?? {
    title: '',
    priority: 0,
    completed: false,
    alarms: [],
    repeats: []
  }
  for (const name of TEXT_FIELDS) {
    const field = textControl(name)
    field.value = f[name] ?? ''
    editorText[name] = field.value
  }
  selectEl('priority').value = String(f.priority)
  inputEl('timezone').value =
    f.due?.timeZone ||
    f.start?.timeZone ||
    Intl.DateTimeFormat().resolvedOptions().timeZone
  for (const name of /** @type {const} */ (['start', 'due'])) {
    const value = f[name]
    const date = value ? formatDate(value) : ''
    const time = value ? formatTime(value) : ''
    inputEl(`${name}-date`).value = date
    inputEl(`${name}-time`).value = time
    // Observed in WebKit: after one programmatic clear of a real date/time
    // value the form's validity stays stale and blocks the submit event;
    // clearing again makes validity consistent and lets the submit dispatch.
    if (!date) {
      inputEl(`${name}-date`).value = ''
    }
    if (!time) {
      inputEl(`${name}-time`).value = ''
    }
  }
  areaEl('alarms').value = JSON.stringify(f.alarms, null, 2)
  areaEl('repeats').value = JSON.stringify(f.repeats, null, 2)
  el('advanced-warning').textContent = item?.unsupportedAlarms
    ? 'This reminder has unsupported alarm actions. Leave alarms unchanged.'
    : ''
  const listTitle = lists.find((list) => list.id === editorListID)?.title
  const heading = item ? 'Edit reminder' : 'New reminder'
  el('edit-heading').textContent = listTitle
    ? `${heading} in ${listTitle}`
    : heading
  el('save').textContent = item ? 'Save changes' : 'Create reminder'
  el('editor').hidden = false
  el('title').focus()
}
/**
 * @param {string} action
 * @param {Item | null} item
 * @param {Record<string, unknown>} extra
 * @param {() => Promise<void>} reload
 * @param {string} [sourceListID]
 */
export async function mutate(
  action,
  item,
  extra,
  reload,
  sourceListID = listID
) {
  const command = {
    operationID: crypto.randomUUID(),
    action,
    listID: sourceListID,
    itemID: item?.id,
    base: item,
    ...extra
  }
  // Only a save, or deleting the reminder being edited, is done with the
  // editor. Any other write must not drop its unsaved text.
  const isSave = action === 'edit' || action === 'create'
  const endsEditor = isSave || (action === 'delete' && item?.id === editing?.id)
  /** @type {unknown} */
  let result
  try {
    result = await api('/api/mutate', command)
  } catch (caught) {
    const error = asFailure(caught)
    const refused = error.writeOutcome === 'refused'
    const committed = error.writeOutcome === 'committed'
    // An unconfirmed save keeps the typed text on screen, with Save off so it
    // cannot be sent twice. An editor already cleared for lost access stays so.
    const keepText = isSave && !refused && !committed && !el('editor').hidden
    if (!refused && !keepText && endsEditor) {
      el('editor').hidden = true
      restoreEditorFocus()
    }
    if (!refused && !committed) {
      uncertainWrites.push({
        at: new Date().toLocaleTimeString(),
        action,
        message: error.message
      })
    }
    let message = `${error.message} This ${action} may or may not have been saved. Check Reminders before repeating it.`
    if (refused) {
      message = `${error.message} Nothing was changed.`
    }
    if (committed) {
      message = `Change saved, but the result could not be reloaded: ${error.message}`
    }
    if (refused) {
      editorError(message)
      if (error.code === 'sessionFull') {
        el('pairing').hidden = false
      }
    }
    if (keepText) {
      setSaveLocked(true)
      // Paging and Refresh keep only an editor that holds unsaved text.
      setEditorDirty(true)
      editorError(
        `${message} Your text is still here and Save is off. Copy what you need, then open a new editor to save again.`
      )
    }
    setStatus(message)
    error.reported = true
    throw error
  }
  if (endsEditor) {
    setEditorDirty(false)
  }
  try {
    await reload()
  } catch (caught) {
    const error = asFailure(caught)
    setStatus(
      `Change saved, but the list could not be reloaded: ${error.message}`
    )
    error.reported = true
    throw error
  }
  /** @type {unknown} */
  const saved = isRecord(result) ? result.reminder : undefined
  if ((action === 'edit' || action === 'create') && sourceListID !== listID) {
    const title = lists.find((list) => list.id === sourceListID)?.title
    setStatus(
      title ? `Change saved in ${title}.` : 'Change saved in the original list.'
    )
    return
  }
  setStatus(
    isRecord(saved) &&
      saved.listID === listID &&
      !rows.some((row) => row.id === saved.id)
      ? 'Change saved. The reminder is in this list but not on the page shown.'
      : 'Change saved. Review the refreshed result.'
  )
}

/**
 * @param {Item | null} item
 * @param {Record<string, unknown>} extra
 * @param {() => Promise<void>} reload
 */
export async function saveEditor(item, extra, reload) {
  if (el('editor').hidden || saveLocked || !editorListID) {
    return
  }
  await mutate(item ? 'edit' : 'create', item, extra, reload, editorListID)
}

export const setLastInvoker = (/** @type {HTMLElement | null} */ value) => {
  lastInvoker = value
}
export const setFocusAfterRerender = (/** @type {boolean} */ value) => {
  focusAfterRerender = value
}
