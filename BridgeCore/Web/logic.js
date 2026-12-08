"use strict";
// Pure wire-shape and date logic shared by the page and the Node test runner.
// The served file is the same file node --test loads, so tests cover the code
// the browser actually runs. Keep this file free of DOM, network and timers.
// The IIFE keeps the helpers out of the global lexical scope: app.js is a
// separate classic script and redeclares these names from ArxLogic.
(() => {
  /** @param {DateParts} d */
  const formatDate = (d) =>
    [
      String(d.year).padStart(4, "0"),
      String(d.month).padStart(2, "0"),
      String(d.day).padStart(2, "0"),
    ].join("-");
  /** @param {Partial<TimeParts>} d */
  const formatTime = (d) =>
    d.hour === undefined
      ? ""
      : [
          String(d.hour).padStart(2, "0"),
          String(d.minute).padStart(2, "0"),
        ].join(":");
  /**
   * @param {unknown} value
   * @returns {value is Record<string, unknown>}
   */
  const isRecord = (value) =>
    value !== null && typeof value === "object" && !Array.isArray(value);
  /**
   * @param {unknown} state
   * @returns {boolean}
   */
  function validSession(state) {
    if (typeof state !== "object" || state === null) {
      return false;
    }
    /** @type {unknown} */
    const csrf = Reflect.get(state, "csrf");
    /** @type {unknown} */
    const rights = Reflect.get(state, "rights");
    if (typeof rights !== "object" || rights === null) {
      return false;
    }
    /** @type {unknown} */
    const rightLists = Reflect.get(rights, "lists");
    return (
      typeof csrf === "string" &&
      csrf.length > 0 &&
      Array.isArray(rightLists) &&
      rightLists.every((id) => typeof id === "string") &&
      ["read", "manage", "delete"].every(
        (key) => typeof Reflect.get(rights, key) === "boolean",
      )
    );
  }
  // Validate wire shapes before sending, not native recurrence semantics or ranges.
  // An unidentifiable malformed wire replay must still keep the server's unknown outcome.
  /**
   * @param {unknown} alarms
   * @param {unknown} repeats
   * @returns {void}
   */
  function validateAdvancedJSON(alarms, repeats) {
    /** @type {(v: unknown) => v is Record<string, unknown>} */
    const object = isRecord;
    /** @type {(v: unknown) => boolean} */
    const number = (v) => typeof v === "number" && Number.isFinite(v);
    /** @type {(v: unknown) => boolean} */
    const integer = (v) => Number.isSafeInteger(v);
    /** @type {(v: unknown) => v is string} */
    const string = (v) => typeof v === "string";
    /** @type {(v: unknown) => boolean} */
    const date = (v) => {
      if (!string(v)) {
        return false;
      }
      const parts =
        /^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2}):(\d{2})(Z|[+-](\d{2}):(\d{2}))$/.exec(
          v,
        );
      return (
        parts !== null &&
        Number.isFinite(Date.parse(v)) &&
        Number(parts[2]) < 24 &&
        Number(parts[3]) < 60 &&
        Number(parts[4]) < 60 &&
        (parts[5] === "Z" ||
          (Number(parts[6]) < 24 && Number(parts[7]) < 60)) &&
        new Date(parts[1]).toISOString().startsWith(parts[1])
      );
    };
    /**
     * @param {unknown} v
     * @param {(v: unknown) => boolean} check
     */
    const optional = (v, check) => v === undefined || v === null || check(v);
    /** @param {unknown} v */
    const validAlarm = (v) =>
      object(v) &&
      ["relativeOffset", "latitude", "longitude", "radius"].every((k) =>
        optional(v[k], number),
      ) &&
      ["proximity", "label"].every((k) => optional(v[k], string)) &&
      optional(v.absoluteDate, date);
    /** @param {unknown} v */
    const validRepeat = (v) =>
      object(v) &&
      string(v.frequency) &&
      integer(v.interval) &&
      ["count", "firstDayOfWeek"].every((k) => optional(v[k], integer)) &&
      optional(v.calendarIdentifier, string) &&
      optional(v.endDate, date) &&
      [
        "daysOfMonth",
        "monthsOfYear",
        "weeksOfYear",
        "daysOfYear",
        "positions",
      ].every((k) =>
        optional(v[k], (a) => Array.isArray(a) && a.every(integer)),
      ) &&
      optional(
        v.daysOfWeek,
        (a) =>
          Array.isArray(a) &&
          a.every(
            (/** @type {unknown} */ d) =>
              object(d) && integer(d.day) && integer(d.week),
          ),
      );
    if (
      !Array.isArray(alarms) ||
      !Array.isArray(repeats) ||
      !alarms.every(validAlarm) ||
      !repeats.every(validRepeat)
    ) {
      throw Error(
        "Check the alarm and repeat JSON field types and required keys. Nothing was sent or changed.",
      );
    }
  }
  // Section labels are read-only and arrive beside the reminders, keyed by id.
  // Anything that is not exactly a name or an unknown reason, or is missing, is
  // Unknown, and a lookup that failed is never shown as an empty answer.
  const UNKNOWN_TEXT = "Unknown";
  /**
   * @param {string} a
   * @param {string} b
   * @returns {number}
   */
  const compareText = (a, b) => {
    if (a < b) {
      return -1;
    }
    return a > b ? 1 : 0;
  };
  /**
   * @param {unknown} sections
   * @param {string} id
   * @returns {SectionLabel}
   */
  function sectionLabel(sections, id) {
    /** @type {unknown} */
    const raw =
      sections !== null &&
      typeof sections === "object" &&
      !Array.isArray(sections)
        ? Object.getOwnPropertyDescriptor(sections, id)?.value
        : undefined;
    /** @type {unknown} */
    const name = isRecord(raw) ? raw.name : undefined;
    /** @type {unknown} */
    const reason = isRecord(raw) ? raw.unknownReason : undefined;
    const hasName = typeof name === "string" && name.length > 0;
    const hasReason = typeof reason === "string";
    if (hasName && !hasReason) {
      return { kind: "named", name };
    }
    return {
      kind: "unknown",
      reason: hasReason && !hasName ? reason : "",
    };
  }
  /** @param {SectionLabel} label */
  function sectionText(label) {
    return label.kind === "named" ? label.name : UNKNOWN_TEXT;
  }
  // Distinct filter choices for the rows on this page: every named section by
  // name, then Unknown when any row has one.
  /**
   * @param {RowId[]} rows
   * @param {unknown} sections
   * @returns {SectionFilter[]}
   */
  function sectionChoices(rows, sections) {
    /** @type {Set<string>} */
    const names = new Set();
    let unknown = false;
    for (const row of rows) {
      const label = sectionLabel(sections, row.id);
      if (label.kind === "named") {
        names.add(label.name);
      } else {
        unknown = true;
      }
    }
    /** @type {SectionFilter[]} */
    const choices = [...names]
      .sort(compareText)
      .map((name) => ({ kind: "named", name }));
    if (unknown) {
      choices.push({ kind: "unknown" });
    }
    return choices;
  }
  /**
   * @param {SectionLabel} label
   * @param {SectionFilter | null | undefined} filter
   * @returns {boolean}
   */
  function matchesFilter(label, filter) {
    if (!filter || filter.kind === "all") {
      return true;
    }
    if (filter.kind === "unknown") {
      return label.kind === "unknown";
    }
    return label.kind === "named" && label.name === filter.name;
  }
  // Groups keep the server's row order inside each group. Named groups come
  // first by name, Unknown last. grouped=false returns one group in row order.
  /**
   * @param {RowId[]} rows
   * @param {unknown} sections
   * @param {SectionFilter | null | undefined} filter
   * @param {boolean} grouped
   * @returns {SectionGroup[]}
   */
  function arrangeBySection(rows, sections, filter, grouped) {
    /** @type {{ row: RowId, label: SectionLabel }[]} */
    const kept = [];
    for (const row of rows) {
      const label = sectionLabel(sections, row.id);
      if (matchesFilter(label, filter)) {
        kept.push({ row, label });
      }
    }
    if (!grouped) {
      return [{ title: "", label: null, rows: kept.map((k) => k.row) }];
    }
    /** @type {Map<string, SectionGroup & { label: SectionLabel }>} */
    const groups = new Map();
    for (const { row, label } of kept) {
      const key = label.kind === "named" ? `n:${label.name}` : "u";
      let group = groups.get(key);
      if (group === undefined) {
        group = { title: sectionText(label), label, rows: [] };
        groups.set(key, group);
      }
      group.rows.push(row);
    }
    return [...groups.values()].sort((a, b) => {
      if (a.label.kind !== b.label.kind) {
        return a.label.kind === "named" ? -1 : 1;
      }
      return compareText(a.title, b.title);
    });
  }
  Object.assign(globalThis, {
    ArxLogic: {
      formatDate,
      formatTime,
      validSession,
      validateAdvancedJSON,
      sectionLabel,
      sectionText,
      sectionChoices,
      arrangeBySection,
    },
  });
})();
