# File discovery — keep in step with the files:/exclude: filters in .pre-commit-config.yaml (CI calls these recipes through lint.yml)
# `| tr '\n' ' '` is required: unlike GNU Make's $(shell ...), just's backtick
# variables do NOT collapse embedded newlines to spaces, so without this a
# multi-match `find` would put each path on its own line inside the recipe
# body text instead of space-separating them on one command line.
# It also matters for error handling: GNU Make's $(shell ...) ignores the
# command's exit status, but a failing backtick in just aborts *all* recipes
# (even ones that never reference the variable) with "error: backtick failed
# with exit code 1". `find` can exit non-zero (e.g. an unreadable directory);
# `2>/dev/null` only silences stderr, not the exit code. Piping through `tr`
# (which always exits 0) absorbs that failure. If someone later "simplifies"
# this by dropping the `tr` pipe, or enables `pipefail` via `set shell := [...]`,
# this hard-error mode comes back.
shell_files := `find . -type f \( -name '*.sh' -o -name '*.bash' -o -name 'executable_*' \) \
    ! -name '*.tmpl' ! -name '*.mts' ! -name '*.ts' ! -name '*.mjs' \
    ! -path './node_modules/*' ! -path './.pnpm-store/*' 2>/dev/null | tr '\n' ' '`

tmpl_files := `find . -name '*.tmpl' \
    ! -path './node_modules/*' ! -path './.pnpm-store/*' \
    ! -name '.chezmoi.toml.tmpl' 2>/dev/null | tr '\n' ' '`

js_ts_files := `find . -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.mts' -o -name '*.ts' \) \
    ! -name '*.tmpl' \
    ! -path './node_modules/*' ! -path './.pnpm-store/*' 2>/dev/null | tr '\n' ' '`

json_files := `find . -type f -name '*.json' \
    ! -path './node_modules/*' ! -path './.pnpm-store/*' \
    ! -name 'pnpm-lock.yaml' \
    ! -name 'modify_*' 2>/dev/null | tr '\n' ' '`

# bats の --jobs は GNU parallel を呼ぶ。parallel が無い環境では空にして直列で走らせる
bats_jobs := `command -v parallel >/dev/null 2>&1 && echo "--jobs $(getconf _NPROCESSORS_ONLN)" || true`

# 依存レシピはどれもリポジトリに書き込まないので並列に走らせる。出力は混ざるが、失敗したレシピ名は just が最後に出す
# Run all checks (mirrors CI)
[parallel]
lint: secretlint shellcheck shfmt oxlint oxfmt actionlint zizmor check-composite-actions test-composite-actions test-modify test-scripts check-templates scan-sensitive test-sensitive check-comment-noise test-comment-noise check-conventions test-conventions check-adr-numbers test-adr-numbers check-md-links test-md-links test-pr-context test-harness-scripts check-guarded-paths test-guarded-paths check-rule-ledger check-instruction-size test-instruction-size test-harness-sync check-instructions test-harness-instructions test-global-instructions test-settings-hooks test-guard-contract test-gitconfig test-apm-mcp test-apm-install test-nono-profile test-nono-packs test-onchange-rerun test-source-snapshot test-review-verify test-web-verify-template test-decision-page test-pr-review-guide test-slow-suites test-ci-parity

# 手元の既定の検証。lint: から [group('slow')](Slow Suite)を除いた残りで、一致は test-ci-parity が検査する。
# slow の印は、lint 全体の CPU 時間の大半を占める suite に付ける(`just --list` の [slow] が一覧)。
# slow のレシピも CI では lint.yml が必ず回すので、Slow Suite の関門は PR の CI。Slow Suite が検査する対象を変えた push では、
# pre-push フック(scripts/slow-suites-for-files.sh)が該当のレシピを走らせる。手元で先に流すなら `just lint` か個別のレシピ。
# Run all checks except the slow suites (the default local check; CI runs them all)
[parallel]
lint-fast: secretlint shellcheck shfmt oxlint oxfmt actionlint zizmor check-composite-actions test-composite-actions test-modify check-templates scan-sensitive test-sensitive check-comment-noise test-comment-noise check-conventions test-conventions check-adr-numbers test-adr-numbers check-md-links test-md-links test-pr-context check-guarded-paths test-guarded-paths check-rule-ledger check-instruction-size test-instruction-size test-harness-sync check-instructions test-harness-instructions test-global-instructions test-settings-hooks test-guard-contract test-gitconfig test-apm-mcp test-apm-install test-nono-profile test-nono-packs test-onchange-rerun test-source-snapshot test-review-verify test-web-verify-template test-decision-page test-pr-review-guide test-slow-suites test-ci-parity

# Scan for leaked secrets
@secretlint:
    pnpm exec secretlint '**/*'

# Lint shell scripts
shellcheck:
    #!/usr/bin/env bash
    if command -v shellcheck >/dev/null 2>&1; then
        if [ -n "{{shell_files}}" ]; then
            echo "Running shellcheck..."
            shellcheck -x {{shell_files}}
        else
            echo "No shell files found"
        fi
    else
        echo "WARNING: shellcheck not found, skipping"
    fi

# Check shell script formatting
shfmt:
    #!/usr/bin/env bash
    if command -v shfmt >/dev/null 2>&1; then
        if [ -n "{{shell_files}}" ]; then
            echo "Running shfmt..."
            shfmt -d -i 4 {{shell_files}}
        else
            echo "No shell files found"
        fi
    else
        echo "WARNING: shfmt not found, skipping"
    fi

# Lint JS/TS files
oxlint:
    #!/usr/bin/env bash
    if [ -n "{{js_ts_files}}" ]; then
        echo "Running oxlint..."
        pnpm exec oxlint {{js_ts_files}}
    else
        echo "No JS/TS files found"
    fi

# Check JS/TS and JSON formatting
oxfmt:
    #!/usr/bin/env bash
    if [ -n "{{js_ts_files}}{{json_files}}" ]; then
        echo "Running oxfmt..."
        pnpm exec oxfmt --check {{js_ts_files}} {{json_files}}
    else
        echo "No JS/TS or JSON files found"
    fi

# Lint GitHub Actions workflows (syntax + types)
actionlint:
    #!/usr/bin/env bash
    if command -v actionlint >/dev/null 2>&1; then
        echo "Running actionlint..."
        actionlint
    else
        echo "WARNING: actionlint not found, skipping"
    fi

# actionlint does not shellcheck composite actions' run: scripts — see the script header
@check-composite-actions:
    bash scripts/check-composite-actions.sh

# Smoke test check-composite-actions.sh. LC_ALL=C for the same bats-core locale
# bug as test-scripts: this suite's @test names are in Japanese.
@test-composite-actions:
    LC_ALL=C pnpm exec bats test/check-composite-actions.bats

# Security audit GitHub Actions workflows and local actions
zizmor:
    #!/usr/bin/env bash
    if command -v zizmor >/dev/null 2>&1; then
        echo "Running zizmor..."
        zizmor .github/
    else
        echo "WARNING: zizmor not found, skipping"
    fi

# Smoke test modify_ scripts
@test-modify:
    pnpm exec bats test/modify-karabiner.bats

# LC_ALL=C works around a bats-core locale bug: under some locales, @test names
# containing non-ASCII characters (notify.bats and
# secretlint-guard.bats have Japanese test names)
# register under a different name than they're looked up by, causing spurious
# "unknown test name" failures (notify.bats: 23 -> 16 executed).
# Smoke test hook scripts(ネイティブサンドボックス smoke test の driver / probe も偽の claude で検査する)
[group('slow')]
@test-scripts:
    LC_ALL=C pnpm exec bats {{ bats_jobs }} test/notify.bats test/worktree-include.bats test/git-push-guard.bats test/curl-localhost-guard.bats test/secretlint-guard.bats test/shell-reader.bats test/native-sandbox-smoke.bats test/issue-linkage-scope.bats test/issue-linkage-guard.bats test/issue-linkage-create-issue.bats test/pr-body-review-writeback.bats test/review-verify-checks.bats test/sandbox-zsh.bats test/claude-code-zsh.bats

# Validate chezmoi templates
check-templates:
    #!/usr/bin/env bash
    # .profile で分岐するテンプレートは、描画した側の分岐しか実行時に評価されない。
    # 構文エラーは分岐に関係なく parse で落ちるが、未描画の分岐内の実行時エラー
    # (存在しないキーの参照など)は落ちないので、全 Machine Profile の fixture で描画する。
    # 描画(写し・Machine Profile の一覧・chezmoi が無いときに skip せず失敗させること)は描画の module
    # (scripts/chezmoi-render.bash)が持つ。写しを作る作業ディレクトリとその後始末はこの recipe が持つ。
    # *.json.tmpl の JSON の検査は描画ではなく検査なので、module に入れずここに置く
    source scripts/chezmoi-render.bash || { echo "FAIL: 描画の module を読み込めない"; exit 1; }
    work=$(mktemp -d "${TMPDIR:-/tmp}/chezmoi-render-XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
    trap 'rm -rf "$work"' EXIT
    render_init "$work" || { echo "FAIL: 描画の module を初期化できない(chezmoi が無いか、source の写しを作れない。check-templates は skip しない)"; exit 1; }
    profiles=$(render_profiles) || { echo "FAIL: no fixture matches test/fixtures/chezmoi-*.toml"; exit 1; }
    echo "Validating chezmoi templates..."
    fail=0
    while IFS= read -r profile; do
        for file in {{tmpl_files}}; do
            rendered=$(render_template "$profile" "$file") || { echo "FAIL: [$profile] $file (render)"; fail=1; continue; }
            case "$file" in
                *.json.tmpl)
                    printf '%s\n' "$rendered" | jq -e . >/dev/null || { echo "FAIL: [$profile] $file (invalid JSON)"; fail=1; }
                    ;;
            esac
        done
    done <<<"$profiles"
    if [ "$fail" -eq 1 ]; then exit 1; fi
    echo "PASS: all templates valid (profiles: ${profiles//$'\n'/ })"

# No file list is passed: the script does its own repo-wide walk, which also
# keeps the prune list in one place.
# `just --list` shows only the LAST comment line, so keep the one-line
# description last — a trailing rationale line becomes the listed description.
# Scan every file for PII, credentials, absolute paths, and literal work-org names
@scan-sensitive:
    bash scripts/scan-sensitive-info.sh

# Smoke test scan-sensitive-info.sh
@test-sensitive:
    pnpm exec bats test/scan-sensitive-info.bats

# ファイル名は渡さない。スクリプトが `git ls-files` を自分で走査する。
# コードコメントのノイズ(計画の内部番号・経緯の番号・前の版との比較・存在しないパス)と、指示ファイルの経緯の記述(経緯の番号・前の版との比較・出来事の日付)を検出する
@check-comment-noise:
    bash scripts/check-comment-noise.sh

# LC_ALL=C は bats-core のロケールのバグを避けるため(@test 名が日本語)。
# check-comment-noise.sh のスモークテスト
@test-comment-noise:
    LC_ALL=C pnpm exec bats test/check-comment-noise.bats

# 構文木と構造で判定できるリポジトリの規約(シェルスクリプト・run_ スクリプト・Renovate・CI・bats の書き方)を検査する。規約の一覧と理由は scripts/check-conventions.sh と scripts/check-conventions/
@check-conventions:
    bash scripts/check-conventions.sh

# LC_ALL=C は bats-core のロケールのバグを避けるため(@test 名が日本語)。
# check-conventions.sh のテスト
@test-conventions:
    LC_ALL=C pnpm exec bats test/check-conventions.bats

# docs/adr/ に同じ番号の ADR が無いかを検査する
@check-adr-numbers:
    bash scripts/check-adr-numbers.sh

# LC_ALL=C は bats-core のロケールのバグを避けるため(@test 名が日本語)。
# check-adr-numbers.sh のテスト
@test-adr-numbers:
    LC_ALL=C pnpm exec bats test/check-adr-numbers.bats

# git 管理下の Markdown の相対リンクが git 管理下のパスを指すことを検査する(見るリンクと解決の規則は check-md-links.mjs のヘッダコメント)
@check-md-links:
    node scripts/check-md-links.mjs

# check-md-links.mjs のテスト(LC_ALL=C は @test 名が日本語のため)
@test-md-links:
    LC_ALL=C pnpm exec bats test/check-md-links.bats

# Smoke test pr-context.sh. LC_ALL=C for the same bats-core locale bug as
# test-scripts: this suite's @test names are in Japanese.
@test-pr-context:
    LC_ALL=C pnpm exec bats test/pr-context.bats

# review-verify ワークフローの判定ロジックを、agent を stub にして検証する
@test-review-verify:
    node --test test/review-verify-workflow.test.mjs

# decision-page の貼り戻しの形と build.mjs のデータ検査
@test-decision-page:
    node --test test/decision-page.test.mjs

# pr-review-guide の材料集め(collect.sh)と guide.json の検査・ページの組み立て(build.mjs)
@test-pr-review-guide:
    node --test test/pr-review-guide.test.mjs

# web-verify のテンプレートを scaffold したスイートで globalSetup が seed を読み込めるか
@test-web-verify-template:
    LC_ALL=C pnpm exec bats test/web-verify-template.bats

# Needs mikefarah yq v4 — fails (not skips) without it, so CI cannot pass vacuously.
# Check that lint.yml runs exactly the lint: recipes minus local-only, and lint-fast: is lint: minus slow
@test-ci-parity:
    LC_ALL=C pnpm exec bats test/ci-parity.bats

# slow-suites-for-files.sh(pre-push で、push が変えた Slow Suite だけを走らせる)のテスト。LC_ALL=C は @test 名が日本語のため
@test-slow-suites:
    LC_ALL=C pnpm exec bats test/slow-suites-for-files.bats

# LC_ALL=C for the same bats-core locale bug as test-scripts: the weekly-job
# tests in briefing / doctor / weekly have Japanese @test names.
# Smoke test harness loop scripts (reflect-trigger, health lib, integrity lib, Loop PR lib, review outcome lib, PR body lib, Loop Stall lib, briefing, doctor, weekly job, failure detector, pending selection, failure classifier, failure rates, eval cases, rule ledger, verdict CLI)
[group('slow')]
@test-harness-scripts:
    LC_ALL=C pnpm exec bats {{ bats_jobs }} test/harness-reflect-trigger.bats test/harness-health.bats test/harness-integrity.bats test/harness-loop-pr.bats test/harness-review-outcome.bats test/harness-pr-body.bats test/harness-loop-stalls.bats test/harness-briefing.bats test/harness-doctor.bats test/harness-weekly.bats test/harness-detect-failures.bats test/harness-select-pending.bats test/harness-classify-failures.bats test/harness-failure-rates.bats test/harness-eval-cases.bats test/harness-rule-ledger.bats test/harness-verdict.bats

# 人の PR とローカルの通常のブランチでは何も判定せずに通る。CI の base は merge commit の第 1 親。
# 自己改善ループの PR(ブランチ名 harness/review-*)が Guarded Path に触れていたら落とす
@check-guarded-paths:
    bash scripts/check-guarded-paths.sh

# LC_ALL=C は bats-core のロケールのバグを避けるため(@test 名が日本語)。
# check-guarded-paths.sh のテスト
@test-guarded-paths:
    LC_ALL=C pnpm exec bats test/check-guarded-paths.bats

# リポジトリの Rule Ledger の記録の形を検査する(形と置き場の正本は harness-rule-ledger.sh。置き場は repo-dir で引く)
@check-rule-ledger:
    dir=$(bash dot_claude/scripts/executable_harness-rule-ledger.sh repo-dir) && bash dot_claude/scripts/executable_harness-rule-ledger.sh check "$dir"

# ルールと指示のファイルと skill の本文(SKILL.md)のファイルごとのサイズ上限(上限と根拠は scripts/instruction-size-limits.txt)
@check-instruction-size:
    bash scripts/check-instruction-size.sh

# 同じ上限で、HEAD を origin/main とマージした結果を測る(CI が測るのはマージ結果)。fetch するので lint には入れず、pre-push で走る
@check-instruction-size-merged:
    bash scripts/check-instruction-size-merged.sh

# LC_ALL=C は test-scripts と同じ bats-core のロケールの不具合の回避。
# check-instruction-size.sh と check-instruction-size-merged.sh のテスト(テンプレートを描画するテストがあるので chezmoi が要る)
@test-instruction-size:
    LC_ALL=C pnpm exec bats test/check-instruction-size.bats test/check-instruction-size-merged.bats

# Smoke test the harness sync/check seam (harness/bin/harness.sh)
@test-harness-sync:
    LC_ALL=C pnpm exec bats {{ bats_jobs }} test/harness-sync.bats

# Not part of `lint` — `lint` only checks for drift, it never rewrites tracked files.
# Regenerate CLAUDE.md / AGENTS.md / .cursor/rules from harness/modules/ + project.json
@harness-sync:
    bash harness/bin/harness.sh sync --manifest harness/project.json \
        --root {{ justfile_directory() }} --source-dir {{ justfile_directory() }}

# --no-probe skips the Capability Probe because CI has no claude/codex/cursor
# installed; the skip is printed, so a green run never claims the products loaded.
# Fail if a generated agent instruction Target was hand-edited
@check-instructions:
    bash harness/bin/harness.sh check --manifest harness/project.json \
        --root {{ justfile_directory() }} --source-dir {{ justfile_directory() }} --no-probe

# Smoke test the project instruction sync (compose adapter, --no-probe, generated Targets)
@test-harness-instructions:
    LC_ALL=C pnpm exec bats test/harness-instructions.bats

# Needs chezmoi — the suite fails (not skips) without it, so a green run never
# claims the templates rendered when they were never executed.
# Smoke test the global instruction composition (~/.claude/CLAUDE.md + ~/.codex/AGENTS.md)
@test-global-instructions:
    LC_ALL=C pnpm exec bats test/global-instructions.bats

# Needs chezmoi — fails (not skips) without it, for the same reason as above.
# Contract test for the hook wiring in the rendered ~/.claude/settings.json (guards, script paths, deny fallback, orca)。改善ループの入口(briefing / reflect トリガー)の配線も見る
@test-settings-hooks:
    LC_ALL=C pnpm exec bats test/settings-hooks.bats test/harness-hook-wiring.bats

# Needs chezmoi — fails (not skips) without it, for the same reason as test-settings-hooks.
# Contract test for the startup promises every PreToolUse guard keeps (lib / jq / stdin / HOME failures), plus the guard list vs. the rendered wiring
@test-guard-contract:
    LC_ALL=C pnpm exec bats test/guard-contract.bats

# Needs chezmoi — fails (not skips) without it, for the same reason as above.
# Push without writing upstream to .git/config, through the rendered ~/.gitconfig + claude-code.inc
@test-gitconfig:
    LC_ALL=C pnpm exec bats test/gitconfig.bats

# The static Source checks always run; the behaviour checks need the apm CLI and
# skip without it — bats prints the skip reason, so a green run never claims the
# distribution was measured when apm was absent.
# Smoke test the MCP distribution to claude + codex (dot_apm/apm.yml + install script)
@test-apm-mcp:
    LC_ALL=C pnpm exec bats test/apm-mcp-distribution.bats

# The de-link / install / re-link logic around ~/.claude.json. Drives a fake apm
# against a fake home, so no real apm or nono is involved.
@test-apm-install:
    LC_ALL=C pnpm exec bats test/apm-install-global.bats

# Validate the nono sandbox profile (local only — CI does not install nono)
[group('local-only')]
@test-nono-profile:
    pnpm exec bats test/nono-profile.bats

# LC_ALL=C は test-scripts と同じ bats-core のロケールの不具合のため(この suite の @test 名は日本語)。
# chezmoi が必要。「写しを source にした描画は…」のケースと test/chezmoi-render.bats(描画の module)は、chezmoi が無いと skip せず fail する
# Test the working-tree snapshot that chezmoi-reading checks pass as --source, and the render module built on it
@test-source-snapshot:
    LC_ALL=C pnpm exec bats test/chezmoi-source-snapshot.bats test/chezmoi-render.bats

# The nono pack sync script drives a fake nono. Local only: the template is
# darwin-only, so it renders empty on the ubuntu CI runner (the suite skips there).
# Smoke test the nono pack sync script (version hash + pull/update)
[group('local-only')]
@test-nono-packs:
    LC_ALL=C pnpm exec bats test/nono-packs-script.bats

# ネイティブ Bash サンドボックス(素の claude の経路)の振る舞いを claude -p のプローブで確かめる。
# 素のターミナル(サンドボックスの外)で人間が実行する。API 費用がかかり、サンドボックスの内側では
# 意味を持たないので lint と CI には入れない。検証対象はブランチの source ではなくデプロイ済みの ~/.claude/settings.json
# Smoke test the native Bash sandbox via claude -p (paid; run from a plain terminal)
[group('local-only')]
@smoke-native-sandbox:
    bash scripts/native-sandbox-smoke.sh

# 道具が無いと skip する run_onchange_ スクリプトが、道具が PATH に現れた後の apply で再実行されるかを描画で見る。
# Local only: 対象のテンプレートに darwin-only のものがあり、ubuntu の CI では描画が空になる(suite は skip する)。
# Check that tool-guarded run_onchange_ scripts re-render once the tool appears on PATH
[group('local-only')]
@test-onchange-rerun:
    LC_ALL=C pnpm exec bats test/onchange-tool-on-path.bats

# chezmoi apply は brew を呼ばないので、Brewfile のパッケージはこのレシピで入れる(理由は README.md の Setup 節)。
# --no-upgrade でも、依存を満たすために brew install が上げることはある
# Install the Brewfile packages that are not installed yet (does not upgrade installed ones)
brew-install:
    brew bundle install --no-upgrade --file=darwin/Brewfile
