// 使い方: node build.mjs <bundle ディレクトリ>   (対象リポジトリの作業ツリーの中で実行する)
// bundle は同じ skill の collect.sh が作ったもので、guide.json(レビューガイドの中身)を足してから渡す。
// <bundle>/<id>.html を書き、そのパスを出力する。
// guide.json の形の見本は example.json。検査に落ちたら理由を出して exit 1 する。
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const RISK = { high: "高", mid: "中", low: "低" };
const RISK_ORDER = { high: 0, mid: 1, low: 2 };
const MAX_FINDINGS = 7;

const bundle = process.argv[2];
if (!bundle) {
  console.error("usage: node build.mjs <bundle-dir>");
  process.exit(2);
}
const read = (name) => fs.readFileSync(path.join(bundle, name), "utf8");
const meta = JSON.parse(read("meta.json"));
const guide = JSON.parse(read("guide.json"));
const hunks = parseDiff(read("diff.patch"));
try {
  execFileSync("git", ["cat-file", "-e", `${meta.head}^{commit}`], { stdio: "ignore" });
} catch {
  console.error(
    `head ${meta.head} がこのリポジトリに無い。対象リポジトリの作業ツリーの中で実行する`,
  );
  process.exit(2);
}

// diff.patch から、ファイルごとに hunk に現れる行番号の集合(new / old)と、そのうち足した行・消した行の集合
// (newChanged / oldChanged)を取る。
// "--- " / "+++ " をファイル名の行として読むのは、"diff --git" から最初の "@@" までに限る。hunk の中では
// "-- " で始まる行を消した行(SQL や Lua のコメント)も "--- " で始まる
function parseDiff(text) {
  const files = new Map();
  let cur = null;
  let inHunk = false;
  let oldNo = 0;
  let newNo = 0;
  for (const line of text.split("\n")) {
    if (line.startsWith("diff --git ")) {
      cur = { new: new Set(), old: new Set(), newChanged: new Set(), oldChanged: new Set() };
      inHunk = false;
      continue;
    }
    if (!cur) continue;
    // 空白を含むパスでは、git は行の末尾にタブを足す
    if (!inHunk && line.startsWith("+++ ")) {
      const name = line.slice(4).replace(/\t$/, "").replace(/^b\//, "");
      if (name !== "/dev/null") files.set(name, cur);
      continue;
    }
    if (!inHunk && line.startsWith("--- ")) {
      const name = line.slice(4).replace(/\t$/, "").replace(/^a\//, "");
      if (name !== "/dev/null" && !files.has(name)) files.set(name, cur);
      continue;
    }
    const h = line.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/);
    if (h) {
      oldNo = Number(h[1]);
      newNo = Number(h[2]);
      inHunk = true;
      continue;
    }
    if (line.startsWith("+")) {
      cur.newChanged.add(newNo);
      cur.new.add(newNo++);
    } else if (line.startsWith("-")) {
      cur.oldChanged.add(oldNo);
      cur.old.add(oldNo++);
    } else if (line.startsWith(" ")) {
      cur.new.add(newNo++);
      cur.old.add(oldNo++);
    }
  }
  return files;
}

// files.tsv(git diff --numstat)の 3 列目。改名は "a/{x => y}" か "x => y" で来るので新しい名前にする
function changedFiles() {
  return read("files.tsv")
    .split("\n")
    .filter(Boolean)
    .map((l) =>
      l
        .split("\t")[2]
        .replace(/\{[^}]* => ([^}]*)\}/, "$1")
        .replace(/^.* => /, "")
        .replace(/\/\//g, "/"),
    );
}

const fileCache = new Map();
function fileLines(rev, file) {
  const key = `${rev}:${file}`;
  if (!fileCache.has(key)) {
    try {
      const out = execFileSync("git", ["show", key], { encoding: "utf8", maxBuffer: 64 << 20 });
      fileCache.set(key, out.split("\n"));
    } catch {
      fileCache.set(key, null);
    }
  }
  return fileCache.get(key);
}

const blank = (v) => typeof v !== "string" || v.trim() === "";

function validate() {
  const errors = [];
  const need = (obj, keys, where) => {
    for (const k of keys) if (blank(obj[k])) errors.push(`${where}: ${k} が空`);
  };
  need(guide, ["summary"], "guide");
  if (!Array.isArray(guide.units) || guide.units.length === 0) {
    errors.push("units は 1 つ以上の配列にする");
    return errors;
  }
  const unitIds = new Set();
  for (const u of guide.units) {
    if (unitIds.has(u.id)) errors.push(`${u.id}: unit の id が重複している`);
    unitIds.add(u.id);
    need(u, ["id", "title", "purpose"], `unit ${u.id}`);
    if (!Array.isArray(u.files) || u.files.length === 0) errors.push(`unit ${u.id}: files が空`);
    if (!u.risk || !Object.hasOwn(RISK, u.risk.level))
      errors.push(`unit ${u.id}: risk.level は high / mid / low`);
    else need(u.risk, ["revert", "reach", "hotspot"], `unit ${u.id} の risk`);
  }
  for (const u of guide.units)
    for (const d of u.deps || [])
      if (!unitIds.has(d)) errors.push(`unit ${u.id}: deps の ${d} が無い`);
  // 図は依存の深さで列を決めるので、循環(自分への依存を含む)があると列が欠けて描けない
  const byId = new Map(guide.units.map((u) => [u.id, u]));
  const state = new Map();
  const visit = (u, trail) => {
    if (state.get(u.id) === "done") return;
    if (state.get(u.id) === "open") {
      const loop = [...trail.slice(trail.indexOf(u.id)), u.id];
      errors.push(`まとまりの依存が循環している: ${loop.join(" → ")}`);
      return;
    }
    state.set(u.id, "open");
    for (const d of u.deps || []) if (byId.has(d)) visit(byId.get(d), [...trail, u.id]);
    state.set(u.id, "done");
  };
  for (const u of guide.units) visit(u, []);
  if (!guide.units.some((u) => u.core)) errors.push("core: true の unit(設計の核)が 1 つも無い");
  const covered = new Set(guide.units.flatMap((u) => u.files || []));
  for (const f of changedFiles())
    if (!covered.has(f)) errors.push(`${f}: どの unit の files にも載っていない`);

  const findings = guide.findings || [];
  if (findings.length === 0 && blank(guide.findingsNone))
    errors.push("findings が空のときは findingsNone に、閾値を超える点が無いと判断した理由を書く");
  const findingIds = new Set();
  for (const f of findings) {
    const where = `finding ${f.id}`;
    if (findingIds.has(f.id)) errors.push(`${where}: id が重複している`);
    findingIds.add(f.id);
    need(f, ["id", "title", "fact", "inference", "scenario", "check"], where);
    if (!unitIds.has(f.unit)) errors.push(`${where}: unit の ${f.unit} が無い`);
    if (!Array.isArray(f.refs) || f.refs.length === 0) {
      errors.push(`${where}: refs が空`);
      continue;
    }
    let inDiff = 0;
    for (const r of f.refs) {
      const msg = checkRef(r);
      if (msg) errors.push(`${where}: ${r.file}:${r.line}: ${msg}`);
      else if (r.inDiff) inDiff++;
    }
    if (inDiff === 0) errors.push(`${where}: refs の少なくとも 1 つは diff の hunk の中の行を指す`);
  }
  if (!Array.isArray(guide.omitted) || (guide.omitted.length === 0 && blank(guide.omittedNone)))
    errors.push("omitted(閾値より下として省いた点)を書く。無いときは omittedNone に理由を書く");
  for (const o of guide.omitted || []) need(o, ["point", "reason"], "omitted");
  if (!Array.isArray(guide.notExamined) || guide.notExamined.length === 0)
    errors.push("notExamined(調べなかった範囲)は 1 つ以上書く");
  for (const n of guide.notExamined || []) need(n, ["area", "why"], "notExamined");
  return errors;
}

// 抜粋が、指した行から始まる実際の内容と一致するかを確かめる。new は head、old は base の内容と照らす。
function checkRef(r) {
  const side = r.side || "new";
  if (side !== "new" && side !== "old") return "side は new か old";
  if (blank(r.file) || !Number.isInteger(r.line) || r.line < 1)
    return "file と line(1 以上の整数)が要る";
  if (blank(r.excerpt)) return "excerpt が空";
  const lines = fileLines(side === "new" ? meta.head : meta.base, r.file);
  if (!lines) return `${side === "new" ? "head" : "base"} にこのファイルが無い`;
  const want = r.excerpt.replace(/\n$/, "").split("\n");
  for (let i = 0; i < want.length; i++) {
    const got = lines[r.line - 1 + i];
    if (got === undefined || got.trimEnd() !== want[i].trimEnd())
      return `抜粋の ${i + 1} 行目が実際の内容と違う(実際: ${JSON.stringify(got ?? "<ファイルの終わり>")})`;
  }
  const h = hunks.get(r.file);
  r.inDiff = Boolean(h && want.some((_, i) => h[side].has(r.line + i)));
  r.changed = Boolean(h && want.some((_, i) => h[`${side}Changed`].has(r.line + i)));
  return null;
}

const errors = validate();
if (errors.length) {
  console.error(errors.join("\n"));
  process.exit(1);
}
const findings = guide.findings || [];
if (findings.length > MAX_FINDINGS)
  console.error(
    `warning: 指摘が ${findings.length} 件ある。閾値を当て直し、下回るものは omitted に移す`,
  );

// 表示用の文字列は escape し、`...` だけ <code> にする
const esc = (s) =>
  String(s).replace(
    /[&<>"']/g,
    (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c],
  );
const rich = (s) => esc(s).replace(/`([^`]+)`/g, "<code>$1</code>");

// ?plain=1 を付けないと、Markdown のように GitHub が描画するファイルでは #L の行に飛ばない
const permalink = (r) =>
  meta.web
    ? `${meta.web}/blob/${(r.side || "new") === "new" ? meta.head : meta.base}/${r.file.split("/").map(encodeURIComponent).join("/")}?plain=1#L${r.line}`
    : null;

function diagram(units) {
  const layer = new Map();
  const depth = (u, seen = new Set()) => {
    if (layer.has(u.id)) return layer.get(u.id);
    if (seen.has(u.id)) return 0;
    seen.add(u.id);
    const deps = (u.deps || []).map((d) => units.find((x) => x.id === d));
    const v = deps.length ? 1 + Math.max(...deps.map((d) => depth(d, seen))) : 0;
    layer.set(u.id, v);
    return v;
  };
  units.forEach((u) => depth(u));
  const cols = [];
  for (const u of units) (cols[layer.get(u.id)] ||= []).push(u);
  const W = 210,
    H = 58,
    GX = 70,
    GY = 18,
    P = 8;
  const pos = new Map();
  cols.forEach((col, c) =>
    col.forEach((u, r) => pos.set(u.id, { x: P + c * (W + GX), y: P + r * (H + GY) })),
  );
  const width = P * 2 + cols.length * W + (cols.length - 1) * GX;
  const height = P * 2 + Math.max(...cols.map((c) => c.length)) * (H + GY) - GY;
  const cut = (s, n) => ([...s].length > n ? `${[...s].slice(0, n - 1).join("")}…` : s);
  const edges = units.flatMap((u) =>
    (u.deps || []).map((d) => {
      const a = pos.get(d),
        b = pos.get(u.id);
      const x1 = a.x + W,
        y1 = a.y + H / 2,
        x2 = b.x - 4,
        y2 = b.y + H / 2,
        mx = (x1 + x2) / 2;
      return `<path class="edge" d="M${x1} ${y1} C${mx} ${y1} ${mx} ${y2} ${x2} ${y2}"/>`;
    }),
  );
  const boxes = units.map((u) => {
    const { x, y } = pos.get(u.id);
    return `<g class="box ${u.risk.level}${u.core ? " core" : ""}"><title>${esc(u.title)}</title><rect x="${x}" y="${y}" width="${W}" height="${H}" rx="8"/><text x="${x + 12}" y="${y + 24}">${esc(u.id)} ${esc(cut(u.title, 12))}</text><text class="sub" x="${x + 12}" y="${y + 45}">リスク ${RISK[u.risk.level]}${u.core ? " · 設計の核" : ""}</text></g>`;
  });
  return `<svg viewBox="0 0 ${width} ${height}" width="${width}" role="img" aria-label="変更のまとまりと依存"><defs><marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path class="head" d="M0 0L10 5L0 10z"/></marker></defs>${edges.join("")}${boxes.join("")}</svg>`;
}

function refHtml(r) {
  const link = permalink(r);
  const label = `${esc(r.file)}:${r.line}${r.side === "old" ? "(削除前)" : ""}`;
  return `<div class="ref"><div class="refhead">${link ? `<a href="${esc(link)}">${label}</a>` : label}<span class="tag">${r.changed ? "変更行" : r.inDiff ? "変更の前後の行" : "diff の外"}</span></div><pre>${esc(r.excerpt.replace(/\n$/, ""))}</pre></div>`;
}

function findingHtml(f) {
  return `<article class="finding" id="${esc(f.id)}">
<h4><span class="fid">${esc(f.id)}</span>${rich(f.title)}</h4>
<div class="fact"><div class="lab">diff から読める事実</div><p>${rich(f.fact)}</p></div>
<div class="infer"><div class="lab">推測(エージェントの読み)</div><p>${rich(f.inference)}</p></div>
<dl><dt>起きること</dt><dd>${rich(f.scenario)}</dd><dt>確かめ方</dt><dd>${rich(f.check)}</dd></dl>
<details><summary>根拠のコード(${f.refs.length})</summary>${f.refs.map(refHtml).join("")}</details>
</article>`;
}

function unitHtml(u) {
  const own = findings.filter((f) => f.unit === u.id);
  return `<section class="unit" id="${esc(u.id)}">
<h3><span class="uid">${esc(u.id)}</span>${rich(u.title)}<span class="risk ${u.risk.level}">リスク ${RISK[u.risk.level]}</span></h3>
<p>${rich(u.purpose)}</p>
<details><summary>ファイル(${u.files.length})と依存</summary><ul class="files">${u.files.map((f) => `<li><code>${esc(f)}</code></li>`).join("")}</ul>${(u.deps || []).length ? `<p class="muted">土台にしているまとまり: ${u.deps.map(esc).join("、")}</p>` : ""}</details>
${own.length ? own.map(findingHtml).join("") : `<p class="none">閾値を超える点は無い。</p>`}
</section>`;
}

const units = guide.units;
const core = units.filter((u) => u.core);
const rest = units
  .filter((u) => !u.core)
  .sort((a, b) => RISK_ORDER[a.risk.level] - RISK_ORDER[b.risk.level]);
const order = [...core, ...rest];
const prLink = meta.url
  ? `<a href="${esc(meta.url)}">${esc(meta.repo)}#${esc(meta.number)}</a>`
  : esc(meta.repo || "");
const title = guide.title || meta.title || `${meta.repo} ${meta.head.slice(0, 7)}`;
const id = `${(meta.repo || "local").replace(/\//g, "-")}-${meta.number ?? meta.head.slice(0, 7)}`;
const omitted = guide.omitted || [];

const body = `<div class="wrap">
<header>
<div class="eyebrow">レビューガイド · ${prLink} · <code>${esc(meta.base.slice(0, 7))}…${esc(meta.head.slice(0, 7))}</code></div>
<h1>${esc(title)}</h1>
<p class="lede">変更を ${units.length} つのまとまりに分け、リスクの高い順に読む。閾値を超えた指摘は ${findings.length} 件、閾値より下として省いた点は ${omitted.length} 件。このページはエージェントが書いたもので、下の「調べなかった範囲」は誰も見ていない。</p>
<nav class="toc"><a href="#overview">1 全体像</a><a href="#core">2 設計の核</a><a href="#rest">3 残り</a><a href="#unseen">調べなかった範囲</a><a href="#omitted">省いた点</a></nav>
</header>
<section id="overview"><h2>1 全体像</h2>
<p>${rich(guide.summary)}</p>
<figure><div class="scroll">${diagram(units)}</div><figcaption>箱は変更のまとまり。矢印は土台から、それを使うまとまりへ向かう。色はリスク(赤 高・黄 中・灰 低)、太枠は設計の核。</figcaption></figure>
<div class="scroll"><table class="stack"><thead><tr><th>まとまり</th><th>リスク</th><th>戻せるか</th><th>影響範囲</th><th>ホットスポット</th></tr></thead><tbody>
${order.map((u) => `<tr><td><a href="#${esc(u.id)}">${esc(u.id)}</a> ${rich(u.title)}</td><td><span class="risk ${u.risk.level}">${RISK[u.risk.level]}</span></td><td>${rich(u.risk.revert)}</td><td>${rich(u.risk.reach)}</td><td>${rich(u.risk.hotspot)}</td></tr>`).join("")}
</tbody></table></div>
<aside class="unseen" id="unseen"><h3>調べなかった範囲</h3><p class="muted">ここに挙げた範囲は、指摘が無くても安全とは言えない。</p><ul>${guide.notExamined.map((n) => `<li><strong>${rich(n.area)}</strong> — ${rich(n.why)}</li>`).join("")}</ul></aside>
</section>
<section id="core"><h2>2 設計の核</h2>${core.map(unitHtml).join("")}</section>
<section id="rest"><h2>3 残り</h2>${rest.length ? rest.map(unitHtml).join("") : `<p class="none">核の外のまとまりは無い。</p>`}</section>
${findings.length ? "" : `<p class="none">閾値を超える指摘が無い理由: ${rich(guide.findingsNone)}</p>`}
<section id="omitted"><details><summary><h2>閾値より下として省いた点(${omitted.length})</h2></summary>${omitted.length ? `<ul>${omitted.map((o) => `<li>${rich(o.point)} — <span class="muted">${rich(o.reason)}</span></li>`).join("")}</ul>` : `<p>${rich(guide.omittedNone)}</p>`}</details></section>
</div>`;

const template = fs.readFileSync(
  path.join(path.dirname(fileURLToPath(import.meta.url)), "template.html"),
  "utf8",
);
const out = path.join(bundle, `${id}.html`);
fs.writeFileSync(
  out,
  template.replace("/*TITLE*/", () => esc(title)).replace("<!--BODY-->", () => body),
);
console.log(out);
