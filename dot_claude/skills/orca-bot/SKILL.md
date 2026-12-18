---
name: orca-bot
description: Orca IDE の bot を設計し、owner が画面で作った後にホームのファイルと automation を仕上げて、1 回走らせて動作を確かめる。「orca の bot を作りたい」「こういう仕事をする bot を Orca に置きたい」と頼まれたときに使う。既存の bot のチャットの中で、bot として動いているときには使わない(そこでは Orca が渡す手引きに従う)。
---

# orca-bot

bot は「記録」(Orca のランタイムストア)と「ホーム」(`~/.orca/bots/<folder>/`)でできている。記録を作れるのは owner が画面で Create を押したときだけで、CLI の `orca bot create` は拒否される。だからこの skill は 3 段になる: エージェントが設計する → owner が画面で作る → エージェントが仕上げて確かめる。

`orca` コマンドは Claude Code のサンドボックスの中では Orca のソケットに繋がらない(EPERM)。`orca` を呼ぶ Bash は毎回サンドボックスの外で実行し、権限の確認を経る。`~/.orca/bots/` への書き込みも同じ。

## 1. 版の手引きを読む

コマンドの綴りと event の種類は Orca の版で変わる。この skill に一覧は写していないので、最初に手元の Orca から読む:

- `orca skills get orca-cli --reference bots` と `--reference automations`
- `orca automations create --help`

完了の条件: 以降で使うコマンドとフラグを、すべてこの出力で確かめた。

## 2. 設計する

owner と話して次を決め、1 つの設計案として見せる。owner の承認で完了。

- **1 bot 1 仕事。** 仕事が 2 つ出てきたら bot を 2 つにする。
- **最初の依頼の 4 要素**(公式): いつ(schedule・event・依頼されたとき)、何を(1 文)、どこに報告するか、何を owner に聞くか。
- **テンプレートが合うか。** 合うものがあれば、画面の **Browse templates** から作るほうが skill と schedule が揃う。owner に画面で一覧を見てもらう。
- **SOUL.md の案。** 形は Orca が種から作る SOUL と同じにする:

  ```markdown
  # <name>

  <何のための bot か、1 文>

  ## How I work

  - Watches: ...
  - Does: ...
  - Reports: ...

  ## Never

  - Change anything (comments, labels, pull requests, posts anywhere but here) until my owner says I can. I start by reading and reporting only.
  ```

  最初の段落が `orca bot list` に bot の説明として出る。`## Never` は残す(公式の方針「まず報告し、変える前に聞く」)。
- **skill の案**(`skills/<name>/SKILL.md`)。手順はここに置き、automation の prompt は「いつ・何を」だけにする。フロントマターは `name` と `description`。本文は短いチェックリストと、報告の形を決める `## Report` 節(テンプレートの skill がこの形。公式の規則ではない)。
- **automation の案。** prompt は bot の一人称で owner を "my owner" と呼び、skill を名指しする(例: 「Review it with the pr-review-checklist skill and post the findings here, with file and line. Don't comment on GitHub unless my owner said I can.」)。報告することが無いときは黙らせる(テンプレートの傾向)。event を使うなら、その source のコネクタを owner が画面で bot に足す必要がある。
- **権限モード。** 他人が依頼できる bot、外部のメール・issue・メッセージを読む bot は **Ask for approval**(公式)。Orca の既定は Full access。Ask for approval の bot は `orca` の呼び出しで承認待ちになり、承認されるまで run が進まない(bot は `"${ORCA_CLI_COMMAND:-orca}"` の形で呼ぶので、Claude Code が事前に検査できず承認を求める)。schedule や event で無人で走らせるなら、止まった run を誰が承認するかを owner と決める。
- **ツール。** 要るのは必要なコネクタと MCP だけ。Google は要らなければ切る(公式)。

## 3. owner に画面で作ってもらう

owner に頼む操作: サイドバーの Bots の **+** → **New bot** → **Start from scratch**(かテンプレート)。名前・agent・権限モードを設計どおりに選び、Create を押す。event を使うならコネクタも足す。

Create の直後に Home Chat が「Getting set up」で自動的に動き出し、owner の返事を待つ。owner には、仕上げが終わるまで Home Chat に返事をしないよう伝える。

完了の条件: `orca bot list --json` にその名前の bot がある。

## 4. 仕上げる

ホームを特定する: `~/.orca/bots/*/bot.json` のうち `id` が `orca bot list --json` の id と一致するフォルダ。フォルダ名は bot 名と違うことがある(重複すると `-2` が付く)。

- `SOUL.md` を設計案で書き換える。
- `skills/<name>/SKILL.md` を書く。`.claude/skills` と `.agents/skills` は Orca が張る `skills/` へのリンクなので触らない。
- `AGENTS.md`・`CLAUDE.md`・`bot.json` は Orca の生成物で、書いても戻される。`MEMORY.md` は bot が書くもので、owner の規則として残したい事実があるときだけ 1 行足す。
- automation を `orca automations create --bot <name> ... --disabled --json` で作る。調整中は無効にしておく(公式)。event の automation は `orca automations trigger-options --bot <name>` に出る event だけを使う。

完了の条件: 書いた各ファイルを読み戻して中身を確かめ、`orca automations list` に作った automation が出て、「won't fire」が付いていない。

## 5. 1 回走らせて確かめる

各 automation について:

1. `orca automations run <完全な UUID> --json`(precheck を通らずに走る)。
2. `orca automations runs --id <UUID> --json` で run が `skipped_precheck` や失敗になっていないかを見る。`dispatched` のまま報告が出ていることがあるので、終わったかはここでは判断しない。
3. `orca bot chats --bot <name> --json` で、その run のチャット(タイトルは `<automation 名> run <N>`)の `lastSaid` が skill の `## Report` の形になっているかを見る。

owner に結果を見せる。有効にするのは owner が同意してから(`orca automations edit`、フラグは `--help` で確かめる)。最後に、Home Chat に返事をして初回のセットアップを進めてよいと owner に伝える。

完了の条件: すべての automation の run が期待した形の報告を残し、owner がそれを見た。

<!-- 出典: dotfiles リポジトリの docs/research/2026-12-18-orca-bots.md(Orca v1.4.313 のソースと docs)と、同版での実機確認 -->
