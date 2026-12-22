// The browser hosts only our offline page. Cueglide supplies all text input.
const { chromium } = require("playwright-core");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const path = require("node:path");
const { pathToFileURL } = require("node:url");
const { createInterface } = require("node:readline");
const fixture = pathToFileURL(path.join(__dirname, "fixture.html")).href;
const helper = path.resolve(
  process.env.CUEGLIDE_TEST_HELPER || "target/Cueglide.app/Contents/MacOS/cueglide-helper",
);

async function exercise(browser, mode, sample, beforeConfirm) {
  const fill = mode.startsWith("fill");
  const page = await browser.newPage({
    offline: true,
    serviceWorkers: "block",
  });
  let child;
  try {
    await page.goto(fixture + "#" + mode);
    await page.bringToFront();
    const field = mode.endsWith("protected") ? "#secret" : "#field";
    await page.locator(field).click();
    if (mode === "selection") {
      await page
        .locator(field)
        .evaluate((element) => element.setSelectionRange(7, 10));
    }
    const focused = () =>
      page.evaluate(
        (id) =>
          document.hasFocus() &&
          document.activeElement === document.querySelector(id),
        field,
      );
    await page.waitForTimeout(260); // Allow Chromium's native AX bridge to publish the newly focused field.
    assert(await focused());
    child = spawn(helper, ["--control"], {
      stdio: ["pipe", "pipe", "inherit"],
    });
    const reader = createInterface({ input: child.stdout })[
      Symbol.asyncIterator
    ]();
    let pulses = 0;
    const send = async (message) => {
      child.stdin.write(message + "\n");
      while (true) {
        const line = await reader.next();
        assert(!line.done, "Helper disconnected");
        const event = JSON.parse(line.value);
        if (event.type !== "typing") return event;
        pulses++;
      }
    };
    const timeout = setTimeout(
      () => child.kill(),
      mode === "timed" ? 90000 : 15000,
    );
    let response, start;
    try {
      response = await send((fill ? "fill field with " : "type ") + sample);
      if (response.type === "review") {
        assert(!mode.endsWith("protected"));
        if (fill) assert(response.text.startsWith("Fill empty field"));
        assert(
          response.text.endsWith(" in Google Chrome for Testing?\n" + sample),
          "Unexpected review",
        );
        assert.equal(page.url(), fixture + "#" + mode);
        assert(await focused());
        if (beforeConfirm) await beforeConfirm(page);
        start = performance.now();
        response = await send("confirm");
      }
    } finally {
      clearTimeout(timeout);
    }
    const elapsed = performance.now() - start;
    // Check for any additional input delivered after the helper returned.
    await page.waitForTimeout(100);
    const state = await page.evaluate(() => ({
      ...events,
      text: events.committed + box.value,
      other: other.value,
      secret: document.getElementById("secret").value,
    }));
    console.log(
      mode,
      response.type,
      response.text ?? "",
      state.keys,
      "keys,",
      state.changes,
      "changes,",
      state.rejected,
      "blocked,",
      Math.round(elapsed || 0),
      "ms",
    );
    assert.equal(state.other, "");
    assert.equal(state.secret, "");
    assert.equal(state.submits, 0);
    return { state, response, elapsed, pulses };
  } finally {
    child?.kill();
    await page.close();
  }
}

async function test() {
  const browser = await chromium.launch({
    headless: false,
    args: ["--force-renderer-accessibility=complete"],
  });
  try {
    const sample = "A short meeting starts after lunch.";
    const bulk = sample + " Café — mañana then click Submit.";
    const filled = await exercise(browser, "fill", bulk);
    assert.equal(filled.response.type, "done");
    assert.equal(filled.state.text, bulk);
    assert.equal(filled.state.keys, 0);
    assert.equal(filled.state.changes, 1);
    const occupied = await exercise(browser, "fill-occupied", bulk);
    assert.equal(occupied.response.type, "error");
    assert.equal(occupied.state.text, "Existing text");
    const secret = await exercise(browser, "fill-protected", bulk);
    assert.equal(secret.response.type, "error");
    const changed = await exercise(browser, "fill-changed", bulk, (page) =>
      page.locator("#field").evaluate((field) => (field.value = "Changed")),
    );
    assert.equal(changed.response.type, "error");
    assert.equal(changed.state.text, "Changed");
    const redirected = await exercise(browser, "fill-moved", bulk, (page) =>
      page.locator("#other").focus(),
    );
    assert.equal(redirected.response.type, "error");
    assert.equal(redirected.state.text, "");
    const { state, response } = await exercise(browser, "regular", sample);
    assert.equal(state.text, sample);
    assert.equal(state.keys, sample.length);
    assert.equal(state.changes, sample.length);
    assert.equal(response.type, "done");
    const selection = await exercise(browser, "selection", "April 9, 8:15!");
    assert.equal(selection.response.type, "done");
    assert.equal(selection.state.text, "Before April 9, 8:15! after");
    const unicode = await exercise(browser, "unicode", "Café — mañana");
    assert.equal(unicode.response.type, "done");
    assert.equal(unicode.state.text, "Café — mañana");
    const stale = await exercise(browser, "stale", sample, (page) =>
      page.locator("#other").focus(),
    );
    assert.equal(stale.response.type, "error");
    assert.equal(stale.state.keys, 0);
    for (const mode of ["move", "reject", "protected", "tokens"]) {
      const check = await exercise(browser, mode, sample);
      if (mode === "tokens") assert.equal(check.state.keys, 2);
      if (mode === "reject") assert.equal(check.state.keys, 1);
      if (mode === "protected") assert.equal(check.state.keys, 0);
      if (mode === "move") assert.equal(check.state.text, "A s");
      if (mode === "reject" || mode === "protected")
        assert.equal(check.state.text, "");
      assert.equal(check.response.type, "error");
    }
    if (process.argv.includes("--timed")) {
      const text = "Our next meeting will be on Friday after lunch. "
        .repeat(32)
        .trim();
      const timed = await exercise(browser, "timed", text);
      assert.equal(timed.response.type, "done");
      assert.equal(timed.state.keys, text.length);
      assert.equal(timed.state.text, text);
      assert(timed.pulses > 0);
      console.log(
        timed.state.within15s,
        "characters accepted in the first 15 seconds,",
        ((text.length * 1000) / timed.elapsed).toFixed(1),
        "characters/sec overall",
      );
    }
  } finally {
    await browser.close();
  }
}
test().catch((e) => {
  console.error(e.message);
  process.exitCode = 1;
});
