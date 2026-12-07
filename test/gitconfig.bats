#!/usr/bin/env bats
# Claude Code から実行される git(GIT_CONFIG_GLOBAL = ~/.config/git/claude-code.inc)が、
# upstream の無いブランチを push しても .git/config に書かないことの検査。
# .git/config はどちらのサンドボックスでも書けないので、書きにいくと push の末尾で
# `unable to write upstream branch configuration` が出る。
#
# HOME をテスト用の一時ディレクトリに差し替え、その下に chezmoi で描画した ~/.gitconfig と
# ~/.config/git/claude-code.inc(Source をそのまま複製)を置く。claude-code.inc は
# `[include] path = ~/.gitconfig` で ~/.gitconfig を読むので、include 先もこの HOME に閉じる。
# push の設定は ~/.gitconfig 側にあるので、描画した実物を使わないと検査にならない。
#
# commit は署名しない(-c commit.gpgsign=false)。描画した ~/.gitconfig は署名を有効にしており、
# テスト用の HOME には署名鍵が無い。
#
# 描画は test/helpers/render.bash を通す。chezmoi が無いときに skip せず失敗させるのも seam が担う。
#
# push の契約は personal だけで見る。SSH 形式の GitHub remote を HTTPS に寄せる契約は両 profile で見る。

setup_file() {
    load 'helpers/render'
    export GITCONFIG_PERSONAL="$BATS_FILE_TMPDIR/gitconfig-personal"
    export GITCONFIG_WORK="$BATS_FILE_TMPDIR/gitconfig-work"
    render_template personal "$RENDER_REPO/dot_gitconfig.tmpl" >"$GITCONFIG_PERSONAL"
    render_template work "$RENDER_REPO/dot_gitconfig.tmpl" >"$GITCONFIG_WORK"
}

setup() {
    load 'helpers/setup'

    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME/.config/git"
    cp "$GITCONFIG_PERSONAL" "$HOME/.gitconfig"
    cp "${BATS_TEST_DIRNAME}/../dot_config/git/claude-code.inc" "$HOME/.config/git/claude-code.inc"
    unset XDG_CONFIG_HOME
    # 呼び出し元の環境変数で渡る設定(サンドボックスが GIT_CONFIG_COUNT で注入する
    # url.<base>.insteadOf など)は描画した ~/.gitconfig より優先されるので、検査から外す
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    export GIT_CONFIG_SYSTEM=/dev/null
    export GIT_CONFIG_GLOBAL="$HOME/.config/git/claude-code.inc"

    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    REPO="$BATS_TEST_TMPDIR/repo"
    git init -q --bare "$REMOTE"
    git init -q "$REPO"
    git -C "$REPO" remote add origin "$REMOTE"
    git -C "$REPO" -c commit.gpgsign=false commit -q --allow-empty -m init
    git -C "$REPO" switch -q -c feature
}

@test "upstream の無いブランチへの素の git push が .git/config に書かずに成功する" {
    run git -C "$REPO" push
    assert_success

    run git -C "$REMOTE" rev-parse --verify -q refs/heads/feature
    assert_success

    run git -C "$REPO" config --get-regexp '^branch\.feature\.'
    assert_output ''
}

@test "upstream が無くても長形式の git status に ahead が出る" {
    git -C "$REPO" push -q
    git -C "$REPO" -c commit.gpgsign=false commit -q --allow-empty -m second

    # ahead が upstream 由来ではない(status.compareBranches の @{push} 由来である)ことの前提。
    run git -C "$REPO" config --get-regexp '^branch\.feature\.'
    assert_output ''

    run git -C "$REPO" status
    assert_success
    assert_output --partial "Your branch is ahead of 'origin/feature' by 1 commit"
}

@test "対話ターミナルの git(~/.gitconfig だけ)でも素の git push が upstream を書かずに成功する" {
    export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"

    run git -C "$REPO" push
    assert_success

    run git -C "$REPO" config --get-regexp '^branch\.feature\.'
    assert_output ''
}

# 対比: 検査が書き込みを捕まえられることと、claude-code.inc では push.autoSetupRemote = true を
# 打ち消せないこと(~/.gitconfig に書いてはいけない理由)を示す。
@test "対比: ~/.gitconfig に push.autoSetupRemote = true があると claude-code.inc 越しでも branch.<name>.* が書かれる" {
    printf '[push]\n  autoSetupRemote = true\n' >>"$HOME/.gitconfig"

    run git -C "$REPO" push
    assert_success

    run git -C "$REPO" config --get-regexp '^branch\.feature\.'
    assert_output --partial 'branch.feature.remote origin'
}

# SSH 形式の GitHub remote を HTTPS に寄せる(理由は dot_gitconfig.tmpl の url.insteadOf のコメント)。
# 書き換えは git remote get-url の出力に現れるので、ネットワークなしで確かめられる。
# --push も見る。pushInsteadOf があると push だけが SSH 経路に戻るため
assert_github_ssh_rewritten() {
    git -C "$REPO" remote add scp git@github.com:o/r.git
    git -C "$REPO" remote add sshurl ssh://git@github.com/o/r.git

    local name
    for name in scp sshurl; do
        run git -C "$REPO" remote get-url "$name"
        assert_success
        assert_output 'https://github.com/o/r.git'

        run git -C "$REPO" remote get-url --push "$name"
        assert_success
        assert_output 'https://github.com/o/r.git'
    done
}

@test "personal: scp 形式と ssh:// 形式の GitHub remote が fetch も push も https に書き換わる" {
    assert_github_ssh_rewritten
}

@test "work: scp 形式と ssh:// 形式の GitHub remote が fetch も push も https に書き換わる" {
    cp "$GITCONFIG_WORK" "$HOME/.gitconfig"
    assert_github_ssh_rewritten
}

# 対比: get-url が描画した ~/.gitconfig の書き換えを映していることを示す。グローバル設定が無ければ SSH のまま
@test "対比: グローバル設定が無いと GitHub の SSH remote は書き換わらない" {
    export GIT_CONFIG_GLOBAL=/dev/null
    git -C "$REPO" remote add scp git@github.com:o/r.git

    run git -C "$REPO" remote get-url scp
    assert_success
    assert_output 'git@github.com:o/r.git'
}

# HTTPS の認証は GCM が担う。claude-code.inc は空値で helper を捨ててからラッパー経由で GCM に委譲するので、
# 対話ターミナルの git(~/.gitconfig だけ)で見る
@test "両 profile で credential.helper が GCM だけになる" {
    local profile_file
    for profile_file in "$GITCONFIG_PERSONAL" "$GITCONFIG_WORK"; do
        cp "$profile_file" "$HOME/.gitconfig"
        run env GIT_CONFIG_GLOBAL="$HOME/.gitconfig" git -C "$REPO" config --get-all credential.helper
        assert_success
        assert_output "$(printf '\n/usr/local/share/gcm-core/git-credential-manager')"
    done
}

# https→ssh の逆向きルールと共存させると ssh→https が効かなくなる(dot_gitconfig.tmpl の url.insteadOf のコメント)。
# pushInsteadOf も見る。https→ssh の pushInsteadOf があると push だけが SSH 経路に戻るため。
# 値は http:// も、スキームの大文字小文字の違いも捕まえる(どれも ssh 以外の経路から SSH に寄せる逆向きのルール)
@test "両 profile に http(s) から書き換える逆向きの insteadOf と pushInsteadOf が無い" {
    local profile_file
    for profile_file in "$GITCONFIG_PERSONAL" "$GITCONFIG_WORK"; do
        run git config --file "$profile_file" --get-regexp '^url\..*\.(push)?insteadof$'
        assert_success
        refute_line --regexp ' [Hh][Tt][Tt][Pp][Ss]?://'
    done
}

# profile ごとに描画して契約を見るのは .profile で分岐するテンプレートだけ(test/helpers/render.bash)。
# 分岐するテンプレートが増えたらこのテストが落ちる。そのテンプレートの profile ごとの
# 契約テストを書くかを判断してから、一覧を更新すること。
# 走査対象は *.tmpl と .chezmoitemplates/* に加え、拡張子が無くても chezmoi が常にテンプレートとして
# 評価する .chezmoiignore / .chezmoiremove / .chezmoiexternal.*。
# 照合は単語境界つきの固定文字列なので、`~/.profile` のようなパスにも当たり(テストが落ちる側に倒れる)、
# `index . "profile"` のように .profile と書かない参照は捕まえない
@test ".profile で分岐するテンプレートは既知の一覧と一致する" {
    run bash -c 'cd "$1" && git ls-files -z -- "*.tmpl" ".chezmoitemplates/*" ".chezmoiignore" ".chezmoiremove" ".chezmoiexternal.*" | xargs -0 grep -lwF ".profile" | LC_ALL=C sort' _ "$RENDER_REPO"
    assert_success
    assert_output 'dot_gitconfig.tmpl'
}
