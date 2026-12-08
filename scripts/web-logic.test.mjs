// Unit tests for the served pure-logic file. The browser loads this exact
// file from /logic.js; node --test loads it here through a fresh vm context,
// so the tested code is the code the browser runs. No browser or server.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import test from "node:test";
import vm from "node:vm";

const root = new URL("..", import.meta.url).pathname;
const logicPath = join(root, "BridgeCore", "Web", "logic.js");
const logicSource = readFileSync(logicPath, "utf8");
const context = vm.createContext({});
vm.runInContext(logicSource, context, { filename: "logic.js" });
/** @type {unknown} */
const loaded = context.ArxLogic;
assert.ok(typeof loaded === "object" && loaded !== null);
/**
 * Looks up one exported function. The logic runs in a separate vm realm, so
 * its results are checked here before the tests read them.
 * @param {string} name
 * @returns {(...args: unknown[]) => unknown}
 */
const exported = (name) => {
  /** @type {unknown} */
  const found = Reflect.get(loaded, name);
  if (typeof found !== "function") {
    throw new TypeError(`${name} is not exported as a function`);
  }
  return (...args) => {
    /** @type {unknown} */
    const result = Reflect.apply(found, undefined, args);
    return result;
  };
};
/**
 * @param {unknown} value
 * @returns {Record<string, unknown>}
 */
const record = (value) => {
  assert.ok(typeof value === "object" && value !== null);
  return Object.fromEntries(Object.entries(value));
};
/**
 * @param {unknown} value
 * @returns {unknown[]}
 */
const array = (value) => {
  assert.ok(Array.isArray(value));
  return value;
};
const call = {
  formatDate: exported("formatDate"),
  formatTime: exported("formatTime"),
  validSession: exported("validSession"),
  validateAdvancedJSON: exported("validateAdvancedJSON"),
  sectionText: exported("sectionText"),
  /** @param {unknown[]} args */
  sectionLabel: (...args) => record(exported("sectionLabel")(...args)),
  /** @param {unknown[]} args */
  sectionChoices: (...args) =>
    array(exported("sectionChoices")(...args)).map(record),
  /** @param {unknown[]} args */
  arrangeBySection: (...args) =>
    array(exported("arrangeBySection")(...args)).map((group) => {
      const entry = record(group);
      return { title: entry.title, rows: array(entry.rows).map(record) };
    }),
};

void test("logic.js stays pure: no DOM, network or timers", () => {
  assert.doesNotMatch(
    logicSource,
    /\bdocument\b|\bwindow\b|\bfetch\b|setInterval|setTimeout/,
  );
  for (const name of [
    "formatDate",
    "formatTime",
    "validSession",
    "validateAdvancedJSON",
  ]) {
    assert.equal(typeof Reflect.get(loaded, name), "function", name);
  }
});

void test("formatDate pads month and day", () => {
  assert.equal(call.formatDate({ year: 2026, month: 3, day: 7 }), "2026-03-07");
  assert.equal(
    call.formatDate({ year: 2026, month: 11, day: 17 }),
    "2026-11-17",
  );
});

void test("formatDate pads the year to four digits", () => {
  assert.equal(call.formatDate({ year: 500, month: 3, day: 7 }), "0500-03-07");
  assert.equal(call.formatDate({ year: 42, month: 12, day: 31 }), "0042-12-31");
  assert.equal(call.formatDate({ year: 2026, month: 1, day: 2 }), "2026-01-02");
});

void test("formatTime pads hour and minute, and is empty without an hour", () => {
  assert.equal(call.formatTime({ hour: 9, minute: 5 }), "09:05");
  assert.equal(call.formatTime({ hour: 23, minute: 59 }), "23:59");
  assert.equal(call.formatTime({ year: 2026, month: 3, day: 7 }), "");
  assert.equal(call.formatTime({ minute: 5 }), "");
});

void test("validSession accepts only the full session wire shape", () => {
  const valid = {
    csrf: "token",
    rights: { lists: ["a", "b"], read: true, manage: false, delete: true },
  };
  assert.equal(call.validSession(valid), true);
  assert.equal(call.validSession({ ...valid, extra: 1 }), true);
  assert.equal(call.validSession({ ...valid, csrf: "" }), false);
  assert.equal(call.validSession({ ...valid, csrf: 7 }), false);
  assert.equal(call.validSession({ csrf: "token" }), false);
  assert.equal(
    call.validSession({
      ...valid,
      rights: { ...valid.rights, lists: "a" },
    }),
    false,
  );
  assert.equal(
    call.validSession({
      ...valid,
      rights: { ...valid.rights, lists: ["a", 1] },
    }),
    false,
  );
  assert.equal(
    call.validSession({
      ...valid,
      rights: { lists: [], read: true, manage: false },
    }),
    false,
  );
  assert.equal(
    call.validSession({ ...valid, rights: { ...valid.rights, manage: 1 } }),
    false,
  );
  assert.equal(call.validSession(null), false);
  assert.equal(call.validSession(undefined), false);
  assert.equal(call.validSession("session"), false);
});

void test("validateAdvancedJSON accepts well-formed wire shapes", () => {
  call.validateAdvancedJSON([], []);
  call.validateAdvancedJSON([{ relativeOffset: -900 }], []);
  call.validateAdvancedJSON([{ absoluteDate: "2030-01-15T09:30:00Z" }], []);
  call.validateAdvancedJSON(
    [{ absoluteDate: "2030-01-15T09:30:00+05:30" }],
    [],
  );
  call.validateAdvancedJSON(
    [
      {
        latitude: 37.7,
        longitude: -122.4,
        radius: 100,
        proximity: "enter",
        label: "Home",
      },
    ],
    [],
  );
  call.validateAdvancedJSON([], [{ frequency: "daily", interval: 1 }]);
  call.validateAdvancedJSON(
    [],
    [
      {
        frequency: "weekly",
        interval: 2,
        daysOfWeek: [{ day: 2, week: 1 }],
        count: 4,
      },
    ],
  );
  call.validateAdvancedJSON(
    [],
    [
      {
        frequency: "yearly",
        interval: 1,
        endDate: "2031-12-31T23:59:59Z",
        daysOfMonth: [1, 15],
        calendarIdentifier: "cal",
      },
    ],
  );
  // Unknown extra keys are part of the settled wire contract.
  call.validateAdvancedJSON([{ relativeOffset: -900, futureKey: true }], []);
});

void test("validateAdvancedJSON refuses malformed wire shapes before anything is sent", () => {
  const message = /Nothing was sent or changed/;
  const bad = [
    [null, []],
    [[], null],
    [[null], []],
    [["alarm"], []],
    [[{ relativeOffset: "-900" }], []],
    [[{ absoluteDate: "not-a-date" }], []],
    [[{ absoluteDate: "2030-02-31T12:00:00Z" }], []],
    [[{ absoluteDate: "2030-01-01T24:00:00Z" }], []],
    [[{ absoluteDate: "2030-01-01T12:00:00+24:00" }], []],
    [[{ proximity: 3 }], []],
    [[], [{ interval: 1 }]],
    [[], [{ frequency: "daily" }]],
    [[], [{ frequency: "daily", interval: 1.5 }]],
    [[], [{ frequency: "daily", interval: 1, count: "3" }]],
    [[], [{ frequency: "daily", interval: 1, daysOfWeek: [{ day: 2 }] }]],
    [[], [{ frequency: "daily", interval: 1, daysOfMonth: ["1"] }]],
    [
      [],
      [{ frequency: "daily", interval: 1, endDate: "2031-13-01T00:00:00Z" }],
    ],
  ];
  for (const [alarms, repeats] of bad) {
    assert.throws(
      () => call.validateAdvancedJSON(alarms, repeats),
      message,
      JSON.stringify([alarms, repeats]),
    );
  }
});

void test("the page and server actually serve the tested logic file", () => {
  const index = readFileSync(
    join(root, "BridgeCore", "Web", "index.html"),
    "utf8",
  );
  const logicTag = index.indexOf('<script src="/logic.js"');
  const appTag = index.indexOf('<script src="/app.js"');
  assert.ok(logicTag !== -1, "index.html must load /logic.js");
  assert.ok(appTag !== -1, "index.html must load /app.js");
  assert.ok(logicTag < appTag, "logic.js must load before app.js");
  const server = readFileSync(
    join(root, "BridgeCore", "BridgeServer.swift"),
    "utf8",
  );
  assert.match(
    server,
    /"\/logic\.js":\s*"text\/javascript/,
    "BridgeServer must route and serve /logic.js as JavaScript",
  );
  const app = readFileSync(join(root, "BridgeCore", "Web", "app.js"), "utf8");
  assert.doesNotMatch(
    app,
    /const formatDate =|function validSession|function validateAdvancedJSON/,
    "app.js must use the served ArxLogic copy, not a private duplicate",
  );
});

void test("section labels: names, unknown reasons and malformed input", () => {
  const sections = {
    a: { name: "Alpha" },
    b: { unknownReason: "provider reported no section" },
    c: { name: "Bravo", unknownReason: "both set" },
    d: { name: "" },
    e: "Alpha",
  };
  assert.deepEqual(
    { ...call.sectionLabel(sections, "a") },
    { kind: "named", name: "Alpha" },
  );
  assert.equal(call.sectionLabel(sections, "b").kind, "unknown");
  assert.equal(
    call.sectionLabel(sections, "b").reason,
    "provider reported no section",
  );
  for (const id of ["c", "d", "e", "missing", "toString", "__proto__"]) {
    assert.equal(call.sectionLabel(sections, id).kind, "unknown", id);
  }
  for (const bad of [undefined, null, [], "x", 3]) {
    assert.equal(call.sectionLabel(bad, "a").kind, "unknown");
  }
  assert.equal(call.sectionText(call.sectionLabel(sections, "d")), "Unknown");
  assert.doesNotMatch(logicSource, /No section/i);
});

void test("section choices and grouping keep Unknown separate and rows in order", () => {
  const rows = ["r1", "r2", "r3", "r4", "r5"].map((id) => ({ id }));
  const sections = {
    r1: { name: "Bravo" },
    r2: { name: "Alpha" },
    r3: { unknownReason: "x" },
    r4: { name: "Alpha" },
  };
  // The logic runs in a separate vm realm, so compare plain copies.
  /**
   * @param {unknown} value
   * @returns {unknown}
   */
  const plain = (value) => {
    /** @type {unknown} */
    const copy = JSON.parse(JSON.stringify(value));
    return copy;
  };
  assert.deepEqual(
    plain(call.sectionChoices(rows, sections).map((c) => c.name ?? c.kind)),
    ["Alpha", "Bravo", "unknown"],
  );
  /** @param {ReturnType<typeof call.arrangeBySection>} groups */
  const ids = (groups) =>
    plain(groups.map((g) => [g.title, g.rows.map((r) => r.id)]));
  assert.deepEqual(
    ids(call.arrangeBySection(rows, sections, { kind: "all" }, true)),
    [
      ["Alpha", ["r2", "r4"]],
      ["Bravo", ["r1"]],
      ["Unknown", ["r3", "r5"]],
    ],
  );
  assert.deepEqual(
    ids(call.arrangeBySection(rows, sections, { kind: "all" }, false)),
    [["", ["r1", "r2", "r3", "r4", "r5"]]],
  );
  assert.deepEqual(
    ids(
      call.arrangeBySection(
        rows,
        sections,
        { kind: "named", name: "Alpha" },
        false,
      ),
    ),
    [["", ["r2", "r4"]]],
  );
  assert.deepEqual(
    ids(call.arrangeBySection(rows, sections, { kind: "unknown" }, true)),
    [["Unknown", ["r3", "r5"]]],
  );
});
