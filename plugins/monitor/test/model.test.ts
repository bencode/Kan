import assert from "node:assert/strict";
import { test } from "node:test";
import type { AppStatus, Tab } from "@kan/plugin";
import { cpuRates, describe, formatBytes, formatCPU, pageLabel, typeLabel } from "../src/model.ts";

const MB = 1024 ** 2;

function tab(id: number, title: string, url = `https://site${id}.test/`): Tab {
  return { id, title, url, loading: false, active: false, window: 1, state: "ok", loaded: true, devtools: false, zoom: 100 } as Tab;
}

const first: AppStatus = {
  at: 1000,
  processes: [
    { pid: 1, type: "browser", memory: 200 * MB, cpuTime: 500, started: 1 },
    { pid: 2, type: "renderer", memory: 50 * MB, cpuTime: 100, started: 2, tabs: [11] },
    { pid: 3, type: "renderer", memory: 90 * MB, cpuTime: 100, started: 2, tabs: [12, 13] },
    { pid: 4, type: "renderer", memory: 30 * MB, cpuTime: 10, started: 2, pages: ["kan://navigation/panel.html"] },
    { pid: 5, type: "renderer", memory: 20 * MB, cpuTime: 0, started: 2 },
    { pid: 6, type: "gpu-process", memory: 60 * MB, cpuTime: 50, started: 2 },
    { pid: 7, type: "utility:network.mojom.NetworkService", memory: 25 * MB, cpuTime: 20, started: 2 },
  ],
};

test("CPU is the change in CPU time over the change in time, per core", () => {
  const next = { at: 3000, processes: first.processes.map(p => ({ ...p, cpuTime: p.cpuTime + (p.pid === 1 ? 500 : 0) })) };
  const rates = cpuRates(first, next);
  assert.equal(rates.get(1), 25);
  assert.equal(rates.get(2), 0);
});

test("a reused pid is a new process, with no rate yet", () => {
  const next = { at: 2000, processes: [{ pid: 2, type: "renderer", memory: MB, cpuTime: 5, started: 99 }] };
  assert.equal(cpuRates(first, next).has(2), false);
});

test("the first reading has no CPU rates", () => {
  const view = describe(first, [], null);
  assert.equal(view.cpu, null);
  assert.ok(view.sections.every(s => s.rows.every(r => r.cpu === null)));
});

test("processes are grouped: Kan, tabs by memory, Kan's pages, Chromium's helpers", () => {
  const tabs = [tab(11, "Example"), tab(12, "Wiki"), tab(13, "Wiki talk"), tab(14, "Not loaded")];
  const view = describe(first, tabs, null);
  assert.deepEqual(view.sections.map(s => s.name), ["Kan", "Tabs", "Kan pages", "Chromium"]);
  const [kan, tabRows, pages, helpers] = view.sections;
  assert.equal(kan.rows[0].label, "Kan");
  assert.deepEqual(tabRows.rows.map(r => r.label), ["Wiki", "Example"]);
  assert.equal(tabRows.rows[0].detail, "also Wiki talk");
  assert.deepEqual(tabRows.rows[0].tabs.map(t => t.id), [12, 13]);
  assert.equal(pages.rows[0].label, "navigation panel");
  assert.deepEqual(helpers.rows.map(r => r.label), ["GPU", "Network", "Renderer"]);
  assert.deepEqual(view.unloaded.map(t => t.id), [14]);
  assert.equal(view.memory, 475 * MB);
  assert.equal(view.processes, 7);
});

test("pages and types read as words", () => {
  assert.equal(pageLabel("kan://marks/__kan/background.html?run=6"), "marks background");
  assert.equal(pageLabel("http://127.0.0.1:9335/devtools/devtools_app.html?ws=x"), "DevTools");
  assert.equal(typeLabel("utility:storage.mojom.StorageService"), "Storage");
  assert.equal(typeLabel("utility:video_capture.mojom.VideoCaptureService"), "Video Capture");
  assert.equal(formatBytes(1.5 * MB), "1.5 MB");
  assert.equal(formatBytes(150 * MB), "150 MB");
  assert.equal(formatCPU(3.14), "3.1%");
  assert.equal(formatCPU(null), "–");
});
