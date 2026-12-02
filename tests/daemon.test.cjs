"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const source = fs.readFileSync(path.join(__dirname, "../cloud/mc-tui-daemon.cjs"), "utf8");
const instance = "1".repeat(32);

async function scenario(action, initial, options = {}) {
  let status = initial;
  const calls = [];
  class Peer {
    static OPEN = 1;
    readyState = 1;
    events = {};
    constructor(url) {
      assert.match(url, /^ws:\/\/10\.77\.10\.2:24444\//);
      queueMicrotask(() => this.message("0{}"));
    }
    addEventListener(name, fn) { this.events[name] = fn; }
    message(data) { this.events.message({data}); }
    close() { this.events.close(); }
    send(raw) {
      if (raw === "40") return queueMicrotask(() => this.message("40{}"));
      const [event, packet] = JSON.parse(raw.slice(2));
      calls.push(event);
      let value;
      switch (event) {
        case "auth": value = !options.reject && packet.data === "fixture"; break;
        case "instance/detail":
          assert.equal(packet.data.instanceUuid, instance);
          value = {status}; break;
        case "instance/stop":
        case "instance/open":
          assert.deepEqual(packet.data.instanceUuids, [instance]);
          status = event === "instance/open" ? 3 : 0;
          value = true; break;
        case "instance/outputlog": value = "Done\n/login hidden\nLast line"; break;
        default: throw Error(event);
      }
      queueMicrotask(() => this.message("42" + JSON.stringify([event, {uuid:packet.uuid, status:200, data:value}])));
    }
  }
  const mockFs = { readdirSync: () => ["node.json"], readFileSync: () =>
    JSON.stringify({ip:"10.77.10.2",port:24444,apiKey:"fixture"}) };
  const reply = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(Error("No helper reply")), 2000);
    vm.runInNewContext(source, {
      WebSocket:Peer, process:{argv:["node","helper",action,options.instance ?? instance]},
      setTimeout, clearTimeout,
      require: name => name === "node:fs" ? mockFs : require(name),
      console:{log: value => { clearTimeout(timer); resolve(JSON.parse(value)); }}
    });
  });
  return {reply, calls};
}
test("status and logs", async () => {
  assert.equal((await scenario("status", 3)).reply.status, 3);
  assert.deepEqual((await scenario("logs", 3)).reply.lines, ["Done","Last line"]);
});
test("start once; stop waits for stopped state", async () => {
  assert.deepEqual((await scenario("start", 0)).calls, ["auth","instance/detail","instance/open"]);
  assert.equal((await scenario("start", 3)).reply.result, "already-active");
  const stopped = await scenario("stop", 3);
  assert.equal(stopped.reply.result, "stopped");
  assert.deepEqual(stopped.calls, ["auth","instance/detail","instance/stop","instance/detail"]);
  assert.equal((await scenario("stop", 0)).reply.result, "already-stopped");
});
test("invalid action, identity and failed authentication", async () => {
  assert.equal((await scenario("other", 0)).reply.reason, "unknown-action");
  assert.equal((await scenario("start", 0, {instance:"bad"})).calls.length, 0);
  assert.deepEqual((await scenario("start", 0, {reject:true})).calls, ["auth"]);
});
