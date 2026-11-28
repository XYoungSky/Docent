#!/bin/zsh
# 下载并整理 Markdown 渲染所需的前端库到 Resources/Web/vendor（离线打包进 App）。
# 升级某个库只改下面的版本号：下载和复制都从这里取，不会只改了一处。
set -euo pipefail
cd "$(dirname "$0")/.."

MARKDOWN_IT=14.1.0
KATEX=0.16.22
HLJS=11.11.1
DOMPURIFY=3.2.6
MERMAID=11.4.1

VENDOR="$PWD/Resources/Web/vendor"
# 在系统临时目录里下载、解压：不往（iCloud 同步的）项目目录里写，中途出错退出时也会清掉。
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fetch-vendor.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PACKAGES=(
  markdown-it@$MARKDOWN_IT
  katex@$KATEX
  @highlightjs/cdn-assets@$HLJS
  dompurify@$DOMPURIFY
  mermaid@$MERMAID
)

cd "$WORK"
# npm pack 生成“包名-版本.tgz”（带作用域的 @a/b 变成 a-b-版本.tgz），解压到同名目录
for p in $PACKAGES; do
  tgz=$(npm pack "$p" --silent | tail -1)
  dir="${tgz%.tgz}"
  mkdir -p "$dir" && tar -xzf "$tgz" -C "$dir"
done

rm -rf "$VENDOR" && mkdir -p "$VENDOR/katex/fonts" "$VENDOR/hljs"
cp "markdown-it-${MARKDOWN_IT}/package/dist/markdown-it.min.js" "$VENDOR/"
cp "dompurify-${DOMPURIFY}/package/dist/purify.min.js" "$VENDOR/"
cp "mermaid-${MERMAID}/package/dist/mermaid.min.js" "$VENDOR/"
cp "katex-${KATEX}/package/dist/katex.min.js" "katex-${KATEX}/package/dist/katex.min.css" "$VENDOR/katex/"
cp "katex-${KATEX}/package/dist/contrib/mhchem.min.js" "$VENDOR/katex/"
cp "katex-${KATEX}"/package/dist/fonts/*.woff2 "$VENDOR/katex/fonts/"
cp "highlightjs-cdn-assets-${HLJS}/package/highlight.min.js" "$VENDOR/hljs/"
cp "highlightjs-cdn-assets-${HLJS}/package/styles/github.min.css" "$VENDOR/hljs/github.min.css"
cp "highlightjs-cdn-assets-${HLJS}/package/styles/github-dark.min.css" "$VENDOR/hljs/github-dark.min.css"

echo "vendor 已更新：$VENDOR"
du -sh "$VENDOR"
