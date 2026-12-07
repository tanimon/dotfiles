// pr-review-guide skill の collect.sh(材料の bundle)と build.mjs(guide.json の検査とページの組み立て)を、
// 一時的な git リポジトリで確かめる。
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SKILL = fileURLToPath(new URL("../dot_claude/skills/pr-review-guide/", import.meta.url));
const COLLECT = path.join(SKILL, "scripts/executable_collect.sh");
const BUILD = path.join(SKILL, "assets/build.mjs");

function run(cmd, args, cwd) {
  const r = spawnSync(cmd, args, { cwd, encoding: "utf8" });
  return { code: r.status, out: r.stdout, err: r.stderr };
}

// base: a.sh を 2 コミット(うち fix 1)で作る。head: a.sh の末尾(10 行目)に 1 行足し、b.txt を足す。
// 1 行目は hunk の文脈(前後 3 行)の外になる。
function makeRepo() {
  const dir = mkdtempSync(path.join(tmpdir(), "prg-"));
  const git = (...a) => {
    const r = run(
      "git",
      ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...a],
      dir,
    );
    assert.equal(r.code, 0, r.err);
    return r.out.trim();
  };
  git("init", "-q", "-b", "main");
  git("remote", "add", "origin", "https://github.com/owner/repo.git");
  const lines = "one\n2\n3\n4\n5\n6\n7\n8\n";
  writeFileSync(path.join(dir, "a.sh"), `${lines}two\n`);
  git("add", ".");
  git("commit", "-qm", "init");
  writeFileSync(path.join(dir, "a.sh"), `${lines}two fixed\n`);
  git("commit", "-qam", "fix: two");
  const base = git("rev-parse", "HEAD");
  writeFileSync(path.join(dir, "a.sh"), `${lines}two fixed\nthree <x>\n`);
  writeFileSync(path.join(dir, "b.txt"), "list\n");
  git("add", ".");
  git("commit", "-qm", "feat: three");
  const head = git("rev-parse", "HEAD");
  const bundle = path.join(dir, "bundle");
  const r = run("bash", [COLLECT, "--base", base, "--head", head, bundle], dir);
  assert.equal(r.code, 0, r.err);
  return { dir, bundle, base, head };
}

const validGuide = () => ({
  title: "題 <script>",
  summary: "a.sh に 1 行足す。",
  units: [
    {
      id: "U1",
      title: "行を足す",
      purpose: "three を足す",
      files: ["a.sh", "b.txt"],
      risk: { level: "high", revert: "戻る", reach: "全員", hotspot: "2 コミット、fix 1" },
      core: true,
    },
  ],
  findings: [
    {
      id: "F1",
      unit: "U1",
      title: "three の後に改行が要る",
      fact: "`three <x>` を足した",
      inference: "読み手が壊れる",
      scenario: "読む → 落ちる",
      check: "読ませる",
      refs: [
        { file: "a.sh", line: 10, excerpt: "three <x>" },
        { file: "a.sh", line: 1, excerpt: "one" },
      ],
    },
  ],
  omitted: [{ point: "名前", reason: "筋書きが無い" }],
  notExamined: [{ area: "実行", why: "走らせていない" }],
});

function build(repo, guide) {
  writeFileSync(path.join(repo.bundle, "guide.json"), JSON.stringify(guide));
  return run("node", [BUILD, repo.bundle], repo.dir);
}

test("collect.sh は base の時点のホットスポットと base...head の差分を集める", () => {
  const repo = makeRepo();
  const meta = JSON.parse(readFileSync(path.join(repo.bundle, "meta.json"), "utf8"));
  assert.equal(meta.repo, "owner/repo");
  assert.equal(meta.web, "https://github.com/owner/repo");
  assert.equal(meta.base, repo.base);
  assert.equal(meta.head, repo.head);
  // a.sh は base の時点で 2 コミット(うち fix 1)。PR の中の "feat: three" は数えない。b.txt は base に無い
  assert.equal(
    readFileSync(path.join(repo.bundle, "hotspots.tsv"), "utf8"),
    "2\t1\ta.sh\n0\t0\tb.txt\n",
  );
  assert.match(readFileSync(path.join(repo.bundle, "diff.patch"), "utf8"), /^\+three <x>$/m);
});

test("collect.sh は、同じディレクトリの既存ファイルを名指しする一覧のうち、足したファイルを載せていないものを挙げる", () => {
  const dir = mkdtempSync(path.join(tmpdir(), "prg-co-"));
  const git = (...a) => {
    const r = run(
      "git",
      ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...a],
      dir,
    );
    assert.equal(r.code, 0, r.err);
    return r.out.trim();
  };
  git("init", "-q", "-b", "main");
  mkdirSync(path.join(dir, "lib"));
  writeFileSync(path.join(dir, "lib/x.sh"), "x\n");
  writeFileSync(path.join(dir, "lib/y.sh"), "y\n");
  writeFileSync(path.join(dir, "list.txt"), "lib/x.sh\nlib/y.sh\n");
  writeFileSync(path.join(dir, "one.txt"), "lib/x.sh\n");
  git("add", ".");
  git("commit", "-qm", "init");
  const base = git("rev-parse", "HEAD");
  writeFileSync(path.join(dir, "lib/z.sh"), "z\n");
  writeFileSync(path.join(dir, "all.txt"), "lib/x.sh\nlib/y.sh\nlib/z.sh\n");
  writeFileSync(path.join(dir, "note.md"), "lib/x.sh lib/y.sh\n");
  git("add", ".");
  git("commit", "-qm", "add z");
  const head = git("rev-parse", "HEAD");
  const bundle = path.join(dir, "bundle");
  const r = run("bash", [COLLECT, "--base", base, "--head", head, bundle], dir);
  assert.equal(r.code, 0, r.err);
  // all.txt は z を載せている。one.txt は兄弟を 1 つしか名指ししない。足した .md(note.md)は起点にしない
  assert.equal(
    readFileSync(path.join(bundle, "cochange.tsv"), "utf8"),
    "lib/z.sh\t2\tlist.txt\nlib/z.sh\t2\tnote.md\n",
  );
});

test("正しい guide.json からページを作り、文字列を escape し、head に固定したリンクを張る", () => {
  const repo = makeRepo();
  const r = build(repo, validGuide());
  assert.equal(r.code, 0, r.err);
  const html = readFileSync(r.out.trim(), "utf8");
  assert.match(r.out.trim(), /owner-repo-[0-9a-f]{7}\.html$/);
  assert.ok(html.includes("題 &lt;script&gt;"));
  assert.ok(!html.includes("題 <script>"));
  assert.ok(html.includes(`https://github.com/owner/repo/blob/${repo.head}/a.sh?plain=1#L10`));
  assert.ok(html.includes("diff から読める事実"));
  assert.ok(html.includes("走らせていない"));
});

test("GitHub と分からない remote ではファイルへのリンクを張らない", () => {
  const repo = makeRepo();
  const metaPath = path.join(repo.bundle, "meta.json");
  const meta = JSON.parse(readFileSync(metaPath, "utf8"));
  assert.equal(
    run("git", ["remote", "set-url", "origin", "https://git.example.com/owner/repo.git"], repo.dir)
      .code,
    0,
  );
  const r0 = run(
    "bash",
    [COLLECT, "--base", meta.base, "--head", meta.head, repo.bundle],
    repo.dir,
  );
  assert.equal(r0.code, 0, r0.err);
  assert.equal(JSON.parse(readFileSync(metaPath, "utf8")).web, "");
  const r = build(repo, validGuide());
  assert.equal(r.code, 0, r.err);
  const html = readFileSync(r.out.trim(), "utf8");
  assert.ok(!html.includes("/blob/"));
  assert.ok(html.includes("a.sh:10"));
});

test("対象リポジトリの外で build.mjs を流すと、その理由で止まる", () => {
  const repo = makeRepo();
  writeFileSync(path.join(repo.bundle, "guide.json"), JSON.stringify(validGuide()));
  const r = run("node", [BUILD, repo.bundle], tmpdir());
  assert.equal(r.code, 2);
  assert.match(r.err, /対象リポジトリの作業ツリーの中で実行する/);
});

test("日本語のファイル名の変更も、まとまりと hunk の検査を通る", () => {
  const repo = makeRepo();
  const git = (...a) =>
    run(
      "git",
      ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...a],
      repo.dir,
    );
  const meta = JSON.parse(readFileSync(path.join(repo.bundle, "meta.json"), "utf8"));
  writeFileSync(path.join(repo.dir, "メモ.txt"), "一行目\n");
  assert.equal(git("add", "メモ.txt").code, 0);
  assert.equal(git("commit", "-qm", "memo").code, 0);
  const head = git("rev-parse", "HEAD").out.trim();
  const r0 = run("bash", [COLLECT, "--base", meta.base, "--head", head, repo.bundle], repo.dir);
  assert.equal(r0.code, 0, r0.err);
  const g = validGuide();
  g.units[0].files.push("メモ.txt");
  g.findings[0].refs.push({ file: "メモ.txt", line: 1, excerpt: "一行目" });
  const r = build(repo, g);
  assert.equal(r.code, 0, r.err);
});

test("抜粋が実際の行と違えば落とす", () => {
  const repo = makeRepo();
  const g = validGuide();
  g.findings[0].refs[0].excerpt = "three";
  const r = build(repo, g);
  assert.equal(r.code, 1);
  assert.match(r.err, /F1: a\.sh:10: 抜粋の 1 行目が実際の内容と違う/);
});

test("refs がどれも hunk の外なら落とす", () => {
  const repo = makeRepo();
  const g = validGuide();
  g.findings[0].refs = [{ file: "a.sh", line: 1, excerpt: "one" }];
  const r = build(repo, g);
  assert.equal(r.code, 1);
  assert.match(r.err, /refs の少なくとも 1 つは diff の hunk の中の行を指す/);
});

test("どのまとまりにも載っていない変更ファイルがあれば落とす", () => {
  const repo = makeRepo();
  const g = validGuide();
  g.units[0].files = ["a.sh"];
  const r = build(repo, g);
  assert.equal(r.code, 1);
  assert.match(r.err, /b\.txt: どの unit の files にも載っていない/);
});

test("事実・推測・筋書きのどれかが空の指摘は落とす", () => {
  const repo = makeRepo();
  for (const key of ["fact", "inference", "scenario"]) {
    const g = validGuide();
    g.findings[0][key] = " ";
    const r = build(repo, g);
    assert.equal(r.code, 1);
    assert.match(r.err, new RegExp(`finding F1: ${key} が空`));
  }
});

test("調べなかった範囲が無いか、指摘も省いた点も理由なく空なら落とす", () => {
  const repo = makeRepo();
  const g = validGuide();
  g.notExamined = [];
  g.findings = [];
  g.omitted = [];
  const r = build(repo, g);
  assert.equal(r.code, 1);
  assert.match(r.err, /notExamined/);
  assert.match(r.err, /findingsNone/);
  assert.match(r.err, /omittedNone/);
  g.notExamined = [{ area: "実行", why: "走らせていない" }];
  g.findingsNone = "どの候補も筋書きが書けなかった";
  g.omittedNone = "候補が無かった";
  assert.equal(build(repo, g).code, 0);
});

// base の 1 コミットの後に、head で files の内容を書く。消すファイルは null を渡す。改名は先に git mv する
function makeRepoWith(baseFiles, change) {
  const dir = mkdtempSync(path.join(tmpdir(), "prg-x-"));
  const git = (...a) => {
    const r = run(
      "git",
      ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...a],
      dir,
    );
    assert.equal(r.code, 0, r.err);
    return r.out.trim();
  };
  git("init", "-q", "-b", "main");
  const write = (files) => {
    for (const [f, body] of Object.entries(files)) {
      mkdirSync(path.dirname(path.join(dir, f)), { recursive: true });
      writeFileSync(path.join(dir, f), body);
    }
  };
  for (const [i, files] of baseFiles.entries()) {
    write(files.files);
    git("add", ".");
    git("commit", "-qm", files.subject ?? `c${i}`);
  }
  const base = git("rev-parse", "HEAD");
  change(git, write);
  git("add", "-A");
  git("commit", "-qm", "feat: change");
  const head = git("rev-parse", "HEAD");
  const bundle = path.join(dir, "bundle");
  const r = run("bash", [COLLECT, "--base", base, "--head", head, bundle], dir);
  assert.equal(r.code, 0, r.err);
  return { dir, bundle, base, head };
}

test("改名したファイルのホットスポットは、base の時点の旧パスの履歴で数え、新しいパスで出す", () => {
  const repo = makeRepoWith(
    [
      { files: { "d/sub/f.sh": "1\n", "d/g.sh": "1\n" } },
      { files: { "d/sub/f.sh": "2\n", "d/g.sh": "2\n" }, subject: "fix: f" },
    ],
    (git) => {
      git("mv", "d/sub/f.sh", "d/f.sh");
      git("mv", "d/g.sh", "d/h.sh");
    },
  );
  assert.equal(
    readFileSync(path.join(repo.bundle, "hotspots.tsv"), "utf8"),
    "2\t1\td/f.sh\n2\t1\td/h.sh\n",
  );
});

test("cochange は日本語の名前の兄弟とそれを名指しする一覧も数える", () => {
  const repo = makeRepoWith(
    [{ files: { "lib/甲.sh": "x\n", "lib/乙.sh": "y\n", "一覧.txt": "lib/甲.sh\nlib/乙.sh\n" } }],
    (_git, write) => write({ "lib/丙.sh": "z\n" }),
  );
  assert.equal(
    readFileSync(path.join(repo.bundle, "cochange.tsv"), "utf8"),
    "lib/丙.sh\t2\t一覧.txt\n",
  );
});

test("hunk の中の「-- 」で始まる行を消しても、削除前の行番号がずれない", () => {
  const lines = ["1", "2", "3", "-- comment", "5", "6", "7"];
  const repo = makeRepoWith([{ files: { "q.sql": `${lines.join("\n")}\n` } }], (_git, write) =>
    write({ "q.sql": `${lines.filter((l) => l !== "-- comment").join("\n")}\n` }),
  );
  const g = validGuide();
  g.units[0].files = ["q.sql"];
  g.findings[0].refs = [{ file: "q.sql", line: 7, side: "old", excerpt: "7" }];
  const r = build(repo, g);
  assert.equal(r.code, 0, r.err);
});

test("まとまりの依存が循環していれば落とす", () => {
  const repo = makeRepo();
  const self = validGuide();
  self.units[0].deps = ["U1"];
  const pair = validGuide();
  pair.units[0].files = ["a.sh"];
  pair.units[0].deps = ["U2"];
  pair.units.push({ ...pair.units[0], id: "U2", core: false, files: ["b.txt"], deps: ["U1"] });
  for (const g of [self, pair]) {
    const r = build(repo, g);
    assert.equal(r.code, 1);
    assert.match(r.err, /依存が循環している/);
  }
});
