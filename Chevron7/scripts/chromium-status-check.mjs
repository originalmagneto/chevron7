#!/usr/bin/env node
// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

// End-to-end status check of the Chromium extension spike in Chrome for Testing:
// page -> window.chevron7 / window.ditec -> content script -> background worker
// -> connectNative -> chevron7-browser-host -> launchd agent -> Chevron7 app.
//
//   node scripts/chromium-status-check.mjs --host /abs/path/chevron7-browser-host [--chrome /abs/path/to/binary] [--headed]
//
// Everything lives in a fresh temporary profile, including the native host
// manifest (Chromium reads <user-data-dir>/NativeMessagingHosts), so the
// person's own Chrome folders are not touched. Only status requests are sent;
// the app may be launched in the background to answer them, as for a portal.
//
// Branded Google Chrome ignores --load-extension since version 137, so this
// uses Chrome for Testing (default: the newest one under ~/.cache/puppeteer).
// The host must pass the installed app's peer check: against a Developer ID
// build that means a binary signed by the same team with an identifier the
// installed agent knows.

import { spawn, execFileSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const packageRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const HOST_NAME = "app.slovensko.chevron7.chromium";
// The store item's ID, which every build carries through key.json
// (ProductIdentity.chromiumExtensionIDs).
const EXTENSION_ID = "pkfefeodmhkepdibpjncbgndiacbhgob";

const args = process.argv.slice(2);
const valueOf = (flag) => {
  const index = args.indexOf(flag);
  return index >= 0 ? args[index + 1] : undefined;
};
const hostPath = valueOf("--host");
if (!hostPath || !path.isAbsolute(hostPath) || !fs.existsSync(hostPath)) {
  console.error("Usage: --host /absolute/path/to/chevron7-browser-host");
  process.exit(2);
}

function newestChromeForTesting() {
  const root = path.join(os.homedir(), ".cache", "puppeteer", "chrome");
  const versions = fs.existsSync(root)
    ? fs.readdirSync(root).filter((name) => name.startsWith("mac_arm-")).sort((a, b) =>
        b.localeCompare(a, undefined, { numeric: true }))
    : [];
  for (const version of versions) {
    const candidate = path.join(root, version, "chrome-mac-arm64",
      "Google Chrome for Testing.app", "Contents", "MacOS", "Google Chrome for Testing");
    if (fs.existsSync(candidate)) return candidate;
  }
  return undefined;
}
const chrome = valueOf("--chrome") ?? newestChromeForTesting();
if (!chrome) {
  console.error("Chrome for Testing not found; pass --chrome.");
  process.exit(2);
}

const work = fs.mkdtempSync(path.join(os.tmpdir(), "chevron7-chromium-"));
const profile = path.join(work, "profile");
const extension = path.join(work, "extension");
fs.mkdirSync(path.join(profile, "NativeMessagingHosts"), { recursive: true });
fs.writeFileSync(path.join(profile, "NativeMessagingHosts", `${HOST_NAME}.json`), JSON.stringify({
  name: HOST_NAME,
  description: "Chevron7",
  path: hostPath,
  type: "stdio",
  allowed_origins: [`chrome-extension://${EXTENSION_ID}/`]
}, null, 2));
execFileSync(process.execPath, [path.join(packageRoot, "scripts", "build-chromium-extension.mjs"), "--dev", "--out", extension],
  { stdio: "inherit" });

const page = `<!doctype html><meta charset="utf-8"><title>Chevron7 status</title>
<p id="out">čakám…</p>
<script>
(async () => {
  const report = {};
  const timeout = (ms) => new Promise((resolve) => setTimeout(() => resolve({ timeout: ms }), ms));
  report.hasChevron7 = Boolean(window.chevron7 && window.chevron7.isChevron7);
  report.hasDitec = Boolean(window.ditec && window.ditec.isChevron7);
  if (report.hasChevron7) report.chevron7Status = await Promise.race([window.chevron7.status(), timeout(45000)]);
  if (report.hasDitec) {
    report.ditecInitialize = await Promise.race([new Promise((resolve) => window.ditec.dSigXadesJs.initialize({
      onSuccess: () => resolve("onSuccess"),
      onError: (error) => resolve("onError: " + String(error))
    })), timeout(45000)]);
  }
  document.getElementById("out").textContent = JSON.stringify(report);
  await fetch("/result", { method: "POST", body: JSON.stringify(report) });
})();
</script>`;

let chromeProcess;
const chromeLog = path.join(work, "chrome.log");
const finish = (code, message) => {
  if (message) console.log(message);
  try { chromeProcess?.kill("SIGTERM"); } catch { /* gone */ }
  server.close();
  const hostLines = fs.existsSync(chromeLog)
    ? fs.readFileSync(chromeLog, "utf8").split("\n").filter((line) => line.includes("chevron7-browser-host"))
    : [];
  if (hostLines.length) console.log("Host log:\n" + hostLines.join("\n"));
  setTimeout(() => {
    if (code === 0) fs.rmSync(work, { recursive: true, force: true });
    else console.log(`Kept for inspection: ${work}`);
    process.exit(code);
  }, 500);
};

const server = http.createServer((request, response) => {
  if (request.method === "POST" && request.url === "/result") {
    let body = "";
    request.on("data", (part) => { body += part; });
    request.on("end", () => {
      response.end("ok");
      const report = JSON.parse(body);
      console.log(JSON.stringify(report, null, 2));
      const status = report.chevron7Status;
      const passed = status && status.ok === true && typeof status.version === "string"
        && report.ditecInitialize === "onSuccess";
      finish(passed ? 0 : 1, passed ? `PASS: Chevron7 ${status.version} answered through Chromium` : "FAIL");
    });
    return;
  }
  response.setHeader("content-type", "text/html; charset=utf-8");
  response.end(page);
});

server.listen(0, "127.0.0.1", () => {
  const url = `http://127.0.0.1:${server.address().port}/`;
  const flags = [
    `--user-data-dir=${profile}`,
    `--load-extension=${extension}`,
    `--disable-extensions-except=${extension}`,
    "--no-first-run",
    "--no-default-browser-check",
    // A fresh profile would otherwise ask the login keychain for "Safe Storage".
    "--use-mock-keychain",
    "--enable-logging=stderr",
    "--v=0",
  ];
  if (!args.includes("--headed")) flags.push("--headless=new");
  const log = fs.openSync(chromeLog, "w");
  chromeProcess = spawn(chrome, [...flags, url], { stdio: ["ignore", log, log] });
  console.log(`Chrome: ${chrome}\nPage: ${url}`);
});

setTimeout(() => finish(1, "FAIL: no result within 90 s"), 90000).unref();
