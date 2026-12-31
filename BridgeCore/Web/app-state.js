'use strict'
/** @type {readonly TextField[]} */
export const TEXT_FIELDS = ['title', 'notes', 'url', 'location']
/** A request failure that carries what the server reported about the write. */
export class RequestFailure extends Error {
  /** @type {number | undefined} */
  status = undefined
  /** @type {unknown} */
  code = undefined
  /** @type {unknown} */
  writeOutcome = undefined
  reported = false
}
/**
 * @param {unknown} error
 * @returns {RequestFailure}
 */
export const asFailure = (error) => {
  if (error instanceof RequestFailure) {
    return error
  }
  return new RequestFailure(
    error instanceof Error ? error.message : String(error)
  )
}
export let csrf = ''
/** @type {Rights | null} */
export let rights = null
/** @type {ListInfo[]} */
export let lists = []
export let listID = ''
/** @type {Item[]} */
export let rows = []
/** @type {Item | null} */
export let editing = null
export let busy = false
/** @type {unknown} */
export let nextPage = null
/** @type {unknown} */
export let previousPage = null
/** @type {unknown} */
export let sections = {}
/** @type {SectionFilter} */
export let sectionFilter = { kind: 'all' }
export let groupSections = false
/** @type {{ at: string, action: string, message: string }[]} */
export const uncertainWrites = []
/** @type {Partial<Record<TextField, string>>} */
export let editorText = {}
/** True once the editor holds unsaved input. */
export let editorDirty = false
/** True after an unconfirmed save, until another editor opens. */
export let saveLocked = false
/** True once the user changes the editor's Time zone field. */
export let timezoneTouched = false
/**
 * @param {string} id
 * @returns {HTMLElement}
 */
export const el = (id) => {
  const node = document.getElementById(id)
  if (node === null) {
    throw Error(`The page is missing its ${id} control.`)
  }
  return node
}
/**
 * @template {HTMLElement} T
 * @param {string} id
 * @param {new () => T} kind
 * @returns {T}
 */
export const typedEl = (id, kind) => {
  const node = el(id)
  if (!(node instanceof kind)) {
    throw Error(`The page's ${id} control has an unexpected type.`)
  }
  return node
}
/** @param {string} id */
export const inputEl = (id) => typedEl(id, HTMLInputElement)
/** @param {string} id */
export const areaEl = (id) => typedEl(id, HTMLTextAreaElement)
/** @param {string} id */
export const selectEl = (id) => typedEl(id, HTMLSelectElement)
/** @param {string} id */
export const formEl = (id) => typedEl(id, HTMLFormElement)
/**
 * @template {keyof HTMLElementTagNameMap} K
 * @param {K} tag
 * @param {string} value
 * @returns {HTMLElementTagNameMap[K]}
 */
export const text = (tag, value) => {
  const node = document.createElement(tag)
  node.textContent = value
  return node
}
// Pure logic is served separately by /logic.js so node --test can run it
// without a browser. index.html loads logic.js before this file.
export const {
  formatDate,
  formatTime,
  validSession,
  validateAdvancedJSON,
  sectionLabel,
  sectionText,
  sectionChoices,
  arrangeBySection
} = ArxLogic
/**
 * @param {unknown} value
 * @returns {value is Record<string, unknown>}
 */
export const isRecord = (value) =>
  value !== null && typeof value === 'object' && !Array.isArray(value)
/**
 * @param {unknown} value
 * @returns {value is DateFields}
 */
const isDateFields = (value) =>
  isRecord(value) &&
  typeof value.year === 'number' &&
  typeof value.month === 'number' &&
  typeof value.day === 'number' &&
  (value.hour === undefined || typeof value.hour === 'number') &&
  (value.minute === undefined || typeof value.minute === 'number') &&
  (value.timeZone === undefined || typeof value.timeZone === 'string')
/**
 * @param {unknown} value
 * @returns {value is Item}
 */
export const isItem = (value) => {
  if (!isRecord(value) || typeof value.id !== 'string') {
    return false
  }
  const fields = value.fields
  return (
    isRecord(fields) &&
    typeof fields.title === 'string' &&
    typeof fields.priority === 'number' &&
    typeof fields.completed === 'boolean' &&
    Array.isArray(fields.alarms) &&
    Array.isArray(fields.repeats) &&
    ['notes', 'url', 'location'].every(
      (key) => fields[key] === undefined || typeof fields[key] === 'string'
    ) &&
    (fields.due === undefined || isDateFields(fields.due)) &&
    (fields.start === undefined || isDateFields(fields.start))
  )
}
/**
 * @param {unknown} value
 * @returns {value is ListInfo}
 */
export const isListInfo = (value) =>
  isRecord(value) &&
  typeof value.id === 'string' &&
  typeof value.title === 'string' &&
  typeof value.writable === 'boolean'
/**
 * @param {unknown} state
 * @returns {{ csrf: string, rights: Rights } | null}
 */
export const readSession = (state) => {
  if (!validSession(state) || !isRecord(state)) {
    return null
  }
  const granted = state.rights
  if (
    !isRecord(granted) ||
    typeof state.csrf !== 'string' ||
    !Array.isArray(granted.lists)
  ) {
    return null
  }
  return {
    csrf: state.csrf,
    rights: {
      read: granted.read === true,
      manage: granted.manage === true,
      delete: granted.delete === true,
      lists: granted.lists.filter((id) => typeof id === 'string')
    }
  }
}
/**
 * @param {TextField} name
 * @returns {HTMLInputElement | HTMLTextAreaElement}
 */
export const textControl = (name) => {
  const node = el(name)
  if (node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement) {
    return node
  }
  throw Error(`The page's ${name} control has an unexpected type.`)
}
/** @param {DateFields} due */
export const dueLine = (due) =>
  `Due: ${formatDate(due)}${due.hour === undefined ? '' : ` ${formatTime(due)}`}`

export const setCsrf = (/** @type {string} */ value) => {
  csrf = value
}
export const setRights = (/** @type {Rights | null} */ value) => {
  rights = value
}
export const setLists = (/** @type {ListInfo[]} */ value) => {
  lists = value
}
export const setListID = (/** @type {string} */ value) => {
  listID = value
}
export const setRows = (/** @type {Item[]} */ value) => {
  rows = value
}
export const setEditing = (/** @type {Item | null} */ value) => {
  editing = value
}
export const setBusy = (/** @type {boolean} */ value) => {
  busy = value
}
export const setNextPage = (/** @type {unknown} */ value) => {
  nextPage = value
}
export const setPreviousPage = (/** @type {unknown} */ value) => {
  previousPage = value
}
export const setSections = (/** @type {unknown} */ value) => {
  sections = value
}
export const setSectionFilter = (/** @type {SectionFilter} */ value) => {
  sectionFilter = value
}
export const setGroupSections = (/** @type {boolean} */ value) => {
  groupSections = value
}
export const setEditorDirty = (/** @type {boolean} */ value) => {
  editorDirty = value
}
export const setSaveLocked = (/** @type {boolean} */ value) => {
  saveLocked = value
}
export const setTimezoneTouched = (/** @type {boolean} */ value) => {
  timezoneTouched = value
}
export const setEditorText = (
  /** @type {Partial<Record<TextField, string>>} */ value
) => {
  editorText = value
}
