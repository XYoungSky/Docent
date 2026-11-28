#!/bin/zsh
# 发布新版本，分两步。用法：
#   ./scripts/release.sh 2.1            # 准备：改版本号 → 跑测试 → 构建 → 打包，生成 build/release-v2.1/
#   ./scripts/release.sh 2.1 --publish  # 发布：提交版本号和 README → 打 tag → 推送 → 创建 GitHub Release
#
# 两步之间：按各项验收手动试一遍 build/Products.noindex 里的应用；需要的话更新两份 README；
# 写好 build/release-v2.1/release-notes.md（第一步会生成模板，去掉所有 TODO 才能发布）。
#
# - 功能代码要先提交：除了版本号，构建用到的文件（Sources、Resources、Package.*）有没提交的改动时不打包。
#   第一步记下代码的指纹，第二步发现代码变过就拒绝发布，保证 tag 指向的代码就是安装包里的代码。
# - 第一步可以重复运行（例如修好测试之后），build 号只加一次。
# - 第二步中途失败（例如推送时断网）可以直接重跑，已经完成的提交和 tag 不会重复做。
set -euo pipefail
cd "$(dirname "$0")/.."

PLIST=Resources/Info.plist
APPINFO=Sources/PPTReader/App/AppInfo.swift
BUILD_INPUTS=(Sources Resources Package.swift Package.resolved)
RELEASE_FILES=($PLIST $APPINFO README.md README.zh-CN.md)
# 签名证书的名字是内部标识，改应用名时也不改（见 scripts/signing.sh）
SIGNING_NAME="PPTReader Signing"

die() { print -u2 -- "✗ $*"; exit 1; }
step() { print -- "\n▸ $*"; }
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "${2:-$PLIST}"; }

VERSION=${1:-}
MODE=${2:-prepare}
[[ $VERSION =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || die "用法：./scripts/release.sh <版本号，如 2.1> [--publish]"
[[ $MODE == prepare || $MODE == --publish ]] || die "未知参数：$MODE"

git rev-parse --git-dir >/dev/null 2>&1 || die "git 不能用。如果提示 Xcode 许可，先在终端运行 sudo xcodebuild -license"
command -v gh >/dev/null || die "需要 GitHub CLI（brew install gh）"
[[ $(git branch --show-current) == main ]] || die "请在 main 分支上发布"

APP_NAME=$(plist CFBundleName)
TAG=v$VERSION
OUT=build/release-$TAG
ZIP="$APP_NAME-$TAG-macOS-arm64.zip"
# build-app.sh 生成的应用，名字要和 Info.plist 的 CFBundleName 一致
APP="build/Products.noindex/$APP_NAME.app"
NOTES=$OUT/release-notes.md
STAMP=$OUT/.source

# $1 > $2（按点分隔的数字逐段比较）
version_gt() {
  local -a a b
  a=(${(s:.:)1})
  b=(${(s:.:)2})
  local i
  for i in 1 2 3; do
    (( ${a[i]:-0} > ${b[i]:-0} )) && return 0
    (( ${a[i]:-0} < ${b[i]:-0} )) && return 1
  done
  return 1
}

# 构建用到的文件现在的内容（含没提交的改动和新文件，不含 .gitignore 忽略的）的指纹，与是否提交无关。
fingerprint() {
  local index="${TMPDIR:-/tmp}/release-index.$$"
  rm -f "$index"
  GIT_INDEX_FILE=$index git read-tree HEAD
  GIT_INDEX_FILE=$index git add -A -- $BUILD_INPUTS
  local tree ids
  tree=$(GIT_INDEX_FILE=$index git write-tree)
  rm -f "$index"
  # 要写成 ${tree}：zsh 会把 $tree:P… 里的 :P 当成修饰符（取真实路径）
  ids=$(git rev-parse "${tree}:Sources" "${tree}:Resources" "${tree}:Package.swift" "${tree}:Package.resolved") \
    || die "算不出代码的指纹"
  print -r -- $ids | shasum -a 256 | cut -c1-64
}

# 构建用到的文件里没提交的改动（含新文件）；$1 为 except-version 时不算版本号的两个文件。
uncommitted_inputs() {
  local changes=$(git status --porcelain --untracked-files=all -- $BUILD_INPUTS)
  [[ ${1:-} == except-version ]] && changes=$(print -r -- "$changes" | grep -v -e " $PLIST\$" -e " $APPINFO\$" || true)
  print -r -- "$changes"
}

write_notes_template() {
  cat > $NOTES <<EOF
TODO：一句话说明这个版本最主要的变化。

## 新功能

- TODO

## 改进

- TODO

## 安装与升级

下载 \`$ZIP\`，解压后把其中的 \`$APP_NAME.app\` 移入「应用程序」，替换旧版本；从 2.0 及更早的版本升级时，应用已经改名，请另外删掉旧的 \`PPTReader.app\`。设置、API Key、对话记录、学习统计和录音都会保留。

需要 Apple Silicon Mac 和 macOS 14 或更新版本；课堂录音需要 macOS 26 或更新版本。打开 PowerPoint / Word 文件需要安装 Microsoft Office，PDF 不需要。

安装包没有经过 Apple 公证，第一次打开时如果被拦截，请到「系统设置 → 隐私与安全性」中点「仍要打开」。安装包的 SHA-256 校验值见 \`SHA256SUMS.txt\`。

## English

TODO: one-sentence summary.

- TODO

Download \`$ZIP\`, unzip it and move \`$APP_NAME.app\` to Applications, replacing the old version; if you're upgrading from 2.0 or earlier, the app was renamed, so also delete the old \`PPTReader.app\`. Your settings, API keys, chats, statistics and recordings are kept. Requires an Apple Silicon Mac with macOS 14 or later; lecture recording needs macOS 26 or later. The app isn't notarized by Apple; if the first launch is blocked, click "Open Anyway" in System Settings → Privacy & Security. SHA-256 checksums are in \`SHA256SUMS.txt\`.
EOF
}

prepare() {
  step "检查"
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG 已存在"
  local remote
  remote=$(git ls-remote --tags origin "refs/tags/$TAG") || die "连不上 GitHub，检查网络后再试"
  [[ -z $remote ]] || die "GitHub 上已有 tag $TAG"
  local dirty=$(uncommitted_inputs except-version)
  [[ -z $dirty ]] || die "这些构建用到的文件还没提交，先提交再打包（tag 要和安装包里的代码一致）：\n$dirty"

  local current=$(plist CFBundleShortVersionString)
  local build=$(plist CFBundleVersion)
  if [[ $current != $VERSION ]]; then
    version_gt $VERSION $current || die "新版本号 $VERSION 要比当前的 $current 大"
    # 只改这两行的值；PlistBuddy 会把整个文件的键重新排序
    sed -i '' -E \
      -e '/<key>CFBundleShortVersionString<\/key>/{n;s#<string>[^<]*</string>#<string>'"$VERSION"'</string>#;}' \
      -e '/<key>CFBundleVersion<\/key>/{n;s#<string>[^<]*</string>#<string>'"$((build + 1))"'</string>#;}' \
      $PLIST
    plutil -lint -s $PLIST || die "$PLIST 改坏了"
    print "版本号 $current（build $build）→ $VERSION（build $((build + 1))）"
  else
    print "版本号已是 $VERSION（build $build），不再增加"
  fi
  [[ $(plist CFBundleShortVersionString) == $VERSION ]] || die "没能更新 $PLIST 里的版本号"
  # swift run 时没有 Info.plist，用源码里的后备版本号
  sed -i '' -E 's/(as\? String \?\? ")[0-9.]+"/\1'"$VERSION"'"/' $APPINFO
  grep -q "?? \"$VERSION\"" $APPINFO || die "没能更新 $APPINFO 里的后备版本号"
  local source
  source=$(fingerprint) || exit 1

  step "运行测试"
  ./scripts/test.sh || die "测试没通过"

  step "构建"
  ./scripts/build-app.sh
  [[ -d $APP ]] || die "没找到 $APP（build-app.sh 里的应用名要和 Info.plist 的 CFBundleName 一致）"
  # 不用 grep -q：它找到就退出，codesign 会因 SIGPIPE 失败，在 pipefail 下整条命令都算失败
  codesign -dvv "$APP" 2>&1 | grep -x "Authority=$SIGNING_NAME" >/dev/null \
    || die "安装包不是用固定证书签名的，升级后用户要重新允许钥匙串。先运行 ./scripts/signing.sh create（或 import）"
  [[ $(plist CFBundleShortVersionString "$APP/Contents/Info.plist") == $VERSION ]] || die "构建出的应用版本号不是 $VERSION"
  local after
  after=$(fingerprint) || exit 1
  [[ $after == $source ]] || die "测试和构建期间代码有改动，重新运行一次"

  step "打包"
  mkdir -p $OUT
  rm -f "$OUT/$ZIP" $OUT/SHA256SUMS.txt
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP"
  (cd $OUT && shasum -a 256 $ZIP > SHA256SUMS.txt)
  print -r -- $source > $STAMP
  local notes_state="已存在，没有改动"
  if [[ ! -f $NOTES ]]; then
    write_notes_template
    notes_state="已生成模板"
  fi

  print -- "\n✓ 已打包到 $OUT/"
  print -- "  $ZIP（$(du -h "$OUT/$ZIP" | cut -f1 | tr -d ' ')）"
  print -- "  SHA256SUMS.txt"
  print -- "  release-notes.md（$notes_state）"
  print -- "\n下一步："
  print -- "  1. 按各项验收手动试一遍 $APP"
  print -- "  2. 需要的话更新 README.md 和 README.zh-CN.md"
  print -- "  3. 写好 $NOTES，去掉所有 TODO"
  print -- "  4. ./scripts/release.sh $VERSION --publish"
}

publish() {
  step "检查"
  [[ -f "$OUT/$ZIP" && -f $OUT/SHA256SUMS.txt && -f $STAMP ]] || die "没找到 $OUT 里的安装包，先运行 ./scripts/release.sh $VERSION"
  (cd $OUT && shasum -a 256 -s -c SHA256SUMS.txt) || die "安装包和 SHA256SUMS.txt 对不上，重新运行 ./scripts/release.sh $VERSION"
  [[ -f $NOTES ]] || die "缺少发布说明 $NOTES"
  ! grep -q TODO $NOTES || die "发布说明里还有 TODO：$NOTES"
  [[ $(plist CFBundleShortVersionString) == $VERSION ]] || die "$PLIST 里的版本号不是 $VERSION，先运行 ./scripts/release.sh $VERSION"
  local source
  source=$(fingerprint) || exit 1
  [[ $source == $(<$STAMP) ]] || die "打包之后代码改过，重新运行 ./scripts/release.sh $VERSION"
  gh auth status >/dev/null 2>&1 || die "GitHub CLI 没有登录，先运行 gh auth login"
  gh release view $TAG >/dev/null 2>&1 && die "GitHub 上已有 $TAG 的 Release"
  local staged=$(git diff --cached --name-only)
  local file
  for file in ${(f)staged}; do
    (( ${RELEASE_FILES[(Ie)$file]} )) || die "暂存区里有和发布无关的文件，先处理掉：$file"
  done

  step "提交"
  git add -- $RELEASE_FILES
  if git diff --cached --quiet; then
    print "没有需要提交的改动"
  else
    git commit -q -m "release: prepare $TAG"
    git log -1 --format='%h %s'
  fi
  [[ -z $(uncommitted_inputs) ]] || die "提交之后构建用到的文件还有没提交的改动"

  step "打 tag"
  if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    [[ $(git rev-parse "$TAG^{commit}") == $(git rev-parse HEAD) ]] || die "本地已有 tag $TAG，但不指向当前提交"
    print "本地已有 $TAG，指向当前提交"
  else
    git tag -a $TAG -m "$APP_NAME $TAG"
  fi

  step "推送"
  git push origin main $TAG

  step "创建 GitHub Release"
  gh release create $TAG "$OUT/$ZIP" $OUT/SHA256SUMS.txt --verify-tag --title "$APP_NAME $TAG" --notes-file $NOTES
}

if [[ $MODE == --publish ]]; then publish; else prepare; fi
