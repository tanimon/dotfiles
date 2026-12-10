## Verification

```sh
just lint-fast                 # 手元の既定。全件は `just lint`
chezmoi apply --dry-run --source "$(pwd)"   # この branch が配置するものを見る(素だと main を見る)
```

`just --list` enumerates the individual recipes with their descriptions — do not maintain a copy of that list here, it drifts. Every recipe `lint` depends on is also run by CI except those in the `local-only` group (`just --list` shows them under `[local-only]`), so `just lint` is a superset of CI's recipe set. A recipe goes in that group only when CI cannot run it (nono is not installed there; a darwin-only template renders empty on ubuntu). `lint-fast` also skips the `slow` group: after changing what a `[slow]` recipe tests, run that recipe too. `just test-ci-parity` fails when `lint.yml` and `lint:` disagree in either direction, so a new suite must be added to both — job steps get their tools from `.github/actions/setup-lint`, the only place action pins are written (tool versions: `mise.toml`, ADR 0023) — except `actions/checkout`, which every job must run before it can read the local action (ADR 0013). Green locally still does not guarantee green in CI: CI runs on ubuntu (GNU coreutils), and BSD/GNU differences in `stat` / `sed` / `grep` can turn CI red while local is green. After pushing, check the PR's CI before reporting done.

Note: shellcheck, shfmt, oxlint, and oxfmt cannot lint `.tmpl` files (Go template syntax is incompatible). For similar past issues, search `docs/solutions/`.

検証コマンドは手で組まない。`shellcheck -x <files>` や `shfmt -i 4 -d <files>` を並べず `just lint` か個別レシピを呼ぶ — 手組みは対象の漏れや `-i 4` の落としで CI と静かにずれる。ブランチ / PR の状態も同じ理由で `bash scripts/pr-context.sh` を使う。

繰り返された誤りのうち仕組みが止めるものは、[ルールと強制の仕組みの対応表](docs/agents/rule-enforcement.md)に載せる。訂正を受けたら、文書を足す前にまず強制の仕組みを作れないかを考え、作ったらこの表に 1 行足す。
