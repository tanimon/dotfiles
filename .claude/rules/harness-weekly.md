---
date: 2026-10-04
trigger: "週次ジョブの記述が dot_claude/scripts/CLAUDE.md のサイズ上限に達し、後続の変更が挙動を書き足せなかった"
paths:
  - "dot_claude/scripts/executable_harness-weekly.sh"
  - "dot_claude/scripts/executable_harness-briefing.sh"
  - "dot_claude/scripts/executable_harness-doctor.sh"
  - "dot_claude/scripts/lib/harness-*.bash"
  - "dot_claude/scripts/executable_harness-classify-failures.sh"
  - "dot_claude/scripts/executable_harness-failure-rates.sh"
  - "dot_claude/scripts/harness-failure-patterns.json"
  - "dot_claude/scripts/executable_harness-eval-cases.sh"
  - "dot_claude/scripts/harness-eval-plugin/**"
  - "dot_claude/scripts/executable_harness-rule-ledger.sh"
  - "dot_claude/scripts/executable_harness-verdict.sh"
  - "dot_claude/scripts/executable_harness-select-pending.sh"
  - "dot_claude/scripts/executable_harness-detect-failures.sh"
  - "test/harness-rule-ledger.bats"
  - "test/harness-eval-cases.bats"
  - "test/harness-classify-failures.bats"
  - "test/harness-failure-rates.bats"
  - "test/harness-weekly.bats"
  - "test/harness-verdict.bats"
  - "test/harness-select-pending.bats"
  - "test/harness-detect-failures.bats"
  - "test/harness-health.bats"
  - "test/harness-integrity.bats"
  - "test/harness-loop-pr.bats"
  - "test/harness-loop-stalls.bats"
  - "test/harness-briefing.bats"
  - "test/harness-doctor.bats"
  - "private_Library/LaunchAgents/local.dotfiles.harness-weekly.plist.tmpl"
  - ".chezmoiscripts/run_onchange_after_darwin-register-harness-weekly.sh.tmpl"
  - "dot_claude/skills/harness-review/**"
  - "dot_claude/skills/harness-reflect/**"
---

# Weekly harness job

週次ジョブの入口は `dot_claude/scripts/executable_harness-weekly.sh`(ADR 0012・0019)。振る舞いの正本は次のヘッダにあり、ここには写さない。

| 何を | 正本 |
|---|---|
| 起動(launchd・nono・`--allow-cwd` を付けない理由・PATH・`RunAtLoad`) | plist の先頭コメント |
| 工程・成功の判定・heartbeat・lock・自分のセッションの除外・Issue・ログ | 入口スクリプトのコメント |
| 選別の経路・Metrics-only PR・記録の commit・前の run の未公開の採用 | `lib/harness-loop-pr.bash` のヘッダと各入口のコメント |
| 選別の結果ファイル・Deploy-only Fix | `lib/harness-review-outcome.bash` のヘッダ |
| PR 本文の節 | `lib/harness-pr-body.bash` のヘッダ |
| claude の後に使うファイルの照合(Integrity Snapshot)と残存リスク | `lib/harness-integrity.bash` のヘッダ |
| heartbeat と停止の判定 | `lib/harness-health.bash` のヘッダ |
| Loop Stall | `lib/harness-loop-stalls.bash` のヘッダ |
| 入力の選別・分類・週の再発率・Eval Case(残存リスクを含む)・Rule Ledger・Verdict | 各 `executable_harness-*.sh` のヘッダ |
| 実測(書き換え方ごとの効き方・予算・nono の内側の前提・Eval Case) | `docs/solutions/developer-experience/harness-weekly-job-measurements.md` |

コードからは読めない判断:

- **実行中の書き換えで塞いでいない範囲**: 入口スクリプトについて塞いだのは実行中の run だけで、書き換えた内容は次の週の run が nono の内側で実行する(ADR 0012 で受容)。入口スクリプトが呼ぶ別のスクリプトは呼ぶたびにディスクから読まれるので、Integrity Snapshot の照合だけが守る。`source` する lib は claude の起動より前に読み込みと実行を終えるので後からの書き換えがその run に効かない、というのは仕組みからの判断で、実測はしていない。
- **前の run の未公開の採用を `state.json` に入れない**: trigger と review も `state.json` を書き換えるので lost update になる。
- **lock は週次ジョブ同士しか防がない**: 対話の `/harness-reflect`・`/harness-review` と同時に走ると pending と queue が競合し、それらが検出件数か Rule Ledger の記録を書けば Integrity Snapshot に当たってその run は失敗する。土曜 10:00 の起動と手動の reflect が重なる場合に限るので受容している。
- **Eval Case は nono の内側でだけ評価する**: nono の外で評価すると、nono の内側から書ける plugin のフックを境界の外で無人実行することになる(ADR 0012 本文の「nono の外で動かす」は採らなかった)。そのため `allowed_tools` に Bash を入れたケースは「評価できなかった」になる。
- `claude -p` の Bash ツールが nono の内側でも親の環境変数(`HARNESS_REVIEW_RUN`)を引き継ぐことは #492 で実測した。
