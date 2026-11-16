<script lang="ts">
  // The page's layers of marks, beside it: turn a layer off or on, delete
  // one, go to a mark on the page, play the marks again in order. Follows
  // the tab the person sees.
  import type { Statement, Tab } from "@kan/plugin";
  import { kan } from "./client";
  import { clear, draw, renderer } from "./draw";
  import { check, hiddenLayers, KIND, layerKey, markedURL, setHidden, toDraw, type Mark, type MarkState } from "./model";

  let tab = $state<Tab | null>(null);
  let layers = $state<Statement[]>([]);
  let page = $state<MarkState | null>(null);
  let hidden = $state(hiddenLayers(localStorage));
  let confirming = $state<number | null>(null);
  let error = $state("");

  const glyph: Record<Mark["kind"], string> = {
    highlight: "▮", underline: "_", strike: "–", circle: "○", box: "□", bracket: "{", arrow: "→",
  };

  const when = (ms: number) => {
    const d = new Date(ms), today = new Date().toDateString() === d.toDateString();
    const time = d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
    return today ? time : `${d.getMonth() + 1}-${d.getDate()} ${time}`;
  };
  const where = (mark: Mark) => ("quote" in mark.at ? mark.at.quote : mark.at.selector);
  const isHidden = (layer: Statement) => hidden.has(layerKey(layer));
  const status = (layer: Statement, index: number) => {
    if (!page || isHidden(layer)) return "";
    const pending = (page.pending ?? []).find(m => m.layer === layer.id && m.index === index);
    if (pending) return `正在载入第 ${pending.page} 页`;
    if (page.missing.some(m => m.layer === layer.id && m.index === index && m.which === "at")) return "没找到";
    if (page.missing.some(m => m.layer === layer.id && m.index === index)) return "箭头终点没找到";
    return "";
  };

  async function run(action: () => Promise<unknown>) {
    try {
      await action();
      error = "";
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    }
  }

  async function refresh() {
    await run(async () => {
      const { window } = await kan.app.info();
      tab = (await kan.tab.list({ window })).find(t => t.active) ?? null;
      layers = tab ? await kan.statement.list({ kind: KIND, url: markedURL(tab.url) }) : [];
      page = tab ? ((await kan.page.eval({ tab: tab.id, expression: "window.__kanMarks?.state() ?? null" })) as MarkState | null) : null;
    });
    // Marks on PDF pages whose text is still being laid out: ask again until they are drawn.
    clearTimeout(pendingTimer);
    if (page?.pending?.length) pendingTimer = window.setTimeout(refresh, 1000);
  }
  let pendingTimer = 0;

  // The background draws a page after it loads or its marks change; ask the
  // page again once that has had time to happen.
  let timers: number[] = [];
  function refreshSoon() {
    timers.forEach(clearTimeout);
    timers = [150, 1500].map(ms => window.setTimeout(refresh, ms));
  }

  /** Draw what is on now (after a layer was turned off or on). */
  async function redraw() {
    if (!tab) return;
    const shown = layers.filter(l => !isHidden(l)).map(toDraw);
    if (shown.length) page = await draw(kan, tab.id, shown, false, await renderer(location.href));
    else await clear(kan, tab.id);
  }

  function toggle(layer: Statement) {
    setHidden(localStorage, layerKey(layer), !isHidden(layer));
    hidden = hiddenLayers(localStorage);
    run(redraw);
  }

  function remove(layer: number) {
    confirming = null;
    run(() => kan.statement.delete({ id: layer }));  // statement.changed brings the redraw
  }

  function reveal(layer: number, index: number) {
    if (tab) run(() => kan.page.eval({ tab: tab!.id, expression: `window.__kanMarks?.reveal(${layer}, ${index})` }));
  }

  function replay() {
    if (tab) run(() => kan.page.eval({ tab: tab!.id, expression: "window.__kanMarks?.replay()" }));
  }

  refresh();
  kan.on("tab.activated", refreshSoon);
  // A title change too: the PDF reader names its tab once the PDF is open.
  kan.on("tab.updated", e => { if (e.url !== undefined || e.title !== undefined || e.loading === false) refreshSoon(); });
  kan.on("statement.changed", e => {
    if (e.kind === KIND && tab && e.urls.includes(markedURL(tab.url))) refreshSoon();
  });
</script>

<header>
  <span class="title">Marks</span>
  {#if layers.some(l => !isHidden(l))}
    <button class="link" onclick={replay}>重放</button>
  {/if}
</header>

{#if error}<p class="note error">{error}</p>{/if}

{#if !tab}
  <p class="empty">没有打开的标签页</p>
{:else if !layers.length}
  <p class="empty">这一页还没有标注<br><span class="hint">agent 可以用 kan statement add marks.layer … 来标</span></p>
{:else}
  {#each layers as layer (layer.id)}
    {@const body = check(layer.body)}
    <section class:off={isHidden(layer)}>
      <div class="layer">
        <input type="checkbox" checked={!isHidden(layer)} onchange={() => toggle(layer)}
               title={isHidden(layer) ? "显示这一层" : "隐藏这一层"}>
        <div class="body">
          <span class="name">{body.name || "未命名的一层"}</span>
          <span class="meta">{layer.author} · {when(layer.time)} · {body.marks.length} 处</span>
        </div>
        {#if confirming === layer.id}
          <button class="link danger" onclick={() => remove(layer.id)}>删除</button>
          <button class="link" onclick={() => (confirming = null)}>取消</button>
        {:else}
          <button class="link dim" onclick={() => (confirming = layer.id)} title="删除这一层">×</button>
        {/if}
      </div>
      {#each body.marks as { index, mark } (index)}
        {@const why = status(layer, index)}
        <button class="mark" class:lost={why} onclick={() => reveal(layer.id, index)} disabled={isHidden(layer)}>
          <span class="glyph">{mark.step ?? glyph[mark.kind]}</span>
          <span class="body">
            <span class="quote">{where(mark)}</span>
            {#if mark.note}<span class="meta">{mark.note.split("\n")[0].replace(/\*\*|`/g, "")}</span>{/if}
            {#if why}<span class="warn">{why}</span>{/if}
          </span>
        </button>
      {/each}
      {#each body.invalid as bad (bad.index)}
        <p class="mark lost"><span class="glyph">!</span><span class="body"><span class="warn">{bad.index < 0 ? "这一层有错" : `第 ${bad.index + 1} 条有错`}：{bad.error}</span></span></p>
      {/each}
    </section>
  {/each}
{/if}
