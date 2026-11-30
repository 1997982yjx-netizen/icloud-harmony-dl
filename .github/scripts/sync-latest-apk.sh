#!/usr/bin/env bash
set -euo pipefail

MANIFEST_URL="${MANIFEST_URL:-https://update.michaelyang.cc/manifest.json}"
APK_DIR="${APK_DIR:-apk}"
INDEX_FILE="${INDEX_FILE:-index.html}"
PRIMARY_SITE="${PRIMARY_SITE:-update.michaelyang.cc}"

log() { printf '[sync-latest-apk] %s\n' "$*"; }
fail() { printf '[sync-latest-apk][ERROR] %s\n' "$*" >&2; exit 1; }

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    fail "未找到 sha256sum/shasum，无法校验 APK"
  fi
}

file_size() { wc -c < "$1" | tr -d ' '; }

html_escape() {
  printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

for cmd in curl jq git; do
  command -v "$cmd" >/dev/null 2>&1 || fail "缺少依赖命令: $cmd"
done

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

log "获取主站 manifest: $MANIFEST_URL"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "$tmpdir/manifest.json" "$MANIFEST_URL" \
  || fail "下载 manifest 失败: $MANIFEST_URL"

web_version="$(jq -r '.webVersion // empty' "$tmpdir/manifest.json")"
apk_url="$(jq -r '.apkUrl // empty' "$tmpdir/manifest.json")"
[ -n "$web_version" ] || fail "manifest 缺少 webVersion"
[ -n "$apk_url" ] || fail "manifest 缺少 apkUrl"
case "$apk_url" in
  https://*|http://*) ;;
  *) fail "apkUrl 非法: $apk_url" ;;
esac

base_version="${web_version%%+*}"
if [ "$web_version" = "$base_version" ]; then
  commit="$web_version"
else
  commit="${web_version#*+}"
fi
short_commit="$(printf '%s' "$commit" | cut -c1-7)"
[ -n "$short_commit" ] || fail "无法从 webVersion 解析提交号: $web_version"

apk_basename="$(basename "${apk_url%%\?*}")"
case "$apk_basename" in
  *.apk) versioned_name="$apk_basename" ;;
  *) versioned_name="android-debug-v${base_version}-${short_commit}.apk" ;;
esac

log "主站版本: $web_version"
log "APK 地址: $apk_url"
log "镜像文件名: $APK_DIR/latest.apk + $APK_DIR/$versioned_name"

remote_size="$(curl -fsSIL --retry 3 --retry-delay 2 --connect-timeout 15 "$apk_url" \
  | tr -d '\r' | awk 'tolower($1)=="content-length:" {v=$2} END {print v}')" || true
case "$remote_size" in
  ''|*[!0-9]*) remote_size="" ;;
esac

log "下载 APK 到临时目录 ..."
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "$tmpdir/latest.apk" "$apk_url" \
  || fail "下载 APK 失败: $apk_url"

size="$(file_size "$tmpdir/latest.apk")"
[ "$size" -gt 0 ] || fail "下载的 APK 为空"
if [ -n "$remote_size" ] && [ "$remote_size" != "$size" ]; then
  fail "大小校验失败: 远端 Content-Length=$remote_size，实际下载=$size"
fi
if [ -n "$remote_size" ]; then
  log "大小校验通过: $size 字节（与 Content-Length 一致）"
else
  log "远端未提供 Content-Length，跳过对照（实际下载 $size 字节）"
fi

sha="$(sha256_file "$tmpdir/latest.apk")"
case "$sha" in
  *[!0-9a-f]*|'') fail "sha256 计算异常: $sha" ;;
esac
case "$sha" in
  ????????????????????????????????????????????????????????????????) ;;
  *) fail "sha256 长度异常: $sha" ;;
esac

mkdir -p "$APK_DIR"

uptodate=1
[ -f "$APK_DIR/latest.apk" ] && [ -f "$APK_DIR/$versioned_name" ] || uptodate=0
if [ "$uptodate" = "1" ]; then
  [ "$(file_size "$APK_DIR/latest.apk")" = "$size" ] || uptodate=0
  [ "$(sha256_file "$APK_DIR/latest.apk")" = "$sha" ] || uptodate=0
fi
if [ "$uptodate" = "1" ]; then
  grep -Fq "$sha" "$INDEX_FILE" 2>/dev/null || uptodate=0
  grep -Fq "$versioned_name" "$INDEX_FILE" 2>/dev/null || uptodate=0
fi

if [ "$uptodate" = "1" ]; then
  log "已是最新（$web_version，$size 字节，sha256=$sha），不产生提交"
  exit 0
fi

log "更新 $APK_DIR/latest.apk 与 $APK_DIR/$versioned_name"
cp "$tmpdir/latest.apk" "$APK_DIR/latest.apk"
cp "$tmpdir/latest.apk" "$APK_DIR/$versioned_name"

log "清理旧版本 APK"
find "$APK_DIR" -maxdepth 1 -type f -name '*.apk' \
  ! -name 'latest.apk' ! -name "$versioned_name" -print -delete

size_commas="$(printf '%s' "$size" | rev | sed 's/\(.\{3\}\)/\1,/g' | rev | sed 's/^,//')"
size_mib="$(awk -v n="$size" 'BEGIN { printf "%.2f", n / 1048576 }')"
versioned_html="$(html_escape "$versioned_name")"
apk_url_html="$(html_escape "$apk_url")"
commit_html="$(html_escape "$commit")"
base_version_html="$(html_escape "$base_version")"
short_commit_html="$(html_escape "$short_commit")"
sha_html="$(html_escape "$sha")"

log "更新 $INDEX_FILE"
cat > "$INDEX_FILE" <<EOF
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>iCloud 鸿蒙/Android 安装包高速下载</title>
  <style>
    :root { color-scheme: light dark; }
    body {
      margin: 0; padding: 24px 16px;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
      background: #f5f7fa; color: #1c1c1e;
      display: flex; justify-content: center;
    }
    @media (prefers-color-scheme: dark) {
      body { background: #111317; color: #f2f2f7; }
      .card { background: #1c1f26 !important; border-color: #2c313c !important; }
      .meta { background: #14171d !important; color: #a1a6b2 !important; }
      .secondary { background: #262b36 !important; color: #f2f2f7 !important; }
    }
    .card {
      width: 100%; max-width: 480px; background: #fff;
      border: 1px solid #e5e5ea; border-radius: 16px; padding: 24px;
      box-shadow: 0 6px 24px rgba(0, 0, 0, 0.06);
    }
    h1 { margin: 0 0 8px; font-size: 20px; }
    .sub { margin: 0 0 20px; font-size: 13px; color: #666; line-height: 1.5; }
    .btn {
      display: block; width: 100%; box-sizing: border-box;
      text-align: center; text-decoration: none;
      padding: 14px 16px; border-radius: 12px; font-size: 15px; font-weight: 600;
      margin-bottom: 12px;
    }
    .primary { background: #0a59f7; color: #fff; }
    .secondary { background: #eef3ff; color: #0a59f7; }
    .meta {
      margin-top: 16px; padding: 12px; border-radius: 10px;
      background: #f5f7fa; font-size: 12px; color: #555; line-height: 1.6;
      word-break: break-all;
    }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
  </style>
</head>
<body>
  <main class="card">
    <h1>iCloud Harmony 安装包下载</h1>
    <p class="sub">国内手机免代理直连高速分发节点（GitHub Pages · Fastly CDN 官方 HTTPS 直出，仅含公开构建产物）。</p>
    <a class="btn primary" href="./${APK_DIR}/latest.apk">下载最新安装包（v${base_version_html} · ${short_commit_html}）</a>
    <a class="btn secondary" href="./${APK_DIR}/${versioned_html}">版本直链（${versioned_html}）</a>
    <a class="btn secondary" href="${apk_url_html}">主站备用下载（${PRIMARY_SITE}）</a>
    <div class="meta">
      <div><strong>版本号</strong>：<code>${versioned_html%.apk}</code></div>
      <div><strong>主干提交</strong>：<code>${commit_html}</code></div>
      <div><strong>文件大小</strong>：<code>${size_commas}</code> 字节（约 ${size_mib} MiB）</div>
      <div><strong>SHA-256</strong>：<code>${sha_html}</code></div>
      <div><strong>主站备用</strong>：<code>${apk_url_html}</code></div>
    </div>
  </main>
</body>
</html>
EOF

git config user.name "${GIT_AUTHOR_NAME:-github-actions[bot]}"
git config user.email "${GIT_AUTHOR_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"

git add -- "$APK_DIR" "$INDEX_FILE"
if git diff --quiet -- "$APK_DIR" "$INDEX_FILE" && git diff --cached --quiet -- "$APK_DIR" "$INDEX_FILE"; then
  log "文件无变化，跳过提交"
  exit 0
fi

git commit -m "chore(release): sync android-debug-v${base_version}-${short_commit} APK 镜像"
git push origin HEAD:main

log "同步完成: v${base_version}-${short_commit}，$size 字节，sha256=$sha"
