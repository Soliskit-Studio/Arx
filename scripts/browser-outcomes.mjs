// Controlled browser failures against fixture data only. No native account access.
import assert from 'node:assert/strict'
import {
  evaluateNumber,
  evaluateRecord,
  evaluateText,
  isRecord
} from './browser-evaluate.mjs'

/**
 * @param {{
 *   evaluate: import("./browser-evaluate.mjs").Evaluate,
 *   until: import("./browser-evaluate.mjs").Until,
 *   screenshot: import("./browser-evaluate.mjs").Screenshot,
 * }} page
 */
export async function checkBrowserOutcomes({ evaluate, until, screenshot }) {
  await evaluate(`window.outcomeFixture = { originalFetch: window.fetch.bind(window), mode: "normal", commands: [] };
    window.fetch = async (path, options) => {
      const fixture = window.outcomeFixture;
      const body = options?.body ? JSON.parse(options.body) : null;
      const reply = (status, error, writeOutcome = "unknown") => new Response(JSON.stringify({ error, writeOutcome }), { status });
      if (path === "/api/mutate") {
        fixture.commands.push(body);
        if (fixture.mode === "lost") throw Error("Fixture dropped response");
        if (fixture.mode === "conflict-refused") return reply(409, "Fixture stale conflict", "refused");
        if (fixture.mode === "committed-unreadable") return reply(409, "Fixture saved but unreadable", "committed");
        if (fixture.mode === "unknown-400") return reply(400, "Fixture unreadable result");
        if (fixture.mode === "unknown-429") return reply(429, "Fixture unreadable result");
        if (["active-denial", "unknown-denial", "html-session", "invalid-session"].includes(fixture.mode)) return reply(403, "Fixture item unavailable");
        if (fixture.mode === "html-denial") return new Response("<html>Denied</html>", {status: 403});
        if (fixture.mode === "refused-400") return reply(400, "Fixture bad fields", "refused");
        if (fixture.mode === "refused-429") return reply(429, "Fixture throttled", "refused");
        if (["off-page", "reload-failure", "failed-switch"].includes(fixture.mode)) {
          return new Response(JSON.stringify({ reminder: { id: "off-page-fixture", listID: body.listID, fields: body.fields } }));
        }
      }
      if (path === "/api/session") {
        if (["unknown-denial", "html-denial"].includes(fixture.mode)) return reply(503, "Fixture session check unavailable");
        if (fixture.mode === "html-session") return new Response("<html>Upstream login</html>");
        if (fixture.mode === "invalid-session") return reply(200, "Upstream unavailable");
        if (fixture.mode === "session-denied") return reply(403, "Fixture session ended");
      }
      if (path === "/api/lists" && fixture.mode === "lists-unavailable") return reply(503, "Fixture lists unavailable");
      if (path === "/api/read" && (fixture.mode === "reload-failure" || (fixture.mode === "failed-switch" && body.listID === fixture.target))) return reply(503, "Fixture read unavailable");
      return fixture.originalFetch(path, options);
    };`)
  /** @param {string} value */
  const mode = (value) =>
    evaluate(`window.outcomeFixture.mode=${JSON.stringify(value)}`)
  const status = () =>
    evaluateText(evaluate, 'document.getElementById("status").textContent')
  const editorError = () =>
    evaluateText(
      evaluate,
      'document.getElementById("editor-error")?.textContent ?? ""'
    )
  const submit = async () => {
    await evaluate('document.getElementById("new").click()')
    await until('!busy && !document.getElementById("editor").hidden')
    await evaluate(
      'document.getElementById("title").value="Outcome fixture";document.getElementById("edit-form").requestSubmit()'
    )
    await until('!busy')
  }
  try {
    // Call the actual API helper with oversized UTF-8 JSON and prove fetch was never reached.
    const sizeResult = await evaluateRecord(
      evaluate,
      `(async () => {
      const before = window.outcomeFixture.commands.length;
      const sessionBefore = { csrf, rights: JSON.stringify(rights) };
      let error;
      try { await api("/api/mutate", { operationID: crypto.randomUUID(), notes: "界".repeat(349526) }); }
      catch (failure) { error = { message: failure.message, outcome: failure.writeOutcome }; }
      return { before, after: window.outcomeFixture.commands.length, error,
        sameSession: csrf === sessionBefore.csrf && JSON.stringify(rights) === sessionBefore.rights };
    })()`
    )
    assert.equal(sizeResult.after, sizeResult.before)
    assert.equal(sizeResult.sameSession, true)
    const sizeError = sizeResult.error
    assert.ok(isRecord(sizeError))
    assert.equal(sizeError.outcome, 'refused')
    assert.equal(typeof sizeError.message, 'string')
    assert.match(String(sizeError.message), /1 MiB/)
    const initial = await evaluateRecord(
      evaluate,
      '({id:listID, heading:document.getElementById("list-title").textContent})'
    )
    await mode('failed-switch')
    await evaluate(
      'window.outcomeFixture.target=lists.find(list=>list.id!==listID).id;[...document.getElementById("lists").children].find(button=>button.textContent===lists.find(list=>list.id===window.outcomeFixture.target).title).click()'
    )
    await until('!busy')
    assert.deepEqual(
      await evaluate(
        '({id:listID, heading:document.getElementById("list-title").textContent})'
      ),
      initial
    )
    await submit()
    assert.equal(
      await evaluate('window.outcomeFixture.commands.at(-1).listID'),
      initial.id
    )
    assert.match(await status(), /not on the page shown/)
    await screenshot('06a-failed-switch-safe-target')

    // A successful switch must not retarget an open editor or its save.
    await mode('normal')
    await evaluate('load({}, "inbox")')
    const switchList = async () => {
      await evaluate(
        `el("lists").querySelector('[data-list-id="weekend"]').click()`
      )
      await until('!busy && listID === "weekend"')
    }
    await evaluate(
      'openEditor(rows.find(row=>row.id==="book"));el("notes").value="Saved in Inbox";el("notes").dispatchEvent(new Event("input",{bubbles:true}))'
    )
    await switchList()
    assert.match(
      await evaluateText(evaluate, 'el("edit-heading").textContent'),
      /Edit reminder in Inbox/
    )
    await evaluate('el("edit-form").requestSubmit()')
    await until('!busy')
    assert.equal(
      await evaluate('window.outcomeFixture.commands.at(-1).listID'),
      'inbox'
    )
    assert.match(await status(), /Change saved in Inbox/)
    assert.equal(await evaluate('el("editor").hidden'), true)
    assert.equal(await evaluate('listID'), 'weekend')
    await evaluate('load({}, "inbox")')
    await evaluate(
      'el("new").click();el("title").value="Inbox draft fixture";el("title").dispatchEvent(new Event("input",{bubbles:true}))'
    )
    await switchList()
    assert.match(
      await evaluateText(evaluate, 'el("edit-heading").textContent'),
      /New reminder in Inbox/
    )
    await evaluate('el("edit-form").requestSubmit()')
    await until('!busy')
    assert.equal(
      await evaluate('window.outcomeFixture.commands.at(-1).listID'),
      'inbox'
    )
    assert.match(await status(), /Change saved in Inbox/)
    assert.equal(await evaluate('el("editor").hidden'), true)
    assert.equal(await evaluate('listID'), 'weekend')
    await evaluate('load({}, "inbox")')

    await mode('lists-unavailable')
    await evaluate('run(start)')
    await until('!busy')
    assert.match(await status(), /could not finish loading/)
    assert.equal(await evaluate('rights !== null'), true)
    await screenshot('06k-lists-failure-status')
    await mode('normal')
    await evaluate('run(start)')
    await until('!busy')

    await evaluate(
      'el("secret").value="wrong-secret-fixture";document.getElementById("pair-form").requestSubmit()'
    )
    await until('!busy')
    assert.match(await status(), /secret was not accepted/)
    assert.equal(
      await evaluate('document.getElementById("workspace").hidden'),
      false
    )
    await screenshot('06j-pair-denied-kept')

    const draftKept = async () => {
      assert.equal(await evaluate('el("editor").hidden'), false)
      assert.equal(
        await evaluateText(evaluate, 'el("notes").value'),
        'unsaved draft text'
      )
    }
    const typeDraft = () =>
      evaluate(
        'el("notes").value="unsaved draft text";el("notes").dispatchEvent(new Event("input",{bubbles:true}))'
      )
    /** @param {string} title */
    const rowID = (title) =>
      evaluateText(
        evaluate,
        `rows.find(row=>row.fields.title===${JSON.stringify(title)}).id`
      )
    /**
     * @param {string} id
     * @param {string} action
     */
    const press = (id, action) =>
      evaluate(
        `el("reminders").querySelector('[data-item-id="${id}"][data-action="${action}"]').click()`
      )
    await evaluate('document.getElementById("new").click()')
    await until('!busy && !document.getElementById("editor").hidden')
    await typeDraft()
    await evaluate('document.getElementById("refresh").click()')
    await until('!busy')
    await draftKept()
    await screenshot('06i-dirty-editor-kept')
    // Completing a reminder keeps the text too, even without a confirmation.
    await press('book', 'complete')
    await until('!busy')
    assert.match(await status(), /Change saved/)
    await draftKept()
    await mode('lost')
    await press('book', 'complete')
    await until('!busy')
    assert.match(await status(), /This reopen may or may not have been saved/)
    await draftKept()
    await mode('normal')
    await press('book', 'complete')
    await until('!busy')
    /** @param {string} title */
    const deleteReminder = async (title) => {
      await press(await rowID(title), 'delete')
      await until('document.querySelector(".dialog-backdrop")')
      await evaluate(
        `el("delete-confirmation").value=${JSON.stringify(title)};document.querySelector(".dialog-backdrop .danger").click()`
      )
      await until('!busy')
      assert.match(await status(), /Change saved/)
    }
    await deleteReminder('Inbox draft fixture')
    await draftKept()
    await evaluate('document.getElementById("cancel-edit").click()')
    // Deleting the reminder being edited closes its editor.
    await submit()
    // An existing reminder's editor keeps its text when another is deleted.
    await press('book', 'edit')
    await until('!busy && !document.getElementById("editor").hidden')
    await typeDraft()
    await deleteReminder('Outcome fixture')
    await draftKept()
    await evaluate('document.getElementById("cancel-edit").click()')
    await submit()
    await press(await rowID('Outcome fixture'), 'edit')
    await until('!busy && !document.getElementById("editor").hidden')
    await typeDraft()
    await deleteReminder('Outcome fixture')
    assert.equal(await evaluate('el("editor").hidden'), true)

    await evaluate('document.getElementById("new").click()')
    await until('!busy && !document.getElementById("editor").hidden')
    await evaluate('document.getElementById("refresh").click()')
    await until('!busy')
    assert.equal(
      await evaluate('document.getElementById("editor").hidden'),
      true
    )

    await mode('lost')
    await submit()
    assert.match(await status(), /may or may not have been saved/)
    // An unconfirmed save keeps the typed text, and Save cannot send it again.
    const sentCount = () =>
      evaluateNumber(evaluate, 'window.outcomeFixture.commands.length')
    const sent = await sentCount()
    const textKept = async () => {
      assert.equal(await evaluate('el("editor").hidden'), false)
      assert.equal(
        await evaluateText(evaluate, 'el("title").value'),
        'Outcome fixture'
      )
      assert.equal(await evaluate('el("save").disabled'), true)
      assert.match(await editorError(), /text is still here and Save is off/)
    }
    await textKept()
    await evaluate('el("edit-form").requestSubmit()')
    await until('!busy')
    assert.equal(await sentCount(), sent)
    await screenshot('06b-lost-write-warning')
    await mode('normal')
    await evaluate('document.getElementById("refresh").click()')
    await until('!busy')
    assert.match(await status(), /did not confirm.*Check Reminders/)
    await textKept()
    // A new editor can save again.
    await evaluate('document.getElementById("new").click()')
    await until('!busy && !document.getElementById("editor").hidden')
    assert.equal(await evaluate('el("save").disabled'), false)
    assert.equal(await editorError(), '')
    const unresolved = await evaluate('JSON.stringify(uncertainWrites)')
    await mode('conflict-refused')
    await submit()
    // Refused writes keep the editor open and report inside it (#24).
    assert.match(await editorError(), /Nothing was changed/)
    assert.equal(await evaluate('JSON.stringify(uncertainWrites)'), unresolved)
    await screenshot('06g-conflict-refused')
    await mode('committed-unreadable')
    await submit()
    assert.match(
      await status(),
      /Change saved, but the result could not be reloaded/
    )
    assert.equal(await evaluate('JSON.stringify(uncertainWrites)'), unresolved)
    await screenshot('06h-committed-unreadable')
    /** @param {string} failure */
    const addsUnknown = async (failure) => {
      await mode(failure)
      const before = await evaluateNumber(evaluate, 'uncertainWrites.length')
      await submit()
      assert.match(await status(), /may or may not have been saved/)
      assert.equal(await evaluate('uncertainWrites.length'), before + 1)
    }
    await addsUnknown('unknown-400')
    await addsUnknown('unknown-429')
    const currentUnresolved = await evaluate('JSON.stringify(uncertainWrites)')
    /** @param {string} next */
    const retainsUnresolved = async (next) => {
      await mode(next)
      await submit()
      assert.equal(
        await evaluate('JSON.stringify(uncertainWrites)'),
        currentUnresolved
      )
      await mode('normal')
      await evaluate('document.getElementById("refresh").click()')
      await until('!busy')
      assert.equal(
        await evaluate('JSON.stringify(uncertainWrites)'),
        currentUnresolved
      )
      assert.match(await status(), /Unresolved writes:.*did not confirm/)
    }
    await retainsUnresolved('off-page')
    await retainsUnresolved('refused-400')
    await retainsUnresolved('refused-429')
    const beforeNextLost = await evaluateNumber(
      evaluate,
      'uncertainWrites.length'
    )
    await mode('lost')
    await submit()
    assert.equal(await evaluate('uncertainWrites.length'), beforeNextLost + 1)

    await mode('reload-failure')
    await submit()
    assert.match(
      await status(),
      /Change saved, but the list could not be reloaded/
    )

    await mode('off-page')
    await submit()
    assert.match(await status(), /not on the page shown/)
    await screenshot('06c-off-page-saved')

    await mode('active-denial')
    await submit()
    assert.equal(
      await evaluate('document.getElementById("pairing").hidden'),
      true
    )
    assert.match(await status(), /no longer available to this client/)

    /** @param {string} failure */
    const clearsUnverified = async (failure) => {
      await mode(failure)
      await submit()
      assert.equal(
        await evaluate('document.getElementById("workspace").hidden'),
        true
      )
      assert.equal(
        await evaluate('document.getElementById("reminders").textContent'),
        ''
      )
      assert.match(await status(), /Access could not be verified/)
      assert.equal(
        await evaluate(
          'el("title").value+el("notes").value+el("advanced-warning").textContent'
        ),
        ''
      )
      assert.equal(
        await evaluate('el("list-title").textContent'),
        'Choose a list'
      )
      await screenshot(`06d-${failure}-cleared`)
      await mode('normal')
      await evaluate('run(refresh)')
      await until('!busy && !document.getElementById("workspace").hidden')
      await evaluate(
        '[...document.getElementById("lists").children].find(button=>button.textContent==="Inbox").click()'
      )
      await until('!busy && rows.some(row=>row.id==="book")')
    }
    await clearsUnverified('unknown-denial')
    await clearsUnverified('html-session')
    await clearsUnverified('invalid-session')
    await clearsUnverified('html-denial')

    await mode('unknown-denial')
    await evaluate('(async () => { await checkSession(); })()')
    assert.match(await status(), /Fixture session check unavailable/)
    assert.equal(
      await evaluate('document.getElementById("workspace").hidden'),
      false
    )
    await screenshot('06l-session-check-unknown')
    await mode('session-denied')
    await evaluate('(async () => { await checkSession(); })()')
    assert.match(await status(), /Session ended/)
    assert.equal(
      await evaluate('document.getElementById("workspace").hidden'),
      true
    )
    await screenshot('06m-session-check-ended')
    await mode('normal')
    await evaluate('run(start)')
    await until('!busy')
  } finally {
    await evaluate(
      'window.fetch=window.outcomeFixture.originalFetch;delete window.outcomeFixture'
    )
  }
  await evaluate('run(refresh)')
  await until('!busy && !document.getElementById("workspace").hidden')
  await evaluate(
    '[...document.getElementById("lists").children].find(button=>button.textContent==="Inbox").click()'
  )
  await until('!busy && rows.some(row=>row.id==="book")')
  /** @type {unknown} */
  const ariaParsed = JSON.parse(
    String(
      await evaluate(
        'JSON.stringify([...document.getElementById("lists").children].map((button) => ({ selected: button.classList.contains("selected"), current: button.getAttribute("aria-current") })))'
      )
    )
  )
  assert.ok(Array.isArray(ariaParsed) && ariaParsed.length > 1)
  const ariaStates = ariaParsed.map((entry) => {
    assert.ok(isRecord(entry))
    return {
      selected: entry.selected === true,
      current: typeof entry.current === 'string' ? entry.current : null
    }
  })
  assert.equal(ariaStates.filter((state) => state.current === 'true').length, 1)
  assert.ok(
    ariaStates.every((state) => state.selected === (state.current === 'true'))
  )
}
