// Fixture-only HTTPS/browser qualification. No real Reminders or tunnel account.
import { spawn, execFileSync } from "node:child_process";
import {
  mkdtempSync,
  readFileSync,
  writeFileSync,
  existsSync,
  mkdirSync,
  rmSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import https from "node:https";
import http from "node:http";
import assert from "node:assert/strict";
import { evaluateRecord, evaluateText, isRecord } from "./browser-evaluate.mjs";
import { checkBrowserOutcomes } from "./browser-outcomes.mjs";
import { checkBrowserEdits } from "./browser-edits.mjs";
import { checkBrowserInput } from "./browser-input.mjs";
import { startupDiagnostics } from "./browser-startup.mjs";
const temporary = mkdtempSync(join(tmpdir(), "arx-fixture-"));
const evidence = resolve(process.argv[3] || "browser-evidence");
mkdirSync(evidence, { recursive: true });
const chrome =
  process.env.CHROME_PATH ||
  (process.platform === "darwin"
    ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    : "/usr/bin/chromium");
/** @typedef {import("node:child_process").ChildProcess} ChildProcess */
/** @type {https.Server | undefined} */
let proxy;
/** @type {ChildProcess | undefined} */
let browser;
/** @type {ChildProcess | undefined} */
let server;
/** @type {WebSocket | undefined} */
let ws;
/** @type {import("./browser-evaluate.mjs").Send | undefined} */
let send;
/** @type {unknown} */
let primaryError;
/** @type {unknown} */
let cleanupError;
let logs = "";
// Browser-side errors surface in failure.txt; the fixture server logs only at
// critical level, so a page error is otherwise invisible in the evidence.
let browserLog = "";
/** @type {ReturnType<typeof startupDiagnostics> | undefined} */
let startup;
/** @param {number} ms */
const wait = (ms) =>
  new Promise((done) => {
    setTimeout(done, ms);
  });
/**
 * Parses one DevTools protocol message.
 * @param {unknown} data
 * @returns {Record<string, unknown>}
 */
const parseMessage = (data) => {
  assert.equal(typeof data, "string");
  /** @type {unknown} */
  const parsed = JSON.parse(String(data));
  assert.ok(isRecord(parsed));
  return parsed;
};
/**
 * @param {unknown} value
 * @param {string} key
 * @returns {unknown}
 */
const read = (value, key) => (isRecord(value) ? value[key] : undefined);
/**
 * @param {() => unknown} check
 * @param {number} [attempts]
 * @returns {Promise<boolean>}
 */
const poll = async (check, attempts = 100) => {
  if (await check()) {
    return true;
  }
  if (attempts <= 1) {
    return false;
  }
  await wait(100);
  return poll(check, attempts - 1);
};
/** @param {ChildProcess} child */
const exited = (child) => child.exitCode !== null || child.signalCode !== null;
/**
 * @param {ChildProcess} child
 * @param {number} milliseconds
 * @returns {Promise<boolean>}
 */
const waitForExit = (child, milliseconds) =>
  new Promise((resolveExit) => {
    if (exited(child)) {
      resolveExit(true);
      return;
    }
    const pendingTimer = {
      id: /** @type {NodeJS.Timeout | undefined} */ (undefined),
    };
    /** @type {() => void} */
    let onExit = () => undefined;
    /** @param {boolean} didExit */
    const finish = (didExit) => {
      clearTimeout(pendingTimer.id);
      child.removeListener("exit", onExit);
      resolveExit(didExit);
    };
    onExit = () => {
      finish(true);
    };
    pendingTimer.id = setTimeout(() => {
      finish(false);
    }, milliseconds);
    child.once("exit", onExit);
  });
/**
 * @param {ChildProcess | undefined} child
 * @param {boolean} [allowGracefulExit]
 */
const stopChild = async (child, allowGracefulExit = false) => {
  if (!child || child.pid === undefined || exited(child)) {
    return;
  }
  if (allowGracefulExit && (await waitForExit(child, 3000))) {
    return;
  }
  child.kill("SIGTERM");
  if (await waitForExit(child, 3000)) {
    return;
  }
  child.kill("SIGKILL");
  if (!(await waitForExit(child, 3000))) {
    throw Error("Fixture child did not exit after SIGKILL");
  }
};
/** @param {import("./browser-evaluate.mjs").Send} sendCommand */
const requestBrowserClose = (sendCommand) =>
  new Promise((resolveClose) => {
    const timer = setTimeout(resolveClose, 3000);
    sendCommand("Browser.close", {}).then(
      () => {
        clearTimeout(timer);
        resolveClose(undefined);
      },
      () => {
        clearTimeout(timer);
        resolveClose(undefined);
      },
    );
  });
try {
  execFileSync(
    "openssl",
    [
      "req",
      "-x509",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-keyout",
      join(temporary, "key.pem"),
      "-out",
      join(temporary, "cert.pem"),
      "-days",
      "1",
      "-subj",
      "/CN=bridge.example.test",
      "-addext",
      "subjectAltName=DNS:bridge.example.test",
    ],
    { stdio: "ignore" },
  );
  const binary = resolve(process.argv[2]);
  const fixtureServer = spawn(
    binary,
    ["https://bridge.example.test:19443", temporary, "18766"],
    { stdio: ["ignore", "pipe", "pipe"] },
  );
  server = fixtureServer;
  fixtureServer.stdout.on("data", (/** @type {Buffer} */ x) => {
    logs += x.toString();
  });
  fixtureServer.stderr.on("data", (/** @type {Buffer} */ x) => {
    logs += x.toString();
  });
  await poll(() => {
    if (fixtureServer.exitCode !== null) {
      throw Error(`Fixture process exited: ${logs}`);
    }
    return existsSync(join(temporary, "ready"));
  });
  const secret = readFileSync(join(temporary, "pairing"), "utf8");
  const fixtureProxy = https.createServer(
    {
      key: readFileSync(join(temporary, "key.pem")),
      cert: readFileSync(join(temporary, "cert.pem")),
    },
    (req, res) => {
      const headers = {
        ...req.headers,
        host: "bridge.example.test:19443",
        "x-forwarded-proto": "https",
      };
      const upstream = http.request(
        {
          hostname: "127.0.0.1",
          port: 18766,
          path: req.url,
          method: req.method,
          headers,
        },
        (r) => {
          res.writeHead(r.statusCode ?? 502, r.headers);
          r.pipe(res);
        },
      );
      upstream.on("error", () => {
        res.writeHead(503);
        res.end("{}");
      });
      req.pipe(upstream);
    },
  );
  proxy = fixtureProxy;
  await new Promise((listening) => {
    fixtureProxy.listen(19443, "127.0.0.1", () => {
      listening(undefined);
    });
  });
  const diagnostics = startupDiagnostics(chrome, temporary);
  startup = diagnostics;
  diagnostics.mark("spawn-request");
  const chromeProcess = spawn(
    chrome,
    [
      "--headless=new",
      "--no-sandbox",
      "--ignore-certificate-errors",
      "--no-proxy-server",
      "--host-resolver-rules=MAP bridge.example.test 127.0.0.1",
      "--remote-debugging-port=0",
      `--user-data-dir=${join(temporary, "chrome")}`,
      "about:blank",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  browser = chromeProcess;
  /** @type {{ launchError: Error | undefined, exitStatus: { code: number | null, signal: NodeJS.Signals | null } | undefined }} */
  const outcome = { launchError: undefined, exitStatus: undefined };
  // Read through a function so the checks below see updates made by the
  // process listeners instead of the values at the time of the first check.
  const current = () => ({ ...outcome });
  let chromeStderr = Buffer.alloc(0);
  chromeProcess.on("spawn", () => {
    diagnostics.mark("spawn");
  });
  chromeProcess.on("error", (error) => {
    diagnostics.mark("launch-error");
    outcome.launchError = error;
  });
  chromeProcess.on("exit", (code, signal) => {
    diagnostics.mark("exit", { code, signal });
    outcome.exitStatus = { code, signal };
  });
  chromeProcess.stderr.on("data", (/** @type {Buffer} */ chunk) => {
    chromeStderr = Buffer.concat([chromeStderr, chunk]).subarray(-8192);
  });
  /** @param {string} reason */
  const startupFailure = (reason) =>
    Error(
      `Fixture Chrome ${reason}; launch error: ${current().launchError?.message || "none"}; exit: ${JSON.stringify(current().exitStatus ?? null)}; stderr (latest 8 KiB):\n${chromeStderr.toString("utf8")}`,
    );
  const active = join(temporary, "chrome", "DevToolsActivePort");
  // Chrome cold starts on hosted runners have been observed between ~4s and
  // past the original 10s window with identical code and runner images, so
  // the readiness window is 30s. Every assertion after startup is unchanged.
  await poll(() => {
    if (current().launchError) {
      throw startupFailure("launch failed");
    }
    if (current().exitStatus) {
      throw startupFailure("exited before readiness");
    }
    return existsSync(active);
  }, 300);
  if (current().launchError) {
    throw startupFailure("launch failed");
  }
  if (current().exitStatus) {
    throw startupFailure("exited before readiness");
  }
  if (!existsSync(active)) {
    diagnostics.mark("readiness-timeout", {
      debuggingFile: false,
      connectionAnswered: false,
    });
    throw startupFailure("readiness timed out");
  }
  diagnostics.mark("debugging-file", { debuggingFile: true });
  const port = readFileSync(active, "utf8").split("\n")[0];
  const targetResponse = await fetch(`http://127.0.0.1:${port}/json/list`);
  /** @type {unknown} */
  const targets = await targetResponse.json();
  diagnostics.mark("debugging-connection", { connectionAnswered: true });
  assert.ok(Array.isArray(targets));
  const pageTarget = targets
    .filter((/** @type {unknown} */ t) => isRecord(t))
    .find((/** @type {Record<string, unknown>} */ t) => t.type === "page");
  assert.ok(pageTarget);
  const socketUrl = pageTarget.webSocketDebuggerUrl;
  assert.equal(typeof socketUrl, "string");
  const socket = new WebSocket(String(socketUrl));
  ws = socket;
  await new Promise((opened, reject) => {
    socket.addEventListener(
      "open",
      () => {
        opened(undefined);
      },
      { once: true },
    );
    socket.addEventListener(
      "error",
      () => {
        reject(new Error("The browser debugging connection failed to open."));
      },
      { once: true },
    );
  });
  let serial = 0;
  /** @type {Map<number, { r: (value: unknown) => void, j: (error: Error) => void }>} */
  const pending = new Map();
  socket.addEventListener("message", (event) => {
    const m = parseMessage(event.data);
    const id = m.id;
    if (typeof id === "number" && id !== 0 && pending.has(id)) {
      const waiting = pending.get(id);
      pending.delete(id);
      if (m.error) {
        waiting?.j(Error(JSON.stringify(m.error)));
      } else {
        waiting?.r(m.result);
      }
    } else if (m.method === "Runtime.exceptionThrown") {
      const details = read(m.params, "exceptionDetails");
      browserLog += `exception: ${String(read(read(details, "exception"), "description") || read(details, "text"))}\n`;
    } else if (
      m.method === "Runtime.consoleAPICalled" &&
      read(m.params, "type") === "error"
    ) {
      const logged = read(m.params, "args");
      const parts = Array.isArray(logged)
        ? logged.map((/** @type {unknown} */ a) =>
            String(
              read(a, "value") ?? read(a, "description") ?? read(a, "type"),
            ),
          )
        : [];
      browserLog += `console.error: ${parts.join(" ")}\n`;
    }
  });
  /** @type {import("./browser-evaluate.mjs").Send} */
  const sendCommand = (method, params = {}) =>
    new Promise((r, j) => {
      const id = ++serial;
      pending.set(id, { r, j });
      socket.send(JSON.stringify({ id, method, params }));
    });
  send = sendCommand;
  /** @type {import("./browser-evaluate.mjs").Evaluate} */
  const evaluate = async (expression) => {
    const result = await sendCommand("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    assert.ok(isRecord(result));
    if (result.exceptionDetails) {
      throw Error(JSON.stringify(result.exceptionDetails));
    }
    return read(result.result, "value");
  };
  /** @param {string} expression */
  const until = async (expression) => {
    if (!(await poll(() => evaluate(expression)))) {
      throw Error(`Browser condition timed out: ${expression}`);
    }
  };
  const enabled = async () => {
    await until("!busy");
    assert.equal(
      await evaluate(
        '[...document.querySelectorAll("#reminders button")].some(b=>b.disabled)',
      ),
      false,
    );
  };
  /** @param {string} name */
  const screenshot = async (name) => {
    const shot = await sendCommand("Page.captureScreenshot", {
      format: "png",
      captureBeyondViewport: true,
    });
    const data = read(shot, "data");
    assert.equal(typeof data, "string");
    writeFileSync(
      join(evidence, `${name}.png`),
      Buffer.from(String(data), "base64"),
    );
  };
  await sendCommand("Page.enable");
  await sendCommand("Runtime.enable");
  await send("Page.addScriptToEvaluateOnNewDocument", {
    source: `const originalInterval = window.setInterval.bind(window);
      window.setInterval = (callback, delay, ...args) => {
        if (delay === 30000) window.fixtureHeartbeat = callback;
        return originalInterval(callback, delay, ...args);
      };`,
  });
  await send("Page.navigate", { url: "https://bridge.example.test:19443/" });
  await until('document.getElementById("secret")!==null');
  await until(
    'document.getElementById("status").textContent.includes("Pair this browser")',
  );
  assert.equal(
    await evaluate(
      'document.body.textContent.includes("Return the library book")',
    ),
    false,
  );
  await screenshot("01-unpaired");
  await evaluate(
    `document.getElementById("secret").value=${JSON.stringify(secret)};document.getElementById("pair-form").requestSubmit()`,
  );
  await until('!document.getElementById("workspace").hidden');
  const cookie = await sendCommand("Network.getCookies", {
    urls: ["https://bridge.example.test:19443/"],
  });
  const cookies = read(cookie, "cookies");
  assert.ok(Array.isArray(cookies));
  assert.ok(
    cookies.some(
      (/** @type {Record<string, unknown>} */ c) =>
        c.name === "__Host-arx" &&
        c.httpOnly &&
        c.secure &&
        c.sameSite === "Strict",
    ),
  );
  assert.equal(await evaluate('document.cookie.includes("__Host-arx")'), false);
  assert.equal(
    await evaluate(
      "Object.keys(localStorage).length+Object.keys(sessionStorage).length",
    ),
    0,
  );
  await evaluate(
    '[...document.querySelectorAll("#lists button")].find(b=>b.textContent==="Inbox").click()',
  );
  await until(
    'document.getElementById("reminders").textContent.includes("Return the library book")',
  );
  await enabled();
  await screenshot("02-selected-list");
  // Section names are read-only display: a verified name and Unknown.
  assert.equal(
    await evaluate(
      '[...document.querySelectorAll("#reminders article")].find(a=>a.textContent.includes("Return the library book")).querySelector(".section-name").textContent',
    ),
    "Section: Fixture section",
  );
  assert.equal(
    await evaluate('document.getElementById("section-tools").hidden'),
    false,
  );
  await evaluate(
    '[...document.querySelectorAll("#lists button")].find(b=>b.textContent==="Paged fixture").click()',
  );
  await until("!busy && rows.length===100");
  assert.equal(
    await evaluate('document.getElementById("previous").disabled'),
    true,
  );
  await evaluate('document.getElementById("next").click()');
  await until("!busy && rows.length===5");
  assert.equal(
    await evaluate('document.getElementById("next").disabled'),
    true,
  );
  await screenshot("02b-last-page");
  assert.equal(
    await evaluate(
      '[...document.querySelectorAll("#reminders .section-name")].every(n=>n.textContent==="Section: Unknown")',
    ),
    true,
  );
  // An editor save on the second page keeps its window; Refresh resets it.
  const editedID = await evaluate("rows[0].id");
  await evaluate(
    `document.querySelector('#reminders [data-action="edit"]').click()`,
  );
  await until('!busy && !el("editor").hidden');
  await evaluate(
    'el("notes").value="Saved from page two";el("edit-form").requestSubmit()',
  );
  await until("!busy");
  assert.equal(await evaluate("rows.length"), 5);
  assert.equal(
    await evaluate(
      `rows.find(row=>row.id===${JSON.stringify(editedID)})?.fields.notes`,
    ),
    "Saved from page two",
  );
  await evaluate('document.getElementById("previous").click()');
  await until("!busy && rows.length===100");
  await evaluate('document.getElementById("next").click()');
  await until("!busy && rows.length===5");
  await evaluate('document.getElementById("refresh").click()');
  await until("!busy && rows.length===100");
  await evaluate(
    '[...document.querySelectorAll("#lists button")].find(b=>b.textContent==="Inbox").click()',
  );
  await until(
    '!busy && document.getElementById("reminders").textContent.includes("Return the library book")',
  );
  // Every card action button names its reminder (#27).
  assert.ok(
    await evaluate(
      '[...document.querySelectorAll("#reminders article")].every(a=>{const t=a.querySelector("h3").textContent.replace(/^\u2713 /,"");return [...a.querySelectorAll(".actions button")].every(b=>(b.getAttribute("aria-label")||"").endsWith(" "+t));})',
    ),
  );
  // Use the app's own UI to create, edit, complete/reopen and delete fixture data.
  await evaluate('document.getElementById("new").click()');
  await until('!busy && !document.getElementById("editor").hidden');
  await evaluate(
    'document.getElementById("title").value="<img src=x onerror=alert(1)>";document.getElementById("notes").value="Safe text";document.getElementById("edit-form").requestSubmit()',
  );
  await until(
    'document.getElementById("reminders").textContent.includes("<img src=x onerror=alert(1)>")',
  );
  assert.equal(
    await evaluate('document.querySelectorAll("#reminders img").length'),
    0,
  );
  await enabled();
  await screenshot("03-escaped-reminder");
  const findCard =
    '[...document.querySelectorAll("#reminders article")].find(n=>n.textContent.includes("<img src=x onerror=alert(1)>"))';
  await evaluate(`${findCard}.querySelector("button").click()`);
  await until('!document.getElementById("editor").hidden');
  await screenshot("04-editor");
  await evaluate(
    'document.getElementById("notes").value="Edited fixture notes";document.getElementById("edit-form").requestSubmit()',
  );
  await until(
    'document.getElementById("reminders").textContent.includes("Edited fixture notes")',
  );
  assert.equal(
    await evaluate("document.activeElement?.dataset?.action"),
    "edit",
  );
  /** @param {string} label */
  const clickAction = async (label) => {
    await enabled();
    return evaluate(
      `[...${findCard}.querySelectorAll("button")].find(b=>b.textContent===${JSON.stringify(label)}).click()`,
    );
  };
  await clickAction("Complete");
  await until(`${findCard}.querySelector("h3").textContent.startsWith("✓")`);
  await clickAction("Reopen");
  await until(`!${findCard}.querySelector("h3").textContent.startsWith("✓")`);
  await clickAction("Move");
  await until(
    '!document.getElementById("reminders").textContent.includes("<img src=x onerror=alert(1)>")',
  );
  await evaluate(
    '[...document.querySelectorAll("#lists button")].find(b=>b.textContent==="Weekend").click()',
  );
  await until(
    'document.getElementById("reminders").textContent.includes("Edited fixture notes")',
  );
  await screenshot("05-moved-fixture");
  // A refused save keeps the editor open with the entered values and the reason (#24).
  await clickAction("Edit");
  await until('!document.getElementById("editor").hidden');
  await evaluate(
    'document.getElementById("due-date").value="2027-01-15";document.getElementById("due-time").value="09:00";document.getElementById("timezone").value="Mars/Olympus_Mons";document.getElementById("edit-form").requestSubmit()',
  );
  await until(
    'document.getElementById("editor-error") && !document.getElementById("editor-error").hidden',
  );
  assert.equal(
    await evaluate('document.getElementById("editor").hidden'),
    false,
  );
  assert.equal(
    await evaluate('document.getElementById("title").value'),
    "<img src=x onerror=alert(1)>",
  );
  assert.match(
    await evaluateText(
      evaluate,
      'document.getElementById("editor-error").textContent',
    ),
    /Nothing was changed/,
  );
  await screenshot("06-refused-keeps-editor");
  await evaluate('document.getElementById("cancel-edit").click()');
  await until('document.getElementById("editor").hidden');
  assert.equal(
    await evaluate("document.activeElement?.dataset?.action"),
    "edit",
  );
  /** @type {unknown[]} */
  const dialogs = [];
  socket.addEventListener("message", (event) => {
    const m = parseMessage(event.data);
    if (m.method === "Page.javascriptDialogOpening") {
      dialogs.push(read(m.params, "type"));
      sendCommand("Page.handleJavaScriptDialog", { accept: false }).catch(
        () => undefined,
      );
    }
  });
  await clickAction("Delete");
  await until('document.querySelector(".dialog-backdrop")');
  // The backdrop covers the live viewport (full-page captures clip fixed layers).
  const cover = await evaluateRecord(
    evaluate,
    '(()=>{const r=document.querySelector(".dialog-backdrop").getBoundingClientRect();return {top:r.top,left:r.left,w:r.width,h:r.height,iw:innerWidth,ih:innerHeight};})()',
  );
  assert.equal(cover.top, 0);
  assert.equal(cover.left, 0);
  assert.ok(Number(cover.h) >= Number(cover.ih), JSON.stringify(cover));
  // A fixed layer stops at the classic scrollbar track; the strip is browser chrome.
  assert.ok(Number(cover.w) >= Number(cover.iw) - 20, JSON.stringify(cover));
  await screenshot("07-delete-confirmation");
  // A mistyped confirmation explains itself and deletes nothing (#26).
  await evaluate(
    'document.getElementById("delete-confirmation").value="Wrong title"',
  );
  await evaluate(
    '[...document.querySelectorAll(".dialog-backdrop button")].find(b=>b.textContent==="Delete reminder").click()',
  );
  await until(
    'document.querySelector(".dialog-backdrop .error") && !document.querySelector(".dialog-backdrop .error").hidden',
  );
  await screenshot("08-delete-mismatch");
  assert.ok(
    await evaluate(
      'document.getElementById("reminders").textContent.includes("Edited fixture notes")',
    ),
  );
  // The page behind the modal is inert, Tab wraps inside it, and Cancel
  // returns focus to the Delete button that opened it (#26/#27).
  assert.equal(await evaluate('document.querySelector("main").inert'), true);
  await evaluate(
    '(()=>{const b=[...document.querySelectorAll(".dialog-backdrop button")];b.at(-1).focus();document.querySelector(".dialog-backdrop").dispatchEvent(new KeyboardEvent("keydown",{key:"Tab",bubbles:true}));})()',
  );
  assert.equal(
    await evaluate("document.activeElement?.id"),
    "delete-confirmation",
  );
  await evaluate(
    'document.querySelector(".dialog-backdrop").dispatchEvent(new KeyboardEvent("keydown",{key:"Tab",shiftKey:true,bubbles:true}))',
  );
  assert.equal(
    await evaluate("document.activeElement?.textContent"),
    "Delete reminder",
  );
  await evaluate(
    '[...document.querySelectorAll(".dialog-backdrop button")].find(b=>b.textContent==="Cancel").click()',
  );
  assert.equal(await evaluate('document.querySelector("main").inert'), false);
  assert.equal(
    await evaluate("document.activeElement?.dataset?.action"),
    "delete",
  );
  // The exact title confirms; the textarea represents any title, line breaks included.
  await clickAction("Delete");
  await until('document.querySelector(".dialog-backdrop")');
  await evaluate(
    `document.getElementById("delete-confirmation").value=${JSON.stringify("<img src=x onerror=alert(1)>")}`,
  );
  await evaluate(
    '[...document.querySelectorAll(".dialog-backdrop button")].find(b=>b.textContent==="Delete reminder").click()',
  );
  await until(
    '!document.getElementById("reminders").textContent.includes("Edited fixture notes")',
  );
  assert.equal(await evaluate("document.activeElement?.id"), "new");
  assert.deepEqual(dialogs, []);
  await evaluate(
    `el("reminders").querySelector('[data-item-id="untitled"][data-action="delete"]').click()`,
  );
  await until('document.querySelector(".dialog-backdrop")');
  assert.match(
    await evaluateText(
      evaluate,
      `document.querySelector('label[for="delete-confirmation"]').textContent`,
    ),
    /Type DELETE/,
  );
  const confirmUntitled = `Array.from(document.querySelectorAll(".dialog-backdrop button")).find(button=>button.textContent==="Delete reminder").click()`;
  await evaluate(confirmUntitled);
  assert.match(
    await evaluateText(
      evaluate,
      'document.querySelector(".dialog-backdrop .error").textContent',
    ),
    /Nothing was deleted/,
  );
  await evaluate(`el("delete-confirmation").value="DELETE";${confirmUntitled}`);
  await until(
    `!busy && !document.querySelector('#reminders [data-item-id="untitled"]')`,
  );
  await checkBrowserInput({ evaluate, until, send: sendCommand, screenshot });
  await checkBrowserEdits({ evaluate, until, screenshot });
  await checkBrowserOutcomes({ evaluate, until, screenshot });
  const csrfDenied = await evaluate(
    'fetch("/api/read",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({listID})}).then(r=>r.status)',
  );
  assert.equal(csrfDenied, 403);
  await evaluate('csrf="";api("/api/read",{listID}).catch(()=>{})');
  assert.equal(
    await evaluate('document.getElementById("pairing").hidden'),
    true,
  );
  await evaluate(
    `openEditor(null);el("title").value="Private denied title";el("notes").value="Private denied notes";el("advanced-warning").textContent="Private warning";`,
  );
  await sendCommand("Network.clearBrowserCookies");
  await evaluate('api("/api/session").catch(()=>{})');
  await until('document.getElementById("pairing").hidden===false');
  assert.deepEqual(
    await evaluate(
      '({title:el("title").value,notes:el("notes").value,heading:el("list-title").textContent,warning:el("advanced-warning").textContent,editing})',
    ),
    {
      title: "",
      notes: "",
      heading: "Choose a list",
      warning: "",
      editing: null,
    },
  );
  await screenshot("06-denied-cleared");
  const noneSecret = readFileSync(join(temporary, "pairing-none"), "utf8");
  await evaluate(
    `el("secret").value=${JSON.stringify(noneSecret)};el("pair-form").requestSubmit()`,
  );
  await until('!busy && !el("workspace").hidden');
  assert.equal(await evaluate('el("pairing").hidden'), true);
  assert.equal(
    await evaluate('el("list-title").textContent'),
    "No lists shared",
  );
  assert.match(
    await evaluateText(evaluate, 'el("status").textContent'),
    /No lists or actions/,
  );
  await sendCommand("Page.reload");
  await until('document.getElementById("workspace")?.hidden===false');
  assert.equal(await evaluate('el("pairing").hidden'), true);
  assert.match(
    await evaluateText(evaluate, 'el("status").textContent'),
    /No lists or actions/,
  );
  assert.equal(await evaluate("lists.length"), 0);
  await screenshot("07-paired-no-access");
  // A dropped end request must not report success or expose workspace data.
  await evaluate(`window.fixtureFetch = window.fetch;
    window.fetch = (...args) => args[0] === "/api/session/end"
      ? Promise.reject(new TypeError("Fixture offline")) : window.fixtureFetch(...args);
    el("forget").click()`);
  await until('!busy && !el("pairing").hidden');
  assert.match(
    await evaluateText(evaluate, 'el("status").textContent'),
    /could not confirm/,
  );
  await evaluate(
    "window.fetch = window.fixtureFetch; delete window.fixtureFetch",
  );
  await sendCommand("Page.reload");
  await until(
    'window.busy === false && document.getElementById("workspace")?.hidden === false',
  );
  await evaluate('el("forget").click()');
  await until('!busy && !el("pairing").hidden');
  assert.match(
    await evaluateText(evaluate, 'el("status").textContent'),
    /This session has ended/,
  );
  const remainingCookies = read(
    await sendCommand("Network.getCookies", {
      urls: ["https://bridge.example.test:19443/"],
    }),
    "cookies",
  );
  assert.ok(Array.isArray(remainingCookies));
  assert.ok(
    remainingCookies.every(
      (/** @type {Record<string, unknown>} */ c) => c.name !== "__Host-arx",
    ),
  );
  await sendCommand("Page.reload");
  await until(
    'window.busy === false && document.getElementById("status")?.textContent.includes("Pair this browser from the Mac app to begin.")',
  );
  assert.equal(await evaluate('el("pairing").hidden'), false);
  writeFileSync(
    join(evidence, "results.json"),
    JSON.stringify(
      {
        https: true,
        httpOnlySecureSameSite: true,
        noWebStorage: true,
        selectedList: true,
        pagination: true,
        create: true,
        edit: true,
        move: true,
        complete: true,
        reopen: true,
        delete: true,
        escapedText: true,
        csrfDenied: true,
        denialClearsPrivateUI: true,
      },
      null,
      2,
    ),
  );
  process.stdout.write(
    "HTTPS/browser fixture checks passed. No real account data used.\n",
  );
} catch (error) {
  primaryError = error;
  process.stderr.write(`${String(error)}\n`);
  writeFileSync(
    join(evidence, "failure.txt"),
    `${String(error)}\n${browserLog}${logs}`,
  );
} finally {
  startup?.write(join(evidence, "startup.json"));
  const cleanupFailures = [];
  try {
    if (send && ws?.readyState === WebSocket.OPEN) {
      await requestBrowserClose(send);
    }
    await stopChild(browser, true);
  } catch (error) {
    cleanupFailures.push(error);
  }
  ws?.close();
  try {
    await stopChild(server);
  } catch (error) {
    cleanupFailures.push(error);
  }
  try {
    if (proxy) {
      const closing = proxy;
      /** @type {Promise<void>} */
      const closed = new Promise((resolveClose, rejectClose) => {
        closing.close((error) => {
          if (error) {
            rejectClose(error);
          } else {
            resolveClose();
          }
        });
      });
      closing.closeAllConnections();
      await closed;
    }
  } catch (error) {
    cleanupFailures.push(error);
  }
  if (cleanupFailures.length === 0) {
    try {
      rmSync(temporary, {
        recursive: true,
        force: true,
        maxRetries: 10,
        retryDelay: 200,
      });
    } catch (error) {
      cleanupFailures.push(error);
    }
  }
  if (cleanupFailures.length) {
    cleanupError = new AggregateError(
      cleanupFailures,
      "Fixture cleanup failed",
    );
    process.stderr.write(`${String(cleanupError)}\n`);
    writeFileSync(
      join(evidence, "cleanup-failure.txt"),
      cleanupFailures.map(String).join("\n"),
    );
  }
}
if (primaryError && cleanupError) {
  throw new AggregateError(
    [primaryError, cleanupError],
    "Fixture assertion and cleanup both failed",
  );
}
/**
 * @param {unknown} failure
 * @returns {Error}
 */
const asError = (failure) =>
  failure instanceof Error ? failure : new Error(String(failure));
if (cleanupError) {
  throw asError(cleanupError);
}

if (primaryError) {
  throw asError(primaryError);
}
