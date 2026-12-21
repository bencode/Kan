import assert from "node:assert/strict";
import { test } from "node:test";
import { markdown } from "../src/markdown.ts";

test("bold closes after Chinese punctuation", () => {
  assert.match(markdown("**目前停在方案待确认。**关键待决定项"), /<strong>目前停在方案待确认。<\/strong>关键/);
  assert.match(markdown("a **b** c"), /<strong>b<\/strong>/);
  assert.match(markdown("**`code`** and"), /<strong><code>code<\/code><\/strong>/);
});

test("what agents write is shown, never run", () => {
  assert.doesNotMatch(markdown("<img src=x onerror=alert(1)>"), /<img/);
  assert.doesNotMatch(markdown("[x](javascript:alert(1))"), /href/);
});

test("math in every way agents write it", () => {
  const count = (text: string) => markdown(text).match(/<math/g)?.length ?? 0;
  assert.equal(count("面积是 $\\pi r^2$，也写作 \\(\\pi r^2\\)。"), 2);
  for (const own of ["$$\na^2 + b^2\n$$", "\\[\na^2\n+ b^2\n\\]", "所以：\n\\[a^2\\]\n成立", "- 一条\n  $$a$$", "所以 $$a^2$$ 成立"])
    assert.match(markdown(own), /<math[^>]*display="block/, own);
  assert.equal(count("$x_i$ 和 $x_j$，**$a*b$** 与 $c*d$"), 4);
});

test("what is not math stays as written", () => {
  for (const text of ["$5 和 $10，$5/$10", "echo $HOME/$PATH", "`$x$` 与 `\\(x\\)`", "```sh\necho $a $b$\n```", "$$ 没有结束"])
    assert.doesNotMatch(markdown(text), /<math/, text);
  assert.match(markdown("$\\frac{a$"), /\$\\frac\{a\$/);
  assert.doesNotMatch(markdown("$\\href{javascript:alert(1)}{x}$"), /href=/);
  assert.doesNotMatch(markdown("$\\text{<img src=x>}$ $\\frac{<img src=x>$"), /<img/);
});

test("code is coloured by the language it names, its text escaped", () => {
  assert.match(markdown("```python\ndef f(): pass\n```"), /<span class="hljs-keyword">def<\/span>/);
  for (const lang of ["", "html", "nosuch"])
    assert.doesNotMatch(markdown("```" + lang + "\n<img src=x>\n```"), /<img/);
});
