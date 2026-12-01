import assert from "node:assert/strict";
import test from "node:test";
import { EventEmitter } from "node:events";
import { startupDiagnostics } from "./browser-startup.mjs";

/**
 * @param {unknown} value
 * @returns {value is Record<string, unknown>}
 */
const isRecord = (value) => typeof value === "object" && value !== null;
/**
 * Parses the written diagnostics and checks the fields the tests read.
 * @param {string | undefined} written
 */
const parseResult = (written) => {
  /** @type {unknown} */
  const result = JSON.parse(written ?? "");
  assert.ok(isRecord(result));
  const { chromeVersion, temporaryFreeBytes, events } = result;
  assert.ok(Array.isArray(events));
  /** @type {{ stage: unknown, milliseconds: number }[]} */
  const marks = [];
  for (const event of events) {
    assert.ok(isRecord(event));
    assert.equal(typeof event.milliseconds, "number");
    marks.push({
      stage: event.stage,
      milliseconds: Number(event.milliseconds),
    });
  }
  return { raw: result, chromeVersion, temporaryFreeBytes, events: marks };
};
/** @param {Parameters<typeof startupDiagnostics>[2]} [changes] */
const fixture = (changes = {}) => {
  /** @type {string | undefined} */
  let written;
  let time = 100;
  const recorder = startupDiagnostics("/fixture/chrome", "/fixture/temp", {
    realpath: () => "/fixture/resolved-chrome",
    version: () => "Chrome fixture 1",
    disk: () => ({ bavail: 4, bsize: 512 }),
    cpu: () => 2,
    memory: () => 4096,
    now: () => time++,
    write: (_path, value) => {
      written = value;
    },
    ...changes,
  });
  return { recorder, read: () => parseResult(written) };
};
for (const ending of [
  "ready",
  "launch-error",
  "early-exit",
  "readiness-timeout",
]) {
  void test(`fake child startup ${ending}`, () => {
    const { recorder, read } = fixture();
    const child = new EventEmitter();
    child.on("spawn", () => {
      recorder.mark("spawn");
    });
    child.on("error", () => {
      recorder.mark("launch-error");
    });
    child.on("exit", (code, signal) => {
      recorder.mark("exit", { code, signal });
    });
    recorder.mark("spawn-request");
    child.emit("spawn");
    if (ending === "launch-error") {
      child.emit("error", Error("must not disclose this"));
    }
    if (ending === "early-exit") {
      child.emit("exit", 1, null);
    }
    recorder.mark(ending, {
      debuggingFile: ending === "ready",
      connectionAnswered: ending === "ready",
    });
    assert.equal(recorder.write("/fixture/result"), true);
    const result = read();
    assert.equal(result.chromeVersion, "Chrome fixture 1");
    assert.equal(result.temporaryFreeBytes, 2048);
    const last = result.events.at(-1);
    assert.ok(last);
    assert.equal(last.stage, ending);
    assert.ok(last.milliseconds >= 0);
    assert.equal(
      JSON.stringify(result.raw).includes("must not disclose"),
      false,
    );
  });
}
void test("diagnostic failures and size caps never mask original failure", () => {
  const { recorder, read } = fixture({
    version: () => {
      throw Error("private detail");
    },
  });
  recorder.mark("readiness-timeout", { debuggingFile: false });
  assert.equal(recorder.write("/fixture/result"), true);
  assert.equal(read().chromeVersion, "unknown");
  const unavailable = fixture({
    write: () => {
      throw Error("not writable");
    },
  });
  assert.equal(unavailable.recorder.write("/fixture/result"), false);
  const huge = fixture({ realpath: () => "x".repeat(20_000) });
  assert.equal(huge.recorder.write("/fixture/result"), false);
});
