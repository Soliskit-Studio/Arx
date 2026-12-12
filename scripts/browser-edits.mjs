// Synthetic browser regressions using the real fixture service. No native data.
import assert from "node:assert/strict";
import { evaluateRecord, evaluateText, isRecord } from "./browser-evaluate.mjs";

/**
 * @param {{
 *   evaluate: import("./browser-evaluate.mjs").Evaluate,
 *   until: import("./browser-evaluate.mjs").Until,
 *   screenshot: import("./browser-evaluate.mjs").Screenshot,
 * }} page
 */
export async function checkBrowserEdits({ evaluate, until, screenshot }) {
  await evaluate(`window.editFixture = { fetch: window.fetch.bind(window), commands: [] };
    window.fetch = (path, options) => {
      if (path === "/api/mutate") window.editFixture.commands.push(JSON.parse(options.body));
      return window.editFixture.fetch(path, options);
    };`);
  /** @param {string} source */
  const submit = async (source) => {
    await evaluate(`${source};el("edit-form").requestSubmit()`);
    await until("!busy");
  };
  try {
    // Leave real values in the date/time controls before the edit below:
    // WebKit keeps a programmatically cleared date/time control invalid,
    // and saving an undated reminder must survive that engine state.
    await evaluate(`(async () => {
      await load({}, "inbox");
      openEditor(null);
      el("due-date").value = "2027-01-15";
      el("due-time").value = "09:00";
      el("cancel-edit").click();
    })()`);
    await evaluate(`(async () => {
      const value = await api("/api/mutate", { operationID: crypto.randomUUID(), action: "create", listID: "inbox",
        fields: { title: "Line one\\nLine two", location: "Room\\nB", notes: "first\\r\\nsecond",
          priority: 0, completed: false, alarms: [], repeats: [] } });
      window.editFixture.original = value.reminder;
      await load({}, "inbox"); openEditor(value.reminder);
    })()`);
    await submit('el("priority").value="5"');
    const preserved = await evaluateRecord(
      evaluate,
      "window.editFixture.commands.at(-1).fields",
    );
    assert.equal(preserved.title, "Line one\nLine two");
    assert.equal(preserved.location, "Room\nB");
    assert.equal(preserved.notes, "first\r\nsecond");
    assert.equal(preserved.priority, 5);
    await screenshot("05c-untouched-text-preserved");
    await evaluate(
      "openEditor(rows.find(row=>row.id===window.editFixture.original.id))",
    );
    const before = await evaluateRecord(
      evaluate,
      "({count:window.editFixture.commands.length,unknown:JSON.stringify(uncertainWrites)})",
    );
    /** @type {[string, string][]} */
    const malformed = [
      ['[{"relativeOffset":"-900"}]', "[]"],
      ["[]", '[{"frequency":"daily"}]'],
      ["[null]", "[]"],
      ["[]", '[{"frequency":"daily","interval":1,"daysOfWeek":[{"day":2}]}]'],
      ['[{"absoluteDate":"not-a-date"}]', "[]"],
      ['[{"absoluteDate":"2030-02-31T12:00:00Z"}]', "[]"],
      ['[{"absoluteDate":"2030-01-01T24:00:00Z"}]', "[]"],
      ["[]", '[{"frequency":"daily","interval":1,"count":"3"}]'],
    ];
    /** @param {[string, string]} fields */
    const checkMalformed = async ([alarms, repeats]) => {
      await submit(
        `el("alarms").value=${JSON.stringify(alarms)};el("repeats").value=${JSON.stringify(repeats)}`,
      );
      assert.match(
        await evaluateText(evaluate, 'el("status").textContent'),
        /Nothing was sent or changed/,
      );
      assert.deepEqual(
        await evaluate(
          "({count:window.editFixture.commands.length,unknown:JSON.stringify(uncertainWrites)})",
        ),
        before,
      );
    };
    // Sequential saves deliberately exercise the same still-open editor.
    await malformed.reduce(
      (prior, value) => prior.then(() => checkMalformed(value)),
      Promise.resolve(),
    );
    await screenshot("05d-malformed-json-not-sent");
    // A time without its date is refused before sending and keeps the editor.
    // The status is cleared before each refusal so the fresh refusal text
    // proves the submit actually dispatched; leftover text cannot pass it.
    await submit(
      'el("status").textContent="";el("due-date").value="";el("due-time").value="09:00"',
    );
    assert.match(
      await evaluateText(evaluate, 'el("status").textContent'),
      /A time needs its date/,
    );
    assert.deepEqual(
      await evaluate(
        '({count:window.editFixture.commands.length,unknown:JSON.stringify(uncertainWrites),editorOpen:!el("editor").hidden})',
      ),
      { ...before, editorOpen: true },
    );
    // Direct programmatic clears leave WebKit's form validity stale and
    // silently block later submits. Reopening through the product path
    // re-asserts the empty controls, the verified restore, so the next
    // refusal and the final save really dispatch.
    await evaluate(
      "openEditor(rows.find(row=>row.id===window.editFixture.original.id))",
    );
    await submit(
      'el("status").textContent="";el("start-date").value="";el("start-time").value="17:30"',
    );
    assert.match(
      await evaluateText(evaluate, 'el("status").textContent'),
      /A time needs its date/,
    );
    assert.equal(
      await evaluate("window.editFixture.commands.length"),
      before.count,
    );
    await evaluate(
      "openEditor(rows.find(row=>row.id===window.editFixture.original.id))",
    );
    await submit(
      'el("alarms").value=\'[ {"relativeOffset":-900} ]\';el("repeats").value=\'[ {"frequency":"daily","interval":1} ]\';el("title").value="Changed text fixture";el("notes").value="";el("location").value=""',
    );
    const changed = await evaluateRecord(
      evaluate,
      "window.editFixture.commands.at(-1).fields",
    );
    assert.equal(changed.title, "Changed text fixture");
    assert.equal(changed.notes, undefined);
    assert.equal(changed.location, undefined);
    const { alarms, repeats } = changed;
    assert.ok(Array.isArray(alarms) && Array.isArray(repeats));
    /** @type {unknown} */
    const firstAlarm = alarms[0];
    /** @type {unknown} */
    const firstRepeat = repeats[0];
    assert.ok(isRecord(firstAlarm) && isRecord(firstRepeat));
    assert.equal(firstAlarm.relativeOffset, -900);
    assert.equal(firstRepeat.interval, 1);
    // Editing one date's time keeps that date's own time zone while the
    // Time zone field is untouched.
    await evaluate(`(async () => {
      const created = await api("/api/mutate", { operationID: crypto.randomUUID(), action: "create", listID: "inbox",
        fields: { title: "Zoned fixture", notes: "", priority: 0, completed: false, alarms: [], repeats: [],
          start: { year: 2027, month: 1, day: 15, hour: 9, minute: 0, timeZone: "America/New_York" },
          due: { year: 2027, month: 1, day: 16, hour: 10, minute: 0, timeZone: "America/Los_Angeles" } } });
      window.editFixture.zoned = created.reminder;
      await load({}, "inbox");
      openEditor(created.reminder);
    })()`);
    await submit('el("start-time").value="11:30"');
    const zoned = await evaluateRecord(
      evaluate,
      "window.editFixture.commands.at(-1).fields",
    );
    const zonedStart = zoned.start;
    const zonedDue = zoned.due;
    assert.ok(isRecord(zonedStart) && isRecord(zonedDue));
    assert.equal(zonedStart.hour, 11);
    assert.equal(zonedStart.timeZone, "America/New_York");
    assert.equal(zonedDue.timeZone, "America/Los_Angeles");
    // A touched Time zone field still applies to an edited date.
    await evaluate(`(async () => {
      await load({}, "inbox");
      openEditor(rows.find((row) => row.id === window.editFixture.zoned.id));
    })()`);
    await submit(
      'el("timezone").value="Europe/London";el("timezone").dispatchEvent(new Event("input",{bubbles:true}));el("start-time").value="12:30"',
    );
    const retouched = await evaluateRecord(
      evaluate,
      "window.editFixture.commands.at(-1).fields",
    );
    const retouchedStart = retouched.start;
    assert.ok(isRecord(retouchedStart));
    assert.equal(retouchedStart.timeZone, "Europe/London");
    // An all-day date gains its first time in the displayed zone, while an
    // already timed floating date stays floating if its time is edited.
    await evaluate(`(async () => {
      const created = await api("/api/mutate", { operationID: crypto.randomUUID(), action: "create", listID: "inbox",
        fields: { title: "All-day fixture", priority: 0, completed: false, alarms: [], repeats: [],
          start: { year: 2027, month: 1, day: 15, hour: 9, minute: 0 },
          due: { year: 2027, month: 1, day: 16 } } });
      await load({}, "inbox");
      openEditor(created.reminder);
    })()`);
    const displayedZone = await evaluateText(evaluate, 'el("timezone").value');
    assert.notEqual(displayedZone, "");
    await submit('el("start-time").value="11:30";el("due-time").value="12:45"');
    const firstTime = await evaluateRecord(
      evaluate,
      "window.editFixture.commands.at(-1).fields",
    );
    assert.deepEqual(firstTime.due, {
      year: 2027,
      month: 1,
      day: 16,
      hour: 12,
      minute: 45,
      timeZone: displayedZone,
    });
    assert.deepEqual(firstTime.start, {
      year: 2027,
      month: 1,
      day: 15,
      hour: 11,
      minute: 30,
    });
    // Remove the final five rows between loading page one and following Next.
    await evaluate(`(async () => {
      await load({}, "pages");
      const tail = await api("/api/read", { listID, after: nextPage });
      await tail.items.reduce((prior, item) => prior.then(() => api("/api/mutate", {
        operationID: crypto.randomUUID(), action: "delete", listID, itemID: item.id,
        base: item, confirmation: item.fields.title })), Promise.resolve());
      el("next").click();
    })()`);
    await until("!busy && rows.length===100");
    assert.doesNotMatch(
      await evaluateText(evaluate, 'el("reminders").textContent'),
      /This list has no reminders/,
    );
    await screenshot("05e-deleted-tail-recovers");
    await evaluate('load({}, "inbox")');
  } finally {
    await evaluate(
      "window.fetch=window.editFixture.fetch;delete window.editFixture;",
    );
  }
}
