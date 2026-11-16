import assert from "node:assert/strict";
import { test } from "node:test";
import type { Group, Tab } from "@kan/plugin";
import { pick } from "../src/match.ts";

let nextId = 100;
const tab = (url: string, title: string, group?: number): Tab => ({
  id: nextId++, url, title, group,
  active: false, state: "ok", loading: false, loaded: true, devtools: false, zoom: 100,
});
const group = (id: number, name: string): Group => ({ id, name, color: "grey", collapsed: true, tabs: [] });

// Shaped like a real window: two repos' PRs, a host group, a reading group.
const groups = [group(1, "Youshu PR"), group(2, "Yimi"), group(3, "Youshu 页面"), group(4, "学习")];
const tabs = [
  tab("https://github.com/lesscap/youshu/pull/13", "feat: test environment youshu-test · Pull Request #13 · lesscap/youshu", 1),
  tab("https://github.com/lesscap/skylab/pull/39", "feat(y): add postgres-test · Pull Request #39 · lesscap/skylab", 1),
  tab("https://github.com/lesscap/yimi/pull/944", "release: deploy pre-on-blue-green flow · Pull Request #944 · lesscap/yimi", 2),
  tab("https://w-pre.yimisoul.com/login", "YIMISOUL 商家工作台", 2),
  tab("https://youshu.upivot.cn/apps/sciy/scenes/finished-inspection/inspection-records", "检验记录 · 密封条质量", 3),
  tab("https://youshu-test.upivot.cn/apps/sciy/scenes/finished-inspection/inspection-records", "检验记录 · 密封条质量", 3),
  tab("https://youshu.upivot.cn/apps/machining-quality/scenes/product-scrap/inspection-ledger", "检验台账 · 机加质量分析", 3),
  tab("https://lambdaland.org/posts/2023-10-30_why_no_callcc/", "Why Don't More Languages Have a call/cc Operator", 4),
  tab("https://okmij.org/ftp/continuations/", "Continuations and Delimited Control", 4),
];
const of = (url: string, title: string) => pick(tab(url, title), tabs, groups)?.group;

test("a site section only one group's tabs share", () => {
  assert.equal(of("https://youshu.upivot.cn/apps/sciy/scenes/patrol-inspection", "核对"), 3);
});

test("the repo's group by shared path, not another repo's on the same host", () => {
  assert.equal(of("https://github.com/lesscap/youshu/pull/40", "feat: something · Pull Request #40 · lesscap/youshu"), 1);
  assert.equal(of("https://github.com/lesscap/yimi/issues/945", "B 端小程序：收款接入 · Issue #945 · lesscap/yimi"), 2);
});

test("a local file goes by its project's folder, not the folder all projects share", () => {
  const files = [
    ...tabs,
    tab("file:///Users/me/work/lesscap/youshu/priv/design/dashboard.html", "检验看板", 3),
    tab("file:///Users/me/work/lesscap/youshu/priv/design/echarts.html", "检验看板 ECharts", 3),
  ];
  const at = (url: string) => pick(tab(url, "设计稿"), files, groups)?.group;
  assert.equal(at("file:///Users/me/work/lesscap/youshu/priv/design/new.html"), 3);
  assert.equal(at("file:///Users/me/work/lesscap/yimi/priv/card-discount-model.html"), undefined);
});

test("a group with two pages of a big site does not own the site", () => {
  const solo = [tab("https://github.com/lesscap/youshu/pull/13", "PR 13", 1), tab("https://github.com/lesscap/youshu/pull/14", "PR 14", 1)];
  assert.equal(pick(tab("https://github.com/torvalds/linux/issues/1", "Linux issue"), solo, groups), undefined);
});

test("a local file under home but outside any project's folder stays out", () => {
  const files = [
    tab("file:///Users/me/work/p1/a.html", "a", 1),
    tab("file:///Users/me/Downloads/b.html", "b", 1),
    tab("file:///Users/me/work/p2/x.html", "x", 2),
  ];
  assert.equal(pick(tab("file:///Users/me/Desktop/notes.html", "notes"), files, groups), undefined);
});

test("one word of a group's name is not enough", () => {
  const named = [group(1, "Work"), group(2, "Rust"), group(3, "Reading"), group(4, "Music")];
  const few = [tab("https://a.example/x", "Quarterly plan", 1), tab("https://b.example/y", "The Book", 2)];
  assert.equal(pick(tab("https://c.example/z", "How to work with closures"), few, named), undefined);
});

test("a path every group shares decides nothing", () => {
  assert.equal(of("https://github.com/lesscap", "lesscap"), undefined);
});

test("a CJK title finds the group whose tabs share its words", () => {
  assert.equal(of("http://127.0.0.1:5300/apps/machining-quality/scenes/product-scrap/inspection-dashboard", "检验看板 · 机加质量分析"), 3);
});

test("words every group has do not decide", () => {
  assert.equal(of("https://example.com/x", "Pull Request"), undefined);
});

test("a page like nothing stays out", () => {
  assert.equal(of("https://news.ycombinator.com/", "Hacker News"), undefined);
});
