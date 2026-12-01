// Shared types and checked readers for the browser proof scripts. The page
// returns plain JSON, so every value is unknown until a reader checks it.
import assert from "node:assert/strict";

/**
 * @typedef {(expression: string) => Promise<unknown>} Evaluate
 * @typedef {(expression: string) => Promise<void>} Until
 * @typedef {(name: string) => Promise<void>} Screenshot
 * @typedef {(method: string, params?: Record<string, unknown>) => Promise<unknown>} Send
 */

/**
 * @param {unknown} value
 * @returns {value is Record<string, unknown>}
 */
export const isRecord = (value) =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * @param {Evaluate} evaluate
 * @param {string} expression
 * @returns {Promise<string>}
 */
export async function evaluateText(evaluate, expression) {
  const value = await evaluate(expression);
  assert.equal(typeof value, "string", expression);
  return String(value);
}

/**
 * @param {Evaluate} evaluate
 * @param {string} expression
 * @returns {Promise<number>}
 */
export async function evaluateNumber(evaluate, expression) {
  const value = await evaluate(expression);
  assert.equal(typeof value, "number", expression);
  return Number(value);
}

/**
 * @param {Evaluate} evaluate
 * @param {string} expression
 * @returns {Promise<Record<string, unknown>>}
 */
export async function evaluateRecord(evaluate, expression) {
  const value = await evaluate(expression);
  assert.ok(isRecord(value), expression);
  return value;
}
