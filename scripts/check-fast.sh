#!/bin/bash
# 收尾前跑这一条：编译 + 外网源、榜单那几路的机器判据。
# 不需要外网，也不碰他真正在看的那份数据——OPENFEED_HOME 指到临时目录，
# 夹具是本仓库里的 Atom/RSS 与榜单 HTML 文件。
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

# keepDays 拉到极大：夹具里的日期写死，不能因为过了几个月就全被窗口筛掉。
# 窗口本身由下面的 keep-check 单独管。
cat > "$TMP/config.json" <<JSON
{
  "hour": 9,
  "signals": {
    "feeds": ["file://$PWD/scripts/fixtures/signals/atom.xml",
              "file://$PWD/scripts/fixtures/signals/rss.xml"],
    "xAccounts": [],
    "xRelay": "",
    "keepDays": 36500
  }
}
JSON

run() { OPENFEED_HOME="$TMP" OPENFEED_LANG=zh "$BIN" --probe "$@" 2>&1; }

FIRST=$(run --signals)
assert() { # assert <说明> <要出现的文本> <输出>
    if printf '%s' "$3" | grep -qF "$2"; then pass "$1"; else fail "$1（缺：$2）"; fi
}
refute() { # refute <说明> <不该出现的文本> <输出>
    if printf '%s' "$3" | grep -qF "$2"; then fail "$1（不该出现：$2）"; else pass "$1"; fi
}

assert "Atom 那条命中关键词的进来了"      "A tiny transformer, annotated"        "$FIRST"
assert "RSS/CDATA 那条也进来了"           "Show HN: an agent framework in 300 lines" "$FIRST"
assert "共抽到 2 条"                      '"signalFound" : 2'                    "$FIRST"
assert "面板上 2 条外部"                  '"posts" : 2'                          "$FIRST"
assert "没有源报错"                       '"signalReport"'                        "$FIRST"
refute "政治那条被屏蔽词挡掉"             "president"                            "$FIRST"
refute "没关键词的食谱被挡掉"             "Sourdough"                            "$FIRST"
refute "定价页被挡掉"                     "pricing"                              "$FIRST"
if printf '%s' "$FIRST" | grep -q '✗'; then
    fail "两个源都该读到，不该有 ✗"
else
    pass "两个源都读到（无 ✗）"
fi

# ---- 2. 去重：再抽一次，一条都不该是新的
SECOND=$(run --signals)
assert "第二次抽卡新增 0"                 '"signalAdded" : 0'                    "$SECOND"
assert "第二次还是 2 条"                  '"signalFound" : 2'                    "$SECOND"

# ---- 3. 窗口：GitHub 那一轮刷不掉帖子，仓库仍按两天裁
# 注意输出是 JSON，斜杠会被转义成 \/，所以只拿不带斜杠的那一段对。
KEEP=$(run --keep-check)
assert "10 天前的帖活过 GitHub 刷新"      "ten-days"                             "$KEEP"
refute "30 天前的帖被裁"                  "a-month"                              "$KEEP"
refute "5 天前的仓库被裁"                 "old-repo"                            "$KEEP"

# ---- 4. 榜单：剥出仓库名、星数、这段时间涨了多少，只留命中兴趣线的
TREND=$(run --trending-check "$PWD/scripts/fixtures/trending/daily.html")
assert "榜单剥出 3 条"                    '"trendingRows" : 3'                   "$TREND"
assert "榜上留下命中兴趣线的 2 条"        '"trendingKept" : 2'                   "$TREND"
assert "星数是总数 12220"                 '"stars" : 12220'                      "$TREND"
assert "涨幅取榜上写的那个数"             '"gained" : 663'                       "$TREND"
assert "榜的周期记成 daily"               '"period" : "daily"'                  "$TREND"
assert "周榜也认得周期"                   '"trendingWeeklyPeriod" : "weekly"'   "$TREND"
refute "不在兴趣线的那条被挡掉"           "nvm-sh"                               "$TREND"

echo
if [ "$FAIL" -eq 0 ]; then
    echo "结果：PASS"
else
    echo "结果：FAIL"
fi
exit "$FAIL"
