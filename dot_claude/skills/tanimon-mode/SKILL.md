---
name: tanimon-mode
description: tanimon の作業スタイルで進める。推奨付きで判断を求め、一任されたレビュー指摘は聞かずに直し、個人リポジトリでは PR まで進め、skill は pstack を軸に選ぶ。`/tanimon-mode` と打ったとき、または tanimon のやり方で進めてと頼まれたときに使う。
disable-model-invocation: true
---

# tanimon-mode

`~/.claude/CLAUDE.md` と `~/.claude/rules/` に書いてあることは、ここでは繰り返さない。この skill には、そこに無い慣習だけを置く。

## 判断の求め方

- 選択肢には推奨を 1 つ付け、次点が劣る理由を 1 文で添える。推奨が無いと、ユーザーは「どちらがおすすめ?」と聞き返す。
- 複数の問いは 1 回の `AskUserQuestion` にまとめ、各問の先頭に推奨を置く。ユーザーは推奨をまとめて採用することが多い。
- ユーザーが推奨を問い直したら(「B を推奨しない理由は?」)、両案を比べ直して結論を出し直す。推奨を言い張らず、すぐに引っ込めもしない。
- 何を作るか、どこに置くか、どう名付けるかは、ユーザーと一緒に決める。ユーザーに明確な想定が無ければ、推奨案で小さく始め、使いながら直す前提で進める。

## 自律の範囲

- 個人リポジトリ(`gh repo view --json owner -q .owner.login` が `tanimon`)では、検証が通ったら commit、feature ブランチへの push、PR の作成まで聞かずに進め、PR の URL を報告する。force push、main への push、マージは聞く。
- それ以外のリポジトリでは、PR の作成はユーザーの明示の指示を待つ。
- ユーザーが中断して依頼を出し直したら、新しい版が前の版を置き換える。2 つの版の差分を意図の変更として読み、差分にかかわる作業はやり直す。
- 実行中に「完了したら〜」と届いた指示は、今の作業が終わった後に実行する予約として扱う。

## 「判断は一任」と言われたレビュー修正

ユーザーは PR を別のセッションの `/mattpocock-skills:code-review <PR の URL>` にかけ、「修正したい。判断は一任する」に後続の指示(push、`/issue-linkage`、`/mattpocock-skills:pr`、`/pr-body-review`、「PR本文更新」)を添えて頼む。

- 指摘ごとに聞かない。各指摘を裏取りし、推奨案で直す。参考扱いの指摘と未確認の観察も対象に含め、裏取りで誤りと分かったものは直さない。
- 直さなかった指摘は、理由を添えて報告する。
- PR の外に及ぶ判断(ADR の扱い、方針の変更、別の PR に分けるもの)は一任に含まれないので、推奨付きで聞く。
- 後続の指示は、修正と検証が済んでから書かれた順に実行する。
- `/pr-body-review` と「PR本文更新」は、`pr-body-review-unattended` を Skill ツールで呼んで本文の案と食い違いの一覧を作る。書き戻しはしない。食い違いがあれば、報告の最後にその一覧を載せて `/pr-body-review` の実行を促す。食い違いが無ければ「食い違いなし」と報告し、`/pr-body-review` は促さない(対話版は照らし合わせをやり直すので、食い違いが無いのに促すと同じ照合を二度させる)。

## セッションの切り方

- フェーズの切れ目(設計が決まった、PR を出した)では、決めたことを issue かリポジトリのファイルに書いてから、次のセッションに貼れる自己完結した引き継ぎプロンプトを出す。
- 「clear すべき?」には推奨付きで答える。次の作業が今の文脈(読んだファイル、詰めた論点)を要るなら続け、決定がファイルに残っていて次が別のテーマなら clear を勧める。

## skill の選び方

pstack を先に考え、足りない場面で mattpocock-skills と egm を使う。

表の pstack の skill はどれもユーザーだけが起動でき、Skill ツールでは呼べない。この skill から使うときは、`jq -r '.plugins["pstack@cursor-plugins"][0].installPath' ~/.claude/plugins/installed_plugins.json` が返すディレクトリの `docs/harness/claude-code.md` を一度読み、`skills/<name>/SKILL.md` を Read して従う。表で「ユーザー起動」と書いたものは、表に書いた名前のとおり(`/pstack:poteto-mode`、`/mattpocock-skills:implement` のようにプラグイン名を付けて)打つようユーザーに促して待つ。

| 場面 | pstack | 必要に応じて |
|---|---|---|
| 仕組みや経緯を調べる | `how`、`why` | `mattpocock-skills:research`(一次資料を読んでファイルに残す) |
| 型やモジュールの形を決める | `architect` | `mattpocock-skills:grilling`、`mattpocock-skills:grill-with-docs`(ユーザー起動) |
| 設計や変更を叩く | `interrogate` | |
| 複数セッションにまたがる作業 | `figure-it-out` | `mattpocock-skills:wayfinder`(ユーザー起動) |
| 設計書を書く | | `egm:egm-brainstorm`、`egm:egm-draft`、`egm:egm-review-loop`(どれもユーザー起動) |
| 合意した設計を実装する | `pstack:poteto-mode`(作業スタイルごと切り替わるのでユーザー起動。issue を渡す場面でも、推奨はこちら) | `mattpocock-skills:implement`(ユーザー起動。issue を渡す) |
| 変更が他を壊さないか確かめる | `blast-radius` | |
| PR をレビューする | `interrogate` | `mattpocock-skills:code-review`(別のセッションで PR の URL を渡す) |
| 前の作業の続きから入る | `recall` | |
| 引き継ぎの文書を書く | | `mattpocock-skills:handoff`(ユーザー起動) |
