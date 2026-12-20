#!/usr/bin/env bash
# 核と画面の JS を .app の中の web/ に写す(#74)。Xcode のビルドの1段(project.yml の「核と画面の JS を写す」)から呼ぶ。
#   1. 核と画面の JS(extension/src)・絵(extension/assets)・アプリの殻の共有の JS(apps/shared)を web/ に写す
#      (コードはダウンロードしない。同梱したものだけを yomirin://app/ で読む)
#   2. 拡張の殻の差し込み口(extension/src/shell/)を、アプリの版(apps/shared/shell/)を読み込むだけの1行に替える
#   3. 写した JS の読み込みが web/ の中で閉じているかを見る
#   4. 核を JSContext で動かすために、1つのスクリプトにまとめる(tools/apps/bundle.mjs)
#
# 使い方: mac/scripts/copy-web.sh <web/ の置き場>
set -euo pipefail

# Xcode のビルドの中では PATH が短い。見つからなければ、ログインのシェルに node の場所をたずねる(NODE で渡してもよい)
node="${NODE:-$(command -v node || /bin/zsh -lc 'command -v node' 2>/dev/null || true)}"
[ -x "$node" ] || { echo "error: node が見つからない(NODE=/path/to/node で渡す)" >&2; exit 1; }

web="${1:?web/ の置き場を渡してください}"
repo="$(cd "$(dirname "$0")/../.." && pwd)"

rm -rf "$web"
mkdir -p "$web/extension" "$web/apps"
rsync -a --exclude '.DS_Store' "$repo/extension/src/" "$web/extension/src/"
rsync -a --exclude '.DS_Store' "$repo/extension/assets/" "$web/extension/assets/"
rsync -a --exclude '.DS_Store' "$repo/apps/shared/" "$web/apps/shared/"

# 拡張だけのもの(Service Worker・ポップアップ)は入れない
rm -rf "$web/extension/src/background" "$web/extension/src/popup"

# 殻の差し込み口をアプリの版に替える(核と画面は同じ道を読み込むので、中身が替わる)
shell="$web/extension/src/shell"
printf "import '../../../apps/shared/shell/ports.js';\n" >"$shell/ports.js"
printf "import '../../../apps/shared/shell/db.js';\n" >"$shell/db.js"
printf "export { IS_STORE_BUILD } from '../../../apps/shared/shell/build.js';\n" >"$shell/build.js"

"$node" "$repo/mac/scripts/check-web.mjs" "$web"
"$node" "$repo/tools/apps/bundle.mjs" "$repo/apps/shared/shell/host.js" "$web/core-bundle.js"
