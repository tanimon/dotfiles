---
name: orca-bot
description: Orca IDE の bot を設計し、owner が画面で作った後にホームのファイルと schedule の automation を仕上げて、1 回走らせて動作を確かめる。event で起動する automation は扱わない。「orca の bot を作りたい」「こういう仕事をする bot を Orca に置きたい」と頼まれたときに使う。既存の bot のチャットの中で、bot として動いているときには使わない(そこでは Orca が渡す手引きに従う)。
---

# orca-bot

bot は「記録」(Orca のランタイムストア)と「ホーム」(`~/.orca/bots/<folder>/`)でできている。記録を作れるのは owner が画面で Create を押したときだけで、CLI の `orca bot create` は拒否される。だからこの skill は 3 段になる: エージェントが設計する → owner が画面で作る → エージェントが仕上げて確かめる。

`orca` コマンドは Claude Code のサンドボックスの中では Orca のソケットに繋がらない(EPERM)。`orca` を呼ぶ Bash は毎回サンドボックスの外で実行し、権限の確認を経る。`~/.orca/bots/` への書き込みも同じ。

**対象は schedule の automation(`--trigger`)と、automation を持たず依頼されたときだけ動く bot。event の automation(`--on`)は作らない。** event の経路は確かめられていない:

- Slack・GitHub・Linear の event だけで起動する automation は、結果の送り先(`--results-to`)の既定が event の thread になり、bot の最後のメッセージがその PR や issue に投稿されうる。
- 手で走らせた run は thread の外で走るので、本番の送り先を手順 5 で確かめられない。無効のまま作った automation は event を受け取らないので、手で走らせても prompt に event が入らない。
- event は Orca Cloud を通って届くが、この skill を確かめたマシンは Orca Cloud にサインインしておらず、event の automation を作れていない。

owner の仕事が event を要するなら、この skill では作らないことと上の理由を伝える。schedule で代わりが利くか(例: 「レビュー依頼が来たら」を「平日の朝に、レビュー待ちの PR をまとめて見る」にする)を owner に聞き、受け入れられなければ event の automation は owner に任せて、この skill は bot の作成と仕上げまでにする。

## 1. 版の手引きを読む

コマンドの綴りと event の種類は Orca の版で変わる。この skill に一覧は写していないので、最初に手元の Orca から読む:

- `orca skills get orca-cli --reference bots` と `--reference automations`
- `orca automations create --help`
- `orca automations trigger-options`(`--bot` 無し。bot を作る前に、サンドボックスの中でも打てる)。event の名前の一覧。owner の言う「いつ」が event に当たるかを、手順 2 で見分けるのに使う。

完了の条件: 以降で使うコマンドとフラグを、すべてこの出力で確かめた。owner の「いつ」が event に当たるかを、この一覧で判断できる。

## 2. 設計する

owner と話して次を決め、1 つの設計案として見せる。owner の承認で完了。

- **1 bot 1 仕事。** 仕事が 2 つ出てきたら bot を 2 つにする。
- **最初の依頼の 4 要素**(公式): いつ(schedule・依頼されたとき。event は対象外。冒頭を参照)、何を(1 文)、どこに報告するか、何を owner に聞くか。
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
- **automation の案。** schedule だけ。prompt は bot の一人称で owner を "my owner" と呼び、skill を名指しする(例: 「Check the pull requests waiting on my owner's review with the pr-review-checklist skill and post the findings here, with file and line. Don't comment on GitHub unless my owner said I can.」)。報告することが無いときは黙らせる(テンプレートの傾向)。
- **権限モード。** 他人が依頼できる bot、外部のメール・issue・メッセージを読む bot は **Ask for approval**(公式)。Orca の既定は Full access。Ask for approval の bot は `orca` の呼び出しで承認待ちになり、承認されるまで run が進まない(bot は `"${ORCA_CLI_COMMAND:-orca}"` の形で呼ぶので、Claude Code が事前に検査できず承認を求める)。schedule で無人で走らせるなら、止まった run を誰が承認するかを owner と決める。
- **ツール。** 要るのは必要なコネクタと MCP だけ。Google は要らなければ切る(公式)。

## 3. owner に画面で作ってもらう

owner に頼む操作: サイドバーの Bots の **+** → **New bot** → **Start from scratch**(かテンプレート)。名前・agent・権限モードを設計どおりに選び、Create を押す。bot が GitHub などを読むなら、そのコネクタも足す。

Create の直後に Home Chat が「Getting set up」で自動的に動き出し、owner の返事を待つ。owner には、仕上げが終わるまで Home Chat に返事をしないよう伝える。

完了の条件: `orca bot list --json` にその名前の bot がある。

## 4. 仕上げる

ホームを特定する: `~/.orca/bots/*/bot.json` のうち `id` が `orca bot list --json` の id と一致するフォルダ。フォルダ名は bot 名と違うことがある(重複すると `-2` が付く)。

- `SOUL.md` を設計案で書き換える。
- `skills/<name>/SKILL.md` を書く。`.claude/skills` と `.agents/skills` は Orca が張る `skills/` へのリンクなので触らない。
- `AGENTS.md`・`CLAUDE.md`・`bot.json` は Orca の生成物で、書いても戻される。`MEMORY.md` は bot が書くもので、owner の規則として残したい事実があるときだけ 1 行足す。
- automation を `orca automations create --bot <name> --trigger ... --disabled --json` で作る。`--on` は付けない。調整中は無効にしておく(公式)。テンプレートから作った bot は Create の時点で schedule の automation を持っていることがあるので、作る前に `orca automations list` で確かめ、あればそれを直す。

完了の条件: 書いた各ファイルを読み戻して中身を確かめ、`orca automations list` に作った automation が出ている。

## 5. 1 回走らせて確かめる

各 automation について:

1. `orca automations run <完全な UUID> --json`(precheck を通らずに走る)。
2. `orca automations runs --id <UUID> --json` で、その run の `status` を見る。報告は run が終わったときに `outputSnapshot.content` に入り、終わるまでは空。
   - `completed` で `content` がある: `content` が skill の `## Report` の形になっているかを見る。`truncated` が true なら、一覧の出力は 8,000 文字で切られているので、全文は owner に画面で見てもらう。
   - `completed` で `content` が無い: bot は報告せずに黙った。報告することが無い状況なら期待どおり。そうでなければ prompt と skill を見直す。
   - `dispatch_failed` や `skipped_precheck`: 失敗。`error` を読む。
   - `dispatched` のまま: まだ終わっていない。Ask for approval の bot は承認待ちでここに留まる。間を置いて読み直し、変わらなければ、その run のチャットを owner に画面で見てもらう。チャットは `orca bot chats --bot <name> --json` の、`id` が run の `chatSessionId` と同じもの。

   `bot chats` の `lastSaid` は最後の発言を 200 文字・1 行に縮めた抜粋で、run の後にそのチャットで話すと別の返事に変わる。報告の形の判定には使わない。

owner に結果を見せる。有効にするのは owner が同意してから(`orca automations edit`、フラグは `--help` で確かめる)。最後に、Home Chat に返事をして初回のセットアップを進めてよいと owner に伝える。

完了の条件: すべての automation の run が `completed` になり、`outputSnapshot.content`(黙ったのが期待どおりなら空)が期待した形で、owner がそれを見た。`dispatched` から進まない run は、owner が画面でチャットを見て判断した。

<!-- 出典: dotfiles リポジトリの docs/research/2026-12-18-orca-bots.md(Orca v1.4.313 のソースと docs)と、同版での実機確認 -->
