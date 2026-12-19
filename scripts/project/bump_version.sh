#!/bin/bash
# 一键升级版本号（pubspec.yaml 为唯一源）
# 用法: bash scripts/project/bump_version.sh <X.Y.Z>
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Usage: $0 <new_version>"
  echo "Example: $0 0.6.0"
  exit 1
fi

NEW_VERSION="$1"

if ! echo "$NEW_VERSION" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "Error: version must be in X.Y.Z format"
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RELEASE_DATE=$(date +%Y-%m-%d)

# GNU sed -i 与 BSD sed -i 的参数不兼容：统一用 awk 写临时文件后替换，兼容 macOS。
replace_with_awk() {
  local file="$1"
  shift
  local tmp="${file}.tmp"
  cp -p "$file" "$tmp"
  if ! awk "$@" "$file" > "$tmp"; then
    rm -f "$tmp"
    echo "Error: failed to update $file" >&2
    return 1
  fi
  mv "$tmp" "$file"
}

# ── 1. pubspec.yaml ──────────────────────────────────────────────────────────
PUBSPEC="$ROOT/flutter_app/pubspec.yaml"
replace_with_awk "$PUBSPEC" -v ver="$NEW_VERSION" '
/^version: / { print "version: " ver; next }
{ print }
'
echo "[bump_version] flutter_app/pubspec.yaml -> $NEW_VERSION"

# ── 2. coordinator.dart ──────────────────────────────────────────────────────
COORDINATOR="$ROOT/flutter_app/lib/state/coordinator.dart"
# 版本字面量带单引号；awk 程序由单引号包裹，故通过 q 变量传入单引号。
replace_with_awk "$COORDINATOR" -v ver="$NEW_VERSION" -v q="'" '
{ sub("currentVersion = " q "[^" q "]*" q, "currentVersion = " q ver q); print }
'
echo "[bump_version] coordinator.dart -> $NEW_VERSION"

# ── 3. installer.nsi（NSIS 安装包版本，与 pubspec 同源）────────────────────
NSIS="$ROOT/packaging/nsis/installer.nsi"
replace_with_awk "$NSIS" -v ver="$NEW_VERSION" '
{
  sub(/!define PRODUCT_VERSION ".*"/, "!define PRODUCT_VERSION \"" ver "\"")
  # VIProductVersion 需四段（X.Y.Z.0），Windows 属性页/UAC 弹窗显示
  sub(/VIProductVersion ".*"/, "VIProductVersion \"" ver ".0\"")
  print
}
'
echo "[bump_version] packaging/nsis/installer.nsi -> $NEW_VERSION"

# ── 4. CHANGELOG.md ──────────────────────────────────────────────────────────
CHANGELOG="$ROOT/CHANGELOG.md"
# 将首个 ## [Unreleased] 替换为 ## [Unreleased]\n\n## [X.Y.Z] - date
replace_with_awk "$CHANGELOG" -v ver="$NEW_VERSION" -v date="$RELEASE_DATE" '
/^## \[Unreleased\]/ {
  print "## [Unreleased]"
  print ""
  print "## [" ver "] - " date
  next
}
{ print }
'

# 追加版本链接引用
echo "[$NEW_VERSION]: https://github.com/McHuashi9/chinese_classical_rec_sys/releases/tag/v$NEW_VERSION" >> "$CHANGELOG"
echo "[bump_version] CHANGELOG.md -> release header + link reference"

# ── 5. announcement.md（从 CHANGELOG 同步“版本改动”，并更新 id）────────────
bash "$ROOT/scripts/project/sync_announcement.sh" "$NEW_VERSION"

echo ""
echo "Version bumped to $NEW_VERSION."
echo "Next: review CHANGELOG.md and flutter_app/assets/data/announcement.md, then follow docs/maintainer.md."
