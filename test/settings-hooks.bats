# ~/.claude/settings.json の hook 配線の契約テスト。
#
# guard hook(git-push-guard / curl-localhost-guard / package-install-guard / issue-linkage-guard)は ADR 0009 の強制点だが、
# 未配線だと無出力=判定なしでフェイルオープンする。script 単体のテスト
# (test/git-push-guard.bats / test/curl-localhost-guard.bats / test/package-install-guard.bats)は配線を見ないので、
# hooks ブロックから登録を消しても他の suite は緑のまま通る。この suite がその穴を塞ぐ。
#
# 描画は test/helpers/render.bash を通し、その結果を jq で見る。Source の
# 文字列を直接 grep しないのは、テンプレートのコメントや分岐を通った後の実体が
# Claude Code の読むものだから。hook が呼ぶ script の配置だけは同じ fixture で
# `chezmoi source-path` に解決させる(.chezmoiignore と属性 prefix の解釈を chezmoi に任せるため)。
#
# chezmoi が無いときに skip せず失敗させるのは seam(test/helpers/render.bash)が担う。
# 描画は suite 全体で 1 回だけ行う(どの test も同じ描画結果を読むだけなので)。
setup_file() {
    load 'helpers/render'
    export REPO="$RENDER_REPO"
    export TMPDIR="$BATS_FILE_TMPDIR/tmp"
    mkdir -p "$TMPDIR"
    export DEST="$BATS_FILE_TMPDIR/home"
    mkdir -p "$DEST"
    export SETTINGS="$BATS_FILE_TMPDIR/settings.json"
    render_template personal "$REPO/dot_claude/settings.json.tmpl" >"$SETTINGS"
}

setup() {
    load 'helpers/setup'
    # render_chezmoi を @test から呼ぶため(setup_file で読み込んだ関数は @test に届かない)
    load 'helpers/render'
}

# guard_registrations NAME: PreToolUse で NAME を呼ぶ hook エントリを 1 行 1 JSON で出す。
# extra は type / command / timeout 以外のキー(`async: true` は判定を捨てて
# バックグラウンドで走らせ、`if` は起動条件を絞る — どちらも配線を残したまま guard を無効化する)
guard_registrations() {
    jq -c --arg cmd "\"\$HOME/.claude/scripts/$1.sh\"" '
        .hooks.PreToolUse[]
        | . as $group
        | .hooks[]
        | select((.command // "") | contains($cmd))
        | {matcher: $group.matcher, type, command, timeout, exact: (.command == $cmd),
            extra: (keys - ["type", "command", "timeout"])}
    ' "$SETTINGS"
}

@test "描画結果が JSON として読める" {
    run jq -e '.hooks | type == "object"' "$SETTINGS"
    assert_success
}

# 配線が全部残っていても、この 1 行で全 hook が止まり guard ごとフェイルオープンする
@test "disableAllHooks で hook 全体を止めていない" {
    run jq -e '(.disableAllHooks // false) == false' "$SETTINGS"
    assert_success
}

# guard ごとの契約: PreToolUse / matcher Bash / 1 回だけ / wrapper なしの直接呼び出し / timeout あり /
# async や if のような起動・判定を変えるキーを持たない。
# 直接呼び出しを要求する理由は settings.json.tmpl の該当コメントにある:
# `mkdir -p … && script 2>>log` の形はログの失敗でスクリプト自体が走らず、
# 判定なし=フェイルオープンに化ける。
assert_guard_wired() {
    run guard_registrations "$1"
    assert_success
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ] ||
        fail "$1 の PreToolUse 登録がちょうど 1 つではない: $output"
    run jq -e '.matcher == "Bash" and .type == "command" and .exact
        and (.timeout | type == "number" and . > 0) and .extra == []' <<<"$output"
    assert_success
}

@test "git-push-guard が PreToolUse の Bash に直接配線されている" {
    assert_guard_wired git-push-guard
}

@test "curl-localhost-guard が PreToolUse の Bash に直接配線されている" {
    assert_guard_wired curl-localhost-guard
}

@test "package-install-guard が PreToolUse の Bash に直接配線されている" {
    assert_guard_wired package-install-guard
}

@test "issue-linkage-guard が PreToolUse の Bash に直接配線されている" {
    assert_guard_wired issue-linkage-guard
}

@test "hook が呼ぶ script はすべて chezmoi が実行可能として配置する" {
    # 拡張子と subdirectory を問わず拾う(lib/ 配下や .sh 以外を呼ぶ hook も検査から漏らさない)
    run jq -r '[.hooks[][].hooks[] | (.command // "")
        | scan("\\.claude/scripts/([A-Za-z0-9._/-]+\\.[A-Za-z0-9]+)") | .[0]] | unique[]' "$SETTINGS"
    assert_success
    local scripts="$output"
    # 抽出が空なら検査が空振りする。guard 4 本は必ず含まれる
    assert_line git-push-guard.sh
    assert_line curl-localhost-guard.sh
    assert_line package-install-guard.sh
    assert_line issue-linkage-guard.sh
    local name source
    while IFS= read -r name; do
        # Source の有無を自前の命名規則で推測せず chezmoi に解決させる。
        # .chezmoiignore で除外された target も "not managed" で失敗するので、
        # 「Source はあるがデプロイされない」も捕まえる
        source=$(render_chezmoi personal source-path --destination "$DEST" "$DEST/.claude/scripts/$name") ||
            fail "hook が呼ぶ $name を chezmoi が配置しない(Source が無いか .chezmoiignore で除外されている)"
        # executable_ 属性が無いと chezmoi は実行権限なしで配置し、hook は起動できない
        case "${source##*/}" in
        *executable_*) ;;
        *) fail "hook が呼ぶ $name の Source $source に executable_ 属性が無い" ;;
        esac
    done <<<"$scripts"
}

# hook が未配線・クラッシュしたときの最後の砦(settings.json.tmpl の deny のコメント参照)
@test "force push の先頭フラグ形が permissions.deny に残っている" {
    local rule
    for rule in 'Bash(git push --force-with-lease:*)' 'Bash(git push --force:*)' 'Bash(git push -f:*)'; do
        jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$SETTINGS" >/dev/null ||
            fail "permissions.deny に $rule が無い"
    done
}

# 確認が要る綴りはフックが判定する(ADR 0009)。ask に戻すと、日常の push とループバック宛の curl まで毎回確認になり、
# フックの allow は ask に負けるので緩める手段も無い
@test "git push と curl の広い ask ルールを permissions.ask に戻していない" {
    run jq -r '.permissions.ask[] | select(test("^Bash\\((git push|curl)\\b"))' "$SETTINGS"
    assert_success
    assert_output ''
    # 抽出の式が空振りしていないこと
    run jq -rn '"Bash(git push:*)", "Bash(git push *)", "Bash(curl:*)", "Bash(git pull:*)"
        | select(test("^Bash\\((git push|curl)\\b"))'
    assert_equal "${#lines[@]}" 3
}

# 固定ロックの復元は package-install-guard が通し(ADR 0027)、git rebase は classifier に任せる(tier-model spec)。
# 依存を足すサブコマンドと、作業を捨てうる git reset の確認は残す
@test "npm ci・pnpm install・git rebase は permissions.ask に無く、依存の追加と git reset は残っている" {
    local rule
    for rule in 'Bash(npm ci:*)' 'Bash(pnpm install:*)' 'Bash(git rebase:*)'; do
        jq -e --arg r "$rule" '.permissions.ask | index($r) == null' "$SETTINGS" >/dev/null ||
            fail "permissions.ask に $rule が戻っている"
    done
    for rule in 'Bash(npm install:*)' 'Bash(npm i:*)' 'Bash(npm add:*)' 'Bash(pnpm add:*)' 'Bash(pnpm dlx:*)' 'Bash(pnpm update:*)' 'Bash(git reset:*)' 'Bash(git filter-branch:*)'; do
        jq -e --arg r "$rule" '.permissions.ask | index($r) != null' "$SETTINGS" >/dev/null ||
            fail "permissions.ask に $rule が無い"
    done
}

# 素の apm install --global は ~/.claude.json の symlink を壊す(dot_apm/CLAUDE.md)。
# 前方一致なので、フラグが install の直後に来る綴りだけを止める
@test "素の apm install --global が permissions.deny にある" {
    local rule
    for rule in 'Bash(apm install --global:*)' 'Bash(apm install -g:*)'; do
        jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$SETTINGS" >/dev/null ||
            fail "permissions.deny に $rule が無い(scripts/apm-install-global.sh を使わせる)"
    done
}

# inline_hook_violations FILE: 自前の hook のうち、スクリプトを呼ぶだけの 2 つの形(素の語の引数は可)に当たらない command を出す
inline_hook_violations() {
    jq -r '.hooks[][].hooks[].command // empty | select(test("orca/agent-hooks") | not)
        | select(test("^\"\\$HOME/\\.claude/scripts/[a-z-]+\\.sh\"( [A-Za-z0-9_-]+)*$") | not)
        | select(test("^bash -c '\''mkdir -p \"\\$HOME/\\.claude/logs\" && \"\\$HOME/\\.claude/scripts/[a-z-]+\\.sh\" 2>>\"\\$HOME/\\.claude/logs/[a-z-]+\\.log\" \\|\\| true'\''$") | not)' "$1"
}

# インラインの command は JSON とシェルの 2 重のエスケープになるので、判定や加工はスクリプトのファイルに置く。
# orca の dispatcher は orca が書いた形のまま持つので対象外
@test "自前の hook の command はスクリプトを呼ぶだけで、インラインに処理を書いていない" {
    run inline_hook_violations "$SETTINGS"
    assert_success
    assert_output ''
    jq '.hooks.PostToolUse += [{hooks: [{type: "command", command: "bash -c '\''jq -r .x | grep -q y'\''"}]}]' "$SETTINGS" >"$BATS_TEST_TMPDIR/bad.json"
    run inline_hook_violations "$BATS_TEST_TMPDIR/bad.json"
    assert_output "bash -c 'jq -r .x | grep -q y'"
    # 引数つきの呼び出しと、command を持たない種類の hook は通す
    jq '.hooks.Stop += [{hooks: [{type: "command", command: "\"$HOME/.claude/scripts/notify.sh\" stop"}, {type: "prompt", prompt: "done?"}]}]' "$SETTINGS" >"$BATS_TEST_TMPDIR/good.json"
    run inline_hook_violations "$BATS_TEST_TMPDIR/good.json"
    assert_success
    assert_output ''
}

# create-issue.sh は作成先が個人 owner の範囲内かを自分で検査するので、確認なしで実行できる(ADR 0024)。
# ask に残ると allow より優先されて確認が戻るので、ask に無いことも確かめる。
@test "create-issue.sh の呼び出しが ~ 形と展開形の両方で permissions.allow にあり、ask に無い" {
    local pattern='^Bash\(bash (~|/.+)/\.claude/skills/issue-linkage/scripts/create-issue\.sh:\*\)$'
    jq -e '.permissions.allow | index("Bash(bash ~/.claude/skills/issue-linkage/scripts/create-issue.sh:*)") != null' "$SETTINGS" >/dev/null ||
        fail "permissions.allow に ~ 形の create-issue.sh が無い"
    jq -e '.permissions.allow | map(select(test("^Bash\\(bash /.+/\\.claude/skills/issue-linkage/scripts/create-issue\\.sh:\\*\\)$"))) | length == 1' "$SETTINGS" >/dev/null ||
        fail "permissions.allow に homeDir 展開形の create-issue.sh が無い"
    jq -e --arg p "$pattern" '[.permissions.ask[] | select(test($p))] | length == 0' "$SETTINGS" >/dev/null ||
        fail "permissions.ask に create-issue.sh が残っている"
}

# orca の agent-hook ディスパッチャは live の ~/.claude/settings.json から verbatim に
# 取り込んだもの(#339)。実体は .chezmoitemplates/orca-agent-hook と orca-agent-hook-post-compact
# の 2 つ(PostCompact だけ別にする理由は後者の冒頭)。PostCompact 以外の event は前者を参照するので、
# そのコピー同士の食い違いは構造上起きない。
# ここで見るのは partial では守れない契約(どの event が持つか・matcher・PostCompact だけが別物)と、
# 誰かが inline のコピーに戻したときの食い違い。
# Notification に無いのは live ファイルの状態で、orca 側の意図かどうかは確かめていない。
@test "orca の agent-hook は Notification を除く全 event に 1 つずつあり、PostCompact 以外は同一" {
    # 描画結果に現れた event だけを数えると、event ブロックごと消えたときに素通りする。
    # 期待する event を literal で持ち、orca hook を持つ event の集合と完全一致を見る
    local expected=(Elicitation ElicitationResult PermissionRequest PostCompact PostToolBatch PostToolUse PostToolUseFailure PreToolUse Stop StopFailure SubagentStart SubagentStop TeammateIdle UserPromptSubmit SessionStart SessionEnd)
    run jq -r '[.hooks | to_entries[]
        | select([.value[].hooks[] | select((.command // "") | test("orca/agent-hooks"))] | length == 1)
        | .key] | sort | join(" ")' "$SETTINGS"
    assert_success
    assert_output "$(printf '%s\n' "${expected[@]}" | sort | paste -sd ' ' -)"
    # 2 つ以上持つ event と、PostCompact 以外で 1 文字でも違うコピーを捕まえる
    run jq -r '[.hooks | to_entries[] | select(.key != "PostCompact") | .value[].hooks[]
        | select((.command // "") | test("orca/agent-hooks")) | .command] | "\(length) \(unique | length)"' "$SETTINGS"
    assert_output "$((${#expected[@]} - 1)) 1"
    # PostCompact を共通の partial に戻すと、orca が書く PostCompact 専用の形と食い違ってドリフトになる
    run jq -r '[.hooks[][].hooks[] | select((.command // "") | test("orca/agent-hooks")) | .command] as $all
        | [.hooks.PostCompact[].hooks[] | select((.command // "") | test("orca/agent-hooks")) | .command] as $pc
        | "\($all | unique | length) \($pc | length)"' "$SETTINGS"
    assert_output "2 1"
    # partial の type / timeout が崩れても command の照合は通るので、別に見る(timeout は文字列化を捕まえる)
    run jq -r '[.hooks[][].hooks[] | select((.command // "") | test("orca/agent-hooks"))
        | "\(.type) \(.timeout | type)"] | unique | join(",")' "$SETTINGS"
    assert_output "command number"
    # orca は PermissionRequest に 130、PreToolUse に 30、他の event には 10 を書く。PermissionRequest の
    # dispatcher は orca 側の承認を最大 126 秒待ち、PreToolUse の dispatcher も orca の判定を待つ
    # (~/.orca/agent-hooks/claude-hook.sh の max_time)ので、10 では返答が届く前に Claude Code が
    # hook を打ち切りうる。値が orca と違えばドリフトにもなる
    run jq -r '[.hooks | to_entries[] | .key as $event | .value[].hooks[]
        | select((.command // "") | test("orca/agent-hooks"))
        | "\(if $event == "PermissionRequest" or $event == "PreToolUse" then $event else "other" end)=\(.timeout)"]
        | unique | join(" ")' "$SETTINGS"
    assert_output "PermissionRequest=130 PreToolUse=30 other=10"
    # matcher が絞られると orca はその event の大半を受け取れなくなる。全件一致(省略・"" ・"*")だけを許す
    run jq -r '[.hooks[][] | select(any(.hooks[]; (.command // "") | test("orca/agent-hooks")))
        | (.matcher // "") | if . == "" then "*" else . end] | unique | join(" ")' "$SETTINGS"
    assert_output "*"
}
