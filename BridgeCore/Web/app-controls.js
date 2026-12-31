'use strict'
import {
  asFailure,
  busy,
  formatDate,
  formatTime,
  inputEl,
  nextPage,
  previousPage,
  saveLocked,
  setBusy,
  timezoneTouched,
  typedEl
} from './app-state.js'
import { setStatus } from './app-api.js'
export function pageControls() {
  typedEl('next', HTMLButtonElement).disabled = busy || !nextPage
  typedEl('previous', HTMLButtonElement).disabled = busy || !previousPage
}
/** @param {boolean} value */
function controlsBusy(value) {
  for (const button of document.querySelectorAll('button')) {
    button.disabled = value
  }
  pageControls()
  typedEl('save', HTMLButtonElement).disabled = value || saveLocked
}
/** @param {() => unknown} action */
export async function run(action) {
  if (busy) {
    setStatus(
      'Still working on the previous request. Nothing new was sent. Try again in a moment.'
    )
    return
  }
  setBusy(true)
  controlsBusy(true)
  try {
    await action()
  } catch (error) {
    const failure = asFailure(error)
    if (!failure.reported) {
      setStatus(failure.message)
    }
  } finally {
    setBusy(false)
    controlsBusy(false)
  }
}
/**
 * @param {"start" | "due"} name
 * @param {DateFields | undefined} original
 * @returns {DateFields | undefined}
 */
export function dateValue(name, original) {
  const date = inputEl(`${name}-date`).value,
    time = inputEl(`${name}-time`).value
  if (!date) {
    if (time) {
      throw Error('A time needs its date.')
    }
    return undefined
  }
  // Preserve a field's own timezone when the Time zone field is untouched.
  if (original && !timezoneTouched) {
    if (date === formatDate(original) && time === formatTime(original)) {
      return original
    }
    const [ownYear = NaN, ownMonth = NaN, ownDay = NaN] = date
      .split('-')
      .map(Number)
    /** @type {DateFields} */
    const kept = { year: ownYear, month: ownMonth, day: ownDay }
    if (time) {
      const [ownHour = NaN, ownMinute = NaN] = time.split(':').map(Number)
      Object.assign(kept, { hour: ownHour, minute: ownMinute })
      if (!formatTime(original)) {
        // An all-day date gains its first time in the zone shown in the form.
        kept.timeZone = inputEl('timezone').value
      } else if (original.timeZone) {
        kept.timeZone = original.timeZone
      }
    }
    return kept
  }
  const [year = NaN, month = NaN, day = NaN] = date.split('-').map(Number)
  /** @type {DateFields} */
  const value = { year, month, day }
  if (time) {
    const [hour = NaN, minute = NaN] = time.split(':').map(Number)
    Object.assign(value, {
      hour,
      minute,
      timeZone: inputEl('timezone').value
    })
  }
  return value
}
