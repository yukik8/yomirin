#!/usr/bin/env bash
# よみりんの Mac アプリ(Yomirin.app)を組む(#74)。
#   1. Swift をビルドする
#   2. 核と画面の JS(extension/src)・絵(extension/assets)・アプリの殻の共有の JS(apps/shared)を web/ に写す
#      (コードはダウンロードしない。同梱したものだけを yomirin://app/ で読む)
#   3. 核を JSContext 用に1つのスクリプトにまとめる(tools/apps/bundle.mjs)
#   4. 拡張の殻の差し込み口(extension/src/shell/)を、アプリの版(apps/shared/shell/)を読み込むだけの1行に替える
#   5. サンドボックスの権限を付けて署名する
#
# 使い方: mac/scripts/build-app.sh            手元で動かす(debug・その場の署名)
#         CONFIG=release SIGN_ID="..." mac/scripts/build-app.sh   出す版(署名の名前は環境変数で渡す。repo に書かない)
set -euo pipefail

mac="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$mac/.." && pwd)"
config="${CONFIG:-debug}"
app="$mac/build/Yomirin.app"

swift build --package-path "$mac" -c "$config"
bin="$(swift build --package-path "$mac" -c "$config" --show-bin-path)/Yomirin"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Yomirin"
cp "$mac/Resources/Info.plist" "$app/Contents/Info.plist"

web="$app/Contents/Resources/web"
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

# 写した JS が web/ の外や拡張だけのものを読み込んでいないか
node "$mac/scripts/check-web.mjs" "$web"

# 核を JSContext で動かすために、1つのスクリプトにまとめる(apps/shared/shell/host.js から読み込みをたどる)
node "$repo/tools/apps/bundle.mjs" "$repo/apps/shared/shell/host.js" "$web/core-bundle.js"

codesign --force --options runtime --timestamp=none \
  --entitlements "$mac/Resources/Yomirin.entitlements" \
  --sign "${SIGN_ID:--}" "$app"
echo "$app"
