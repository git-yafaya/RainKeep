// node --test Tests/Probes/BrowserTakeover.test.js
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../../browser/chrome/background.js"), "utf8");

async function replay({ item = {}, failure, finishDuringPause = false, cancelDuringLookup = false } = {}) {
  const download = {
    id: 17, url: "https://example.invalid/export", filename: "/Volumes/Work/chosen.pdf",
    state: "in_progress", paused: false, ...item,
  };
  const events = [];
  const listener = { addListener() {} };
  const chrome = {
    runtime: {
      id: "test", onInstalled: listener, onStartup: listener,
      async sendNativeMessage(_, message) {
        events.push("handoff");
        assert.equal(message.directory, "/Volumes/Work");
        assert.equal(message.filename, path.basename(download.filename));
        return { ok: failure !== "host" };
      },
    },
    downloads: {
      onCreated: listener,
      async search() { return [{ ...download }]; },
      async pause(id) {
        events.push(["pause", id]);
        if (finishDuringPause) {
          download.state = "complete";
          throw new Error("completed");
        }
        download.paused = true;
      },
      async resume(id) { events.push(["resume", id]); },
      async cancel(id) { events.push(["cancel", id]); },
      async erase({ id }) {
        events.push(["erase", id]);
        if (failure === "erase") throw new Error("erase");
      },
    },
    cookies: {
      async getAll() {
        if (failure === "cookies") throw new Error("cookies");
        if (cancelDuringLookup) download.state = "interrupted";
        return [];
      },
    },
    storage: { local: { async get() { return { enabled: true }; } } },
    action: { async setBadgeBackgroundColor() {}, async setBadgeText() {} },
  };
  const context = vm.createContext({ chrome, URL, navigator: { userAgent: "test" }, setTimeout: resolve => resolve() });
  vm.runInContext(source, context);
  if (failure === "erase") await assert.rejects(context.takeOver(download), /erase/);
  else await context.takeOver(download);
  return events;
}

test("宿主或 Cookie 读取失败时恢复同一个浏览器任务", async () => {
  assert.deepEqual(await replay({ failure: "host" }), [["pause", 17], "handoff", ["resume", 17]]);
  assert.deepEqual(await replay({ failure: "cookies" }), [["pause", 17], ["resume", 17]]);
});

test("宿主确认后才取消，清记录失败也不重复下载", async () => {
  const expected = [["pause", 17], "handoff", ["cancel", 17], ["erase", 17]];
  assert.deepEqual(await replay(), expected);
  assert.deepEqual(await replay({ failure: "erase" }), expected);
});

test("用户暂停、隐私下载和已完成的普通下载不接管，已落盘的种子保留原件", async () => {
  assert.deepEqual(await replay({ cancelDuringLookup: true }), [["pause", 17]]);
  for (const item of [{ paused: true }, { incognito: true }, { state: "complete" }]) {
    assert.deepEqual(await replay({ item }), []);
  }
  const item = { filename: "/Volumes/Work/chosen.torrent" };
  assert.deepEqual(await replay({ item, finishDuringPause: true }), [["pause", 17], "handoff"]);
  assert.deepEqual(await replay({ item: { ...item, state: "complete" } }), ["handoff"]);
});
