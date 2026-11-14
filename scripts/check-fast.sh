#!/bin/bash
# 收尾前跑这一条：编译 + 时间线分组、窗口、榜单那几路的机器判据。
# 不需要外网，也不碰他真正在看的那份数据——OPENFEED_HOME 指到临时目录，
# 夹具是本仓库里的榜单 HTML 与脚本现写的 feed.json。
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

CACHE="$HOME/Library/Caches/openfeed-build/swiftpm"
FAIL=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAIL=1; }

# ---- 1. 编译
BUILD_LOG=$(mktemp)
if swift build -c release --scratch-path "$CACHE" >"$BUILD_LOG" 2>&1; then
    pass "swift build -c release"
else
    fail "swift build -c release"
    tail -25 "$BUILD_LOG"
    echo
    echo "结果：FAIL"
    exit 1
fi
rm -f "$BUILD_LOG"

BIN="$(swift build -c release --scratch-path "$CACHE" --show-bin-path)/OpenFeed"
if [ ! -x "$BIN" ]; then
    fail "找不到产物 $BIN"
    echo "结果：FAIL"
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/config.json" <<JSON
{ "hour": 9 }
JSON

run() { OPENFEED_HOME="$TMP" OPENFEED_LANG=zh "$BIN" --probe "$@" 2>&1; }
assert() { # assert <说明> <要出现的文本> <输出>
    if printf '%s' "$3" | grep -qF "$2"; then pass "$1"; else fail "$1（缺：$2）"; fi
}
refute() { # refute <说明> <不该出现的文本> <输出>
    if printf '%s' "$3" | grep -qF "$2"; then fail "$1（不该出现：$2）"; else pass "$1"; fi
}

# ---- 2. 时间线：今天的两条一组，昨天 / 3 天前 / 6 天前的并成一个「更早」
# 日期现算：写死的日期过几天就不在窗口里了。Z 后缀是 UTC，App 按本地日切组。
NOW_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
D1_UTC=$(date -u -v-3d +%Y-%m-%dT%H:%M:%SZ)
D2_UTC=$(date -u -v-6d +%Y-%m-%dT%H:%M:%SZ)

cat > "$TMP/feed.json" <<JSON
{
  "generatedAt": "$NOW_UTC",
  "lastSuccessAt": "$NOW_UTC",
  "items": [
    { "id": "repo:probe/now-b", "kind": "repo", "title": "now-b", "subtitle": "probe", "summary": "",
      "url": "https://example.test/now-b", "createdAt": "$NOW_UTC", "foundAt": "$NOW_UTC",
      "lane": "探针", "value": 2 },
    { "id": "repo:probe/now-a", "kind": "repo", "title": "now-a", "subtitle": "probe", "summary": "",
      "url": "https://example.test/now-a", "createdAt": "$NOW_UTC", "foundAt": "$NOW_UTC",
      "lane": "探针", "value": 9 },
    { "id": "repo:probe/older-1", "kind": "repo", "title": "older-1", "subtitle": "probe", "summary": "",
      "url": "https://example.test/older-1", "createdAt": "$D1_UTC", "foundAt": "$D1_UTC",
      "lane": "探针", "value": 1 },
    { "id": "repo:probe/older-2", "kind": "repo", "title": "older-2", "subtitle": "probe", "summary": "",
      "url": "https://example.test/older-2", "createdAt": "$D2_UTC", "foundAt": "$D2_UTC",
      "lane": "探针", "value": 1 },
    { "id": "release:probe/x@1.0", "kind": "release", "title": "1.0", "subtitle": "probe/x 1.0",
      "summary": "", "url": "https://example.test/rel", "createdAt": "$NOW_UTC", "foundAt": "$NOW_UTC",
      "lane": "探针" }
  ]
}
JSON

SECTIONS=$(run)
assert "只剩两组：今天与更早"        '"count" : 2'                 "$SECTIONS"
assert "更早那组收了 3 天前与 6 天前两条" '"count" : 2'                 "$SECTIONS"
assert "今天那组按价值排：now-a 在前" '"now-a"'                   "$SECTIONS"
assert "更早里装着 3 天前那条"       "older-1"                     "$SECTIONS"
assert "更早里装着 6 天前那条"       "older-2"                     "$SECTIONS"
refute "版本那条不再进这一屏"        '"kind" : "release"'          "$SECTIONS"
# 今天那组的两条要连在一起出现在同一个 titles 数组里。
if printf '%s' "$SECTIONS" | python3 -c '
import json,sys
report = json.load(sys.stdin)
sections = report.get("sections", [])
assert len(sections) == 2, sections
today, earlier = sections
assert today["titles"] == ["now-a", "now-b"], today
assert earlier["titles"] == ["older-1", "older-2"], earlier
' 2>/dev/null; then
    pass "分组与排序：今天两条、更早两条按日期倒序"
else
    fail "分组与排序（今天是价值序、更早是日期倒序）"
fi

# ---- 3. 窗口：只留今天与昨天，五天前的不在版面上
KEEP=$(run --keep-check)
assert "昨天的仓库还在"              "kept-yesterday"               "$KEEP"
refute "5 天前的仓库被裁"            "old-repo"                     "$KEEP"

# ---- 4. 榜单：剥出仓库名、星数、这段时间涨了多少，只留命中兴趣线的
TREND=$(run --trending-check "$PWD/scripts/fixtures/trending/daily.html")
assert "榜单剥出 3 条"               '"trendingRows" : 3'           "$TREND"
assert "榜上留下命中兴趣线的 2 条"   '"trendingKept" : 2'           "$TREND"
assert "星数是总数 12220"            '"stars" : 12220'              "$TREND"
assert "涨幅取榜上写的那个数"        '"gained" : 663'               "$TREND"
assert "榜的周期记成 daily"          '"period" : "daily"'          "$TREND"
assert "周榜也认得周期"              '"trendingWeeklyPeriod" : "weekly"' "$TREND"
refute "不在兴趣线的那条被挡掉"      "nvm-sh"                       "$TREND"

echo
if [ "$FAIL" -eq 0 ]; then
    echo "结果：PASS"
else
    echo "结果：FAIL"
fi
exit "$FAIL"
