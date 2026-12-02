"use strict";

// Runs on the Shanghai host as mcsm-web, through the private SSH connection.
const { readFileSync, readdirSync } = require("node:fs");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");

const instanceUuid = process.argv[3];
const nodeDirectory = "/var/lib/mc-link-panel/web/data/RemoteServiceConfig";
const action = process.argv[2];

function configuredNode() {
  for (const file of readdirSync(nodeDirectory)) {
    if (!file.endsWith(".json")) continue;
    const node = JSON.parse(readFileSync(nodeDirectory + "/" + file, "utf8"));
    if (node.ip === "10.77.10.2" && Number(node.port) === 24444 && node.apiKey) return node;
  }
  throw new Error("node-config");
}

class Daemon {
  constructor() {
    this.pending = new Map();
    this.socket = new WebSocket("ws://10.77.10.2:24444/socket.io/?EIO=4&transport=websocket");
    this.connected = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("daemon-unreachable")), 6000);
      const disconnected = () => {
        clearTimeout(timer);
        reject(new Error("daemon-unreachable"));
        for (const { reject: rejectCall, timer: callTimer } of this.pending.values()) {
          clearTimeout(callTimer);
          rejectCall(new Error("daemon-unreachable"));
        }
        this.pending.clear();
      };
      this.socket.addEventListener("close", disconnected);
      this.socket.addEventListener("error", disconnected);
      this.socket.addEventListener("message", ({ data }) => {
        if (typeof data !== "string") return;
        if (data.startsWith("0")) return this.socket.send("40");
        if (data === "2") return this.socket.send("3");
        if (data === "40" || data.startsWith("40{")) {
          clearTimeout(timer);
          return resolve();
        }
        if (!data.startsWith("42")) return;
        let packet;
        try {
          [, packet] = JSON.parse(data.slice(2));
        } catch {
          return;
        }
        const call = this.pending.get(packet?.uuid);
        if (!call) return;
        this.pending.delete(packet.uuid);
        clearTimeout(call.timer);
        if (packet.status !== 200 || packet.data?.err) return call.reject(new Error("daemon-rejected"));
        call.resolve(packet.data);
      });
    });
  }

  call(event, data) {
    if (this.socket.readyState !== WebSocket.OPEN) throw new Error("daemon-unreachable");
    return new Promise((resolve, reject) => {
      const uuid = randomUUID();
      const timer = setTimeout(() => {
        this.pending.delete(uuid);
        reject(new Error("daemon-timeout"));
      }, 6500);
      this.pending.set(uuid, { resolve, reject, timer });
      this.socket.send("42" + JSON.stringify([event, { uuid, data }]));
    });
  }

  close() {
    this.socket.close();
  }
}

async function main() {
  if (!["status", "start", "stop", "logs"].includes(action)) throw new Error("unknown-action");
  if (!/^[0-9a-f]{32}$/i.test(instanceUuid || "")) throw new Error("instance-missing");
  const node = configuredNode();
  const daemon = new Daemon();
  try {
    await daemon.connected;
    if (await daemon.call("auth", node.apiKey) !== true) throw new Error("daemon-auth");
    const detail = () => daemon.call("instance/detail", { instanceUuid });
    const log = () => daemon.call("instance/outputlog", { instanceUuid, size: 24000 });
    const data = await detail();
    if (!Number.isInteger(data?.status)) throw new Error("instance-missing");
    if (action === "status") return { status: data.status, name: data.config?.nickname };
    if (action === "logs") {
      const output = await log();
      if (typeof output !== "string") throw new Error("unexpected-log");
      const lines = output
        .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "")
        .replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "")
        .split("\n")
        .filter((line) => !/\/(?:login|register)\b|password|api.?key|token|secret/i.test(line));
      return { lines: lines.slice(-30).map((line) => line.slice(0, 500)) };
    }
    if (action === "start") {
      if (data.status !== 0) return { result: "already-active" };
      await daemon.call("instance/open", { instanceUuids: [instanceUuid] });
      return { result: "start-requested" };
    }
    if (data.status === 0) return { result: "already-stopped" };
    await daemon.call("instance/stop", { instanceUuids: [instanceUuid] });
    const deadline = Date.now() + 55000;
    while (Date.now() < deadline) {
      if ((await detail()).status === 0) return { result: "stopped" };
      await delay(900);
    }
    throw new Error("stop-timeout");
  } finally {
    daemon.close();
  }
}

const reasons = new Set([
  "unknown-action", "node-config", "daemon-unreachable", "daemon-timeout", "daemon-rejected",
  "daemon-auth", "instance-missing", "unexpected-log", "stop-timeout",
]);
main().then((data) => {
  console.log(JSON.stringify({ ok: true, ...data }));
}).catch((err) => {
  console.log(JSON.stringify({ ok: false, reason: reasons.has(err.message) ? err.message : "internal" }));
  process.exitCode = 1;
});
