#!/bin/bash
# Characterization harness. Runs webmention.rocks under the given PHP binary
# with the built-in server, against the fixture server in
# tests/fixtures/server.php, and records every response, every request the app
# made to the fixture server, everything it published to the streaming
# endpoint, and the data it stored, so runs on different PHP versions can be
# compared with tests/compare.sh.
#
#   tests/run.sh <php-binary> <out-dir> [-d ini=value ...]
#
# e.g. tests/run.sh php7.4 /tmp/out-74 -d short_open_tag=On
#
# Set APP_ROOT to test another checkout (e.g. a worktree of an older commit)
# with this harness. The run empties redis database 7 and the checkout's
# data/response and data/source directories.
#
# To test through nginx and php-fpm instead of the built-in server, set
# APP_SERVER to the address of a server for APP_ROOT (e.g. 127.0.0.1:18183)
# whose config.php is a copy of config.test.php. SESSION_DIR and
# APP_ERROR_LOG say where that server keeps its sessions and PHP error log,
# and SESSION_USER is the user php-fpm runs as (the harness creates a session
# file as that user with sudo, because PHP only reads its own). <php-binary>
# is then only used for the command line scripts.
set -u
PHP=${1:?usage: tests/run.sh <php-binary> <out-dir> [-d ini=value ...]}
OUT=${2:?usage: tests/run.sh <php-binary> <out-dir> [-d ini=value ...]}
shift 2
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${APP_ROOT:-$ROOT}
FIXTURE_PHP=${FIXTURE_PHP:-php8.4}
B=http://127.0.0.1:18181
F=http://localhost:18180
REDIS=(redis-cli -n 7)
SESSION=wmrockstest

die() { echo "tests/run.sh: $*" >&2; exit 2; }

# --- Guards: everything below deletes things -----------------------------------
command -v "$PHP" > /dev/null || die "no such PHP binary: $PHP"
[ -f "$APP/public/index.php" ] && [ -f "$APP/data/.gitignore" ] && [ -d "$APP/vendor" ] \
  || die "$APP is not a webmention.rocks checkout with vendor/ installed"
case "$OUT" in /*) ;; *) die "the output directory must be an absolute path" ;; esac
if [ -e "$OUT" ] && [ ! -f "$OUT/.wmrocks-harness-out" ]; then
  die "$OUT exists and was not made by this harness; refusing to delete it"
fi
for d in response source; do
  if [ -e "$APP/data/$d" ] && [ ! -f "$APP/data/$d/.harness" ]; then
    die "$APP/data/$d exists and was not made by this harness; refusing to delete it"
  fi
done
foreign=$("${REDIS[@]}" --scan | grep -cv "^$B/")
[ "$foreign" = "0" ] || die "redis database 7 has $foreign keys that are not from this harness; refusing to empty it"

rm -rf "$OUT"
SESSIONS=${SESSION_DIR:-$OUT/sessions}
ERRLOG=${APP_ERROR_LOG:-$OUT/php-errors.log}
mkdir -p "$OUT/sessions" "$OUT/responses" "$OUT/state"
[ -d "$SESSIONS" ] || die "no such session directory: $SESSIONS"
rm -f "$ERRLOG"
touch "$OUT/.wmrocks-harness-out"
for d in response source; do
  rm -rf "$APP/data/$d"; mkdir -p "$APP/data/$d"; touch "$APP/data/$d/.harness"
done
"${REDIS[@]}" flushdb > /dev/null
[ "$APP" = "$ROOT" ] || cp "$ROOT/config.test.php" "$APP/config.test.php"

export FIXTURE_LOG="$OUT/fixture-requests.log" FIXTURE_STATE="$OUT/state" STREAM_LOG="$OUT/stream.log"
: > "$FIXTURE_LOG"; : > "$STREAM_LOG"

PHPFLAGS=(-d display_errors=0 -d log_errors=1 -d error_reporting=-1 -d "error_log=$OUT/php-errors.log"
          -d expose_php=0 -d "session.save_path=$OUT/sessions" "$@")

pids=()
trap 'kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null' EXIT
$FIXTURE_PHP -S 127.0.0.1:18180 "$ROOT/tests/fixtures/server.php" > "$OUT/fixture-server.log" 2>&1 & pids+=($!)
# The app's base URL is port 18181, but the app itself listens on 18182 and
# the harness connects there (curl --connect-to). The built-in server handles
# one request at a time, and while the app handles a webmention it posts to
# its own base URL at /streaming/pub; a second server on 18181 takes those.
CURL=(curl -s --connect-to 127.0.0.1:18181:${APP_SERVER:-127.0.0.1:18182})
if [ -z "${APP_SERVER:-}" ]; then
  ENV=test APP_ROOT="$APP" $PHP "${PHPFLAGS[@]}" -S 127.0.0.1:18182 -t "$APP/public" "$ROOT/tests/router.php" > "$OUT/server.log" 2>&1 & pids+=($!)
  # If something else has the port, the requests below would silently test
  # that instead
  sleep 0.3
  kill -0 "${pids[-1]}" 2>/dev/null || die "the app server did not start: $(tail -1 "$OUT/server.log")"
fi
$FIXTURE_PHP -S 127.0.0.1:18181 "$ROOT/tests/router.php" > "$OUT/stream-server.log" 2>&1 & pids+=($!)
for url in $F/ $B/assets/style.css; do
  for i in $(seq 50); do "${CURL[@]}" -o /dev/null "$url" && break; sleep 0.1; done
done
for i in $(seq 50); do curl -s -o /dev/null $B/streaming/pub && break; sleep 0.1; done
: > "$STREAM_LOG"

pass=0; fail=0
check() { if [ "$2" = "0" ]; then pass=$((pass+1)); else echo "  FAIL $1"; fail=$((fail+1)); fi; }
R="$OUT/responses"

# Save the response (status line and headers minus Date and Host, then body),
# the requests the app sent to the fixture server while handling it, and what
# it published to the streaming endpoint. Host is dropped because the
# built-in server only sends it before PHP 8.6.
record() {
  local name=$1; shift
  local before; before=$(wc -l < "$FIXTURE_LOG")
  local sbefore; sbefore=$(wc -l < "$STREAM_LOG")
  "${CURL[@]}" -D "$OUT/h.tmp" -o "$OUT/b.tmp" "$@"
  # With -I (a HEAD request) curl writes the headers to the body file too
  local a; for a in "$@"; do [ "$a" = "-I" ] && : > "$OUT/b.tmp"; done
  { grep -ivE '^(date|host):' "$OUT/h.tmp" | tr -d '\r'; cat "$OUT/b.tmp" 2>/dev/null; } > "$R/$name.txt"
  { echo "fetched:"; sed -n "$((before+1)),\$p" "$FIXTURE_LOG"
    echo "published:"; sed -n "$((sbefore+1)),\$p" "$STREAM_LOG"; } > "$R/$name.effects.txt"
  rm -f "$OUT/h.tmp" "$OUT/b.tmp"
}

# A source page on the fixture server that links to the given page of the app
src() { echo "$F/s/$1.html?t=$2"; }

# wm <name> <endpoint> <source> <target> [curl args]: send a webmention
wm() {
  local name=$1 ep=$2 s=$3 t=$4; shift 4
  record "$name" --data-urlencode "source=$s" --data-urlencode "target=$t" "$@" "$ep"
}

# The pages list responses newest first, by the second they arrived in. Give
# the responses sent so far scores in the order they were sent, so the order
# doesn't depend on how many of them landed in the same second.
order=0
stamp() { # stamp <test-key> <test-num> <id-prefix> <id-input>
  order=$((order+1))
  local id; id=$(printf %s "$4" | md5sum | cut -d' ' -f1)
  "${REDIS[@]}" zadd "$B/$1/$2/responses" XX $(( $(date +%s) - 5000 + order )) "$B/$3/$id" > /dev/null
}

# The one-time endpoint a page advertises
endpoint() { "${CURL[@]}" "$B$1" | grep -o "$2?key=[A-Za-z0-9]*" | head -1; }

# state_raw <name> <status> <body>: the same, with exactly this body
state_raw() { printf '%s\n%s' "$2" "$3" > "$OUT/state/$1"; }

# state <name> <status> <html>: what the fixture serves at /state/<name>.html
state() { printf '%s\n<!doctype html>\n<html><head><meta charset="utf-8"><title>State</title>%s</head><body>%s</body></html>\n' "$2" "${4:-}" "$3" > "$OUT/state/$1"; }

# --- Pages -----------------------------------------------------------------------
record get-home $B/
record head-home -I $B/
for n in $(seq 1 23) 24 abc; do
  record get-test-$n $B/test/$n
  record head-test-$n -I $B/test/$n
done
record get-test-1-expired "$B/test/1?expired"
record get-test-1-webmention $B/test/1/webmention
record get-test-99-webmention $B/test/99/webmention
for p in update/1 update/2 update/9 update/1/step/1 update/1/step/2 update/1/part/2 update/2/part/1 update/2/part/2 \
         update/1/step/9 update/9/step/1 update/1/part/1/webmention update/9/part/1/webmention \
         delete/1 delete/9 delete/1/webmention delete/9/webmention receive/1 receive/2 receive/9 \
         discovery nope test test/1/ auth; do
  record get-$(echo $p | tr / -) $B/$p
done
record head-delete-1 -I $B/delete/1
record post-home-405 -X POST $B/
record put-test-1-405 -X PUT $B/test/1
record post-receive-1-405 -X POST $B/receive/1
record options-home -X OPTIONS $B/
record get-encoded-path "$B/test/1%2Fwebmention"
record get-asset-through-nginx-path $B/assets/style.css

grep -q '^HTTP/1.1 200' $R/get-home.txt; check "home page" $?
grep -q '^Link: </test/1/webmention>; rel=webmention' $R/get-test-1.txt; check "test 1 advertises its endpoint in a Link header" $?
grep -q '^Link: </test/1/webmention?head=true>; rel=webmention' $R/head-test-1.txt; check "test 1 HEAD advertises the head=true endpoint" $?
grep -q '^LinK: ' $R/get-test-7.txt; check "test 7 sends the oddly cased LinK header" $?
[ "$(grep -c '^Link: ' $R/get-test-18.txt)" = "2" ]; check "test 18 sends two Link headers" $?
grep -q '^Access-Control-Allow-Origin: \*' $R/get-test-1.txt; check "CORS header" $?
grep -q '^HTTP/1.1 404' $R/get-nope.txt && grep -q '^Not Found$' $R/get-nope.txt; check "unknown path is 404" $?
grep -q '^HTTP/1.1 405' $R/post-home-405.txt; check "POST / is 405" $?

# --- Webmentions to a discovery test ------------------------------------------------
T=$B/test/1
for s in reply like repost bookmark reacji reacji2 mention named authorpage edge baddate event hcard twoentries latin1 nocharset; do
  wm wm-test1-$s $T/webmention "$(src $s test/1)" $T
  stamp test 1 response "$(src $s test/1)::$T"
done
wm wm-test1-redirect $T/webmention "$F/redirect/reply?t=test/1" $T
stamp test 1 response "$F/redirect/reply?t=test/1::$T"
wm wm-test1-reply-again $T/webmention "$(src reply test/1)" $T
stamp test 1 response "$(src reply test/1)::$T"
record get-test-1-responses $T
record head-test-1-responses -I $T
record get-discovery-responses $B/discovery

grep -q 'Got it!' $R/wm-test1-reply.txt; check "a reply webmention is accepted" $?
grep -q 'O&#039;Example\|O'"'"'Example' $R/get-test-1-responses.txt; check "the reply is shown on the test page" $?
grep -q '"hash":"[0-9a-f]\{32\}","html":"' $R/wm-test1-reply.effects.txt; check "the reply is published to the streaming endpoint" $?
! grep -q 'alert(1)' $R/get-test-1-responses.txt; check "script content is not shown" $?
grep -q '/s/author.html' $R/wm-test1-authorpage.effects.txt; check "the author page is fetched" $?

# Errors
wm wm-err-content-type $T/webmention "$(src reply test/1)" $T -H 'Content-Type: text/plain'
record wm-err-json -H 'Content-Type: application/json' --data "{\"source\":\"$(src reply test/1)\",\"target\":\"$T\"}" $T/webmention
record wm-err-multipart -F "source=$(src reply test/1)" -F "target=$T" $T/webmention
record wm-err-no-source --data-urlencode "target=$T" $T/webmention
record wm-err-no-target --data-urlencode "source=$(src reply test/1)" $T/webmention
record wm-err-empty -X POST -H 'Content-Type: application/x-www-form-urlencoded' $T/webmention
wm wm-err-source-ftp $T/webmention "ftp://localhost/s/reply.html" $T
wm wm-err-source-noscheme $T/webmention "localhost/s/reply.html" $T
wm wm-err-source-unparseable $T/webmention "http:///x" $T
wm wm-err-source-nohost $T/webmention "http:/s/reply.html" $T
wm wm-err-source-ip $T/webmention "http://127.0.0.1:18180/s/reply.html?t=test/1" $T
wm wm-err-source-nodns $T/webmention "http://nonexistent.invalid/post" $T
wm wm-err-source-refused $T/webmention "http://localhost:18199/post.html" $T
wm wm-err-source-redirect-loop $T/webmention "$F/redirect/loop" $T
wm wm-err-source-404 $T/webmention "$F/s/missing.html" $T
wm wm-err-source-404-with-links $T/webmention "$(src notfound-with-link test/1)" $T
wm wm-err-nolink $T/webmention "$(src nolink test/1)" $T
wm wm-err-nolink-browser $T/webmention "$(src nolink test/1)" $T -d via=browser
wm wm-err-target-otherhost $T/webmention "$(src reply test/1)" "http://other.example/test/1"
wm wm-err-target-noscheme $T/webmention "$(src reply test/1)" "127.0.0.1:18181/test/1"
wm wm-err-target-home $T/webmention "$(src reply test/1)" "$B/"
wm wm-err-target-notatest $T/webmention "$(src reply test/1)" "$B/discovery"
wm wm-err-target-othertest $T/webmention "$(src reply test/2)" "$B/test/2"
wm wm-err-target-update $T/webmention "$(src reply update/1)" "$B/update/1"
wm wm-err-test-99 $B/test/99/webmention "$(src reply test/99)" "$B/test/99"
record wm-err-array-params -d 'source[]=a' -d 'target[]=b' $T/webmention

grep -q '^invalid_content_type' $R/wm-err-content-type.txt; check "wrong content type is rejected" $?
grep -q '^no_link_found' $R/wm-err-nolink.txt; check "a source without the link is rejected" $?
grep -q 'private IP\|No DNS entry' $R/wm-err-source-ip.txt; check "an IP address source is rejected" $?
grep -q '^HTTP/1.1 400' $R/wm-err-target-othertest.txt; check "a target for another test is rejected" $?

# Tests whose page or path is the endpoint, or that have a false endpoint
wm wm-test15 $B/test/15 "$(src reply test/15)" $B/test/15
wm wm-test20 $B/test/20 "$(src reply test/20)" $B/test/20
wm wm-test21-query "$B/test/21/webmention?query=yes" "$(src reply test/21)" $B/test/21
wm wm-test21-noquery $B/test/21/webmention "$(src like test/21)" $B/test/21
record wm-test21-query-in-body --data-urlencode "source=$(src like test/21)" --data-urlencode "target=$B/test/21" -d query=yes "$B/test/21/webmention?query=yes"
wm wm-test22 $B/test/22/webmention "$(src reply test/22)" $B/test/22
wm wm-test11 $B/test/11/webmention "$(src reply test/11)" $B/test/11
record get-test-11-before-error $B/test/11
wm wm-test11-error $B/test/11/webmention/error "$(src reply test/11)" $B/test/11
record get-test-11-after-error $B/test/11
wm wm-test12-error-unseen $B/test/12/webmention/error "$(src like test/12)" $B/test/12
record get-test-15-responses $B/test/15
record get-test-21-responses $B/test/21

grep -q 'Got it!' $R/wm-test15.txt; check "test 15: the page is its own endpoint" $?
grep -q '^HTTP/1.1 400' $R/wm-test20.txt; check "test 20: a webmention to the page is an error" $?
grep -q 'Got it!' $R/wm-test21-query.txt && grep -q '^HTTP/1.1 400' $R/wm-test21-noquery.txt; check "test 21: the query string is required" $?
grep -q '"action":"delete"' $R/wm-test11-error.effects.txt; check "a webmention to a false endpoint deletes the response" $?

# A response is deleted when its source goes away
state gone 200 '<div class="h-entry"><a class="u-in-reply-to" href="{{TARGET}}">x</a><p class="e-content">Soon gone</p></div>'
wm wm-gone-1-accepted $B/test/3/webmention "$F/state/gone.html?t=test/3" $B/test/3
record get-test-3-before-delete $B/test/3
state gone 410 '<p>Gone</p>'
wm wm-gone-2-deleted-410 $B/test/3/webmention "$F/state/gone.html?t=test/3" $B/test/3
wm wm-gone-3-again $B/test/3/webmention "$F/state/gone.html?t=test/3" $B/test/3
record get-test-3-after-delete $B/test/3
state emptied 200 '<p><a href="{{TARGET}}">x</a> 👍 astral 𝒳</p>'
wm wm-emptied-1-accepted $B/test/5/webmention "$F/state/emptied.html?t=test/5" $B/test/5
state_raw emptied 410 ''
wm wm-emptied-2-deleted-empty-410 $B/test/5/webmention "$F/state/emptied.html?t=test/5" $B/test/5
state_raw emptied 200 ''
wm wm-emptied-3-empty-200 $B/test/5/webmention "$F/state/emptied.html?t=test/5" $B/test/5
state unlinked 200 '<p><a href="{{TARGET}}">x</a></p>'
wm wm-unlinked-1-accepted $B/test/4/webmention "$F/state/unlinked.html?t=test/4" $B/test/4
state unlinked 200 '<p>No link any more</p>'
wm wm-unlinked-2-deleted-200 $B/test/4/webmention "$F/state/unlinked.html?t=test/4" $B/test/4
state unlinked 500 '<p>Broken</p>'
wm wm-unlinked-3-500 $B/test/4/webmention "$F/state/unlinked.html?t=test/4" $B/test/4

grep -q 'HTTP 410.*has been deleted' $R/wm-gone-2-deleted-410.txt; check "a source that returns 410 is deleted" $?
grep -q 'HTTP 200.*has been deleted' $R/wm-unlinked-2-deleted-200.txt; check "a source that dropped the link is deleted" $?

# Test 23: the target redirects, and each URL works once
record test23-redirect $B/test/23/anything
page=$(grep -i '^location:' $R/test23-redirect.txt | tr -d '\r' | sed 's/^[^ ]* //')
record test23-page $B/test/23/$page
ep=$(grep -o 'webmention-endpoint/[A-Za-z0-9]*' $R/test23-page.txt | head -1)
record test23-page-again $B/test/23/$page
record test23-endpoint-get $B/test/23/page/$ep
wm test23-webmention $B/test/23/page/$ep "$(src reply test/23/page)" $B/test/23/page
wm test23-webmention-again $B/test/23/page/$ep "$(src reply test/23/page)" $B/test/23/page
record get-test-23-responses $B/test/23

grep -q '^HTTP/1.1 410' $R/test23-page-again.txt; check "test 23: the page works once" $?
grep -q 'Got it!' $R/test23-webmention.txt; check "test 23: the webmention is accepted" $?
grep -q '^Code expired' $R/test23-webmention-again.txt; check "test 23: the endpoint works once" $?

# --- Update tests -----------------------------------------------------------------
U=$B/update/1
S="$F/state/up1.html"
state up1 200 '<div class="h-entry"><p class="e-content">Links to <a href="{{APP}}update/1">the post</a></p><span class="p-author h-card">Updater</span></div>'
ep=$(endpoint /update/1 /update/1/part/1/webmention)
wm up1-nokey $B/update/1/part/1/webmention "$S" $U
wm up1-badkey "$B/update/1/part/1/webmention?key=nope" "$S" $U
wm up1-wrong-content-type "$B$ep" "$S" $U -H 'Content-Type: text/plain'
wm up1-part2-first "$B$(endpoint /update/1/part/2 /update/1/part/2/webmention)" "$S" $U/part/2
wm up1-wrong-target "$B$(endpoint /update/1 /update/1/part/1/webmention)" "$S" $B/update/2
ep=$(endpoint /update/1 /update/1/part/1/webmention)
wm up1-step1 "$B$ep" "$S" $U
wm up1-key-reused "$B$ep" "$S" $U
record up1-page-in-progress $U
wm up1-resent-unchanged "$B$(endpoint /update/1 /update/1/part/1/webmention)" "$S" $U
state up1 200 '<div class="h-entry"><p class="e-content">Links to <a href="{{APP}}update/1">the post</a> and <a href="{{APP}}update/1/part/2">part 2</a></p><span class="p-author h-card">Updater</span></div>'
wm up1-step2-part1 "$B$(endpoint /update/1 /update/1/part/1/webmention)" "$S" $U
record up1-page-two-of-three $U
wm up1-step2-part2 "$B$(endpoint /update/1/part/2 /update/1/part/2/webmention)" "$S" $U/part/2
record up1-page-passed $U
record up1-step-route "$B/update/1/step/1/webmention?key=x" --data-urlencode "source=$S" --data-urlencode "target=$U"
record up1-step-9 --data-urlencode "source=$S" --data-urlencode "target=$U" "$B/update/1/part/9/webmention?key=x"

grep -q 'completed step one' $R/up1-step1.txt; check "update 1: first webmention starts the test" $?
grep -q 'expired' $R/up1-key-reused.txt; check "update 1: an endpoint works once" $?
grep -q "passed the test" $R/up1-step2-part2.txt; check "update 1: passes after both update webmentions" $?

U=$B/update/2
S="$F/state/up2.html"
state up2 200 '<div class="h-entry"><p class="e-content"><a href="{{APP}}update/2">one</a></p></div>'
wm up2-missing-second-link "$B$(endpoint /update/2 /update/2/part/1/webmention)" "$S" $U
state up2 200 '<div class="h-entry"><p class="e-content"><a href="{{APP}}update/2">one</a> <a href="{{APP}}update/2/part/2">two</a></p></div>'
wm up2-step1-part1 "$B$(endpoint /update/2 /update/2/part/1/webmention)" "$S" $U
wm up2-step1-part2 "$B$(endpoint /update/2/part/2 /update/2/part/2/webmention)" "$S" $U/part/2
record up2-page-in-progress $U
wm up2-resent-unchanged "$B$(endpoint /update/2 /update/2/part/1/webmention)" "$S" $U
state up2 200 '<div class="h-entry"><p class="e-content"><a href="{{APP}}update/2">one</a></p></div>'
wm up2-step2-part1 "$B$(endpoint /update/2 /update/2/part/1/webmention)" "$S" $U
wm up2-step2-part2 "$B$(endpoint /update/2/part/2 /update/2/part/2/webmention)" "$S" $U/part/2
record up2-page-passed $U

grep -q "passed the test" $R/up2-step2-part2.txt; check "update 2: passes after the link is removed" $?

# --- Delete test ------------------------------------------------------------------
D=$B/delete/1
S="$F/state/del1.html"
state del1 410 '<p>Gone before it started</p>'
wm del1-already-gone "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
state del1 200 '<div class="h-entry"><p class="e-content"><a href="{{APP}}delete/1">the post</a></p><span class="p-author h-card">Deleter</span></div>'
wm del1-nokey $B/delete/1/webmention "$S" $D
wm del1-step1 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
record del1-page-in-progress $D
wm del1-still-linked "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
state del1 200 '<p>Link removed but not gone</p>'
wm del1-not-410 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
state del1 410 '<p>Gone</p>'
wm del1-step2 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
stamp delete 1 source "$S"
record del1-page-passed $D
S="$F/state/del2.html"
state del2 200 '<p><a href="{{APP}}delete/1">the post</a></p>'
wm del2-step1 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
state del2 200 '<p>Deleted, says the meta tag</p>' '<meta http-equiv="Status" content="410 Gone">'
wm del2-step2-meta "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
stamp delete 1 source "$S"
S="$F/state/del3.html"
state del3 200 '<div class="h-entry"><a class="u-in-reply-to" href="{{APP}}delete/1">the post</a><span class="e-content">👍</span></div>'
wm del3-step1 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
state_raw del3 410 ''
wm del3-step2-empty-410 "$B$(endpoint /delete/1 /delete/1/webmention)" "$S" $D
stamp delete 1 source "$S"
record del-page-two-passed $D
wm del-test-9 "$B/delete/9/webmention?key=x" "$S" $B/delete/9

grep -q 'completed step one' $R/del1-step1.txt; check "delete 1: first webmention starts the test" $?
grep -q "passed the test" $R/del1-step2.txt; check "delete 1: passes when the source returns 410" $?
grep -q "passed the test" $R/del2-step2-meta.txt; check "delete 1: passes with a meta http-equiv 410" $?
grep -q "passed the test" $R/del3-step2-empty-410.txt; check "delete 1: passes when the 410 response has no body" $?
grep -q '👍' $R/wm-test1-reacji.effects.txt; check "emoji in a response survive" $?

# --- Receiver tests (need a login) ---------------------------------------------------
${SESSION_USER:+sudo -n -u "$SESSION_USER"} $PHP "$ROOT/tests/seed-session.php" "$SESSIONS" $SESSION "$F/me.html"
C=(-b "PHPSESSID=$SESSION")
record recv-page-logged-in "${C[@]}" $B/receive/1
record recv2-page-logged-in "${C[@]}" $B/receive/2
record recv-start-logged-out "$B/receive/1/start?url=$F/target/202.html"
record recv-start-mismatch "${C[@]}" "$B/receive/1/start?url=http://other.example/post"
record recv-page-after-mismatch "${C[@]}" $B/receive/1
record recv-start-test-9 "${C[@]}" "$B/receive/9/start?url=$F/target/202.html"
record recv-unknown-code "${C[@]}" $B/receive/1/0123456789abcdef
record recv-unknown-code-test-9 "${C[@]}" $B/receive/9/0123456789abcdef
for t in 202 201 200json 400 500 tag none; do
  record recv-$t-start "${C[@]}" "$B/receive/1/start?url=$F/target/$t.html"
  code=$(grep -i '^location:' $R/recv-$t-start.txt | tr -d '\r' | sed 's#.*/##')
  record recv-$t-run "${C[@]}" $B/receive/1/$code
  record recv-$t-discover "${C[@]}" --data-urlencode "target=$F/target/$t.html" -d "code=$code:endpoint" $B/receive/discover
  endpoint_url=$(grep -o '"endpoint":"[^"]*"' $R/recv-$t-discover.txt | cut -d'"' -f4 | sed 's#\\/#/#g')
  record recv-$t-send "${C[@]}" --data-urlencode "source=$B/receive/1/$code" --data-urlencode "target=$F/target/$t.html" \
    --data-urlencode "endpoint=${endpoint_url:-$F/endpoint/none}" -d "code=$code" $B/receive/send-webmention
  record recv-$t-results "${C[@]}" $B/receive/1/$code
  record recv-$t-results-logged-out $B/receive/1/$code
done
record recv2-start "${C[@]}" "$B/receive/2/start?url=$F/target/400.html"
code=$(grep -i '^location:' $R/recv2-start.txt | tr -d '\r' | sed 's#.*/##')
record recv2-run "${C[@]}" $B/receive/2/$code
record recv2-discover "${C[@]}" --data-urlencode "target=$F/target/400.html" -d "code=$code:endpoint" $B/receive/discover
for i in 1 2 3; do
  record recv2-send-$i "${C[@]}" --data-urlencode "source=$B/receive/2/$code" --data-urlencode "target=$F/target/400.html" \
    --data-urlencode "endpoint=$F/endpoint/400" -d "code=$code:$i" $B/receive/send-webmention
done
record recv2-results "${C[@]}" $B/receive/2/$code
record recv-discover-no-target "${C[@]}" -d code=x $B/receive/discover
record recv-send-missing-params "${C[@]}" -d code=x $B/receive/send-webmention

grep -qF "\"endpoint\":\"http:\\/\\/localhost:18180\\/endpoint\\/202\"" $R/recv-202-discover.txt; check "receiver: discovers the endpoint" $?
grep -q '"code":202' $R/recv-202-send.txt; check "receiver: sends the webmention" $?
grep -q 'load_results();' $R/recv-202-results.txt; check "receiver: the run page shows the previous results" $?
! grep -q '<? ' $R/recv-202-run.txt; check "receiver: no PHP source is sent to the browser" $?

# --- Signing in ---------------------------------------------------------------------
J=(-b "$OUT/jar" -c "$OUT/jar")
state_of() { grep -i '^location:' "$R/$1.txt" | grep -o 'state=[^&]*' | cut -d= -f2 | tr -d '\r'; }
record auth-start-no-url $B/auth/start
record auth-start-invalid-url "$B/auth/start?url=mailto:someone@example.com"
record auth-start "${J[@]}" "$B/auth/start?url=$F/me.html&return-to=/receive/1"
record auth-callback "${J[@]}" "$B/auth/callback?code=ok&state=$(state_of auth-start)"
record auth-home "${J[@]}" $B/
record auth-test-page "${J[@]}" $B/test/1
record auth-signout "${J[@]}" $B/auth/signout
record auth-home-signed-out "${J[@]}" $B/
record auth2-start "${J[@]}" "$B/auth/start?url=localhost:18180/me-auth.html"
record auth2-callback "${J[@]}" "$B/auth/callback?code=ok-auth&state=$(state_of auth2-start)"
record auth2-home "${J[@]}" $B/
record auth2-signout "${J[@]}" $B/auth/signout
record auth3-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth3-bad-state "${J[@]}" "$B/auth/callback?code=ok&state=wrong"
record auth4-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth4-no-state "${J[@]}" "$B/auth/callback?code=ok"
record auth5-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth5-bad-code "${J[@]}" "$B/auth/callback?code=bad&state=$(state_of auth5-start)"
record auth6-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth6-other-me "${J[@]}" "$B/auth/callback?code=other-me&state=$(state_of auth6-start)"
record auth7-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth7-not-json "${J[@]}" "$B/auth/callback?code=not-json&state=$(state_of auth7-start)"
record auth8-start "${J[@]}" "$B/auth/start?url=$F/me.html"
record auth8-error-param "${J[@]}" "$B/auth/callback?error=access_denied&state=$(state_of auth8-start)"
record auth-callback-no-session "$B/auth/callback?code=ok&state=x"
record auth-start-unreachable "$B/auth/start?url=http://localhost:18199/"

grep -qi "^location: $F/indielogin//auth?" $R/auth-start.txt; check "sign-in goes to the IndieLogin server" $?
grep -qi '^location: /receive/1' $R/auth-callback.txt; check "sign-in returns to the return-to page" $?
grep -q 'class="logged-in"' $R/auth-home.txt && grep -q 'localhost:18180/me.html' $R/auth-home.txt; check "the home page shows who is signed in" $?
grep -qi "^location: $F/auth?" $R/auth2-start.txt; check "sign-in uses the profile's own authorization endpoint" $?
grep -q 'invalid_state' $R/auth3-bad-state.txt; check "a wrong state is reported" $?

# --- Image proxy --------------------------------------------------------------------
sig() { $FIXTURE_PHP -r 'echo hash_hmac("sha256", $argv[1], "test-secret");' "$1"; }
img() { # img <name> <url> [sig]
  record "$1" -G --data-urlencode "url=$2" --data-urlencode "sig=${3-$(sig "$2")}" $B/image
}
img image-ok "$F/img/photo.png"
img image-upstream-404 "$F/img/missing.png"
img image-upstream-500 "$F/img/error.png"
img image-bad-sig "$F/img/photo.png" 0000
img image-no-sig "$F/img/photo.png" ""
img image-not-http "photo.png"
img image-unreachable "http://localhost:18199/photo.png"
record image-no-url $B/image
record image-path-form "$B/image/photo.png?sig=$(sig photo.png)"

grep -q '^HTTP/1.1 200' $R/image-ok.txt && grep -qi '^content-type: image/png' $R/image-ok.txt; check "image proxy serves a signed image" $?
grep -q '^HTTP/1.1 400' $R/image-bad-sig.txt; check "image proxy rejects a bad signature" $?

# --- export.php (a maintenance script, run from the checkout) ------------------------
(cd "$APP" && ENV=test $PHP "${PHPFLAGS[@]}" export.php) > $R/export-script.txt 2>&1
echo "exit: $?" >> $R/export-script.txt

# --- What was stored ------------------------------------------------------------------
# The archived responses, pretty-printed, and every redis key with its type
# and its expiry rounded up to 10 minutes
mkdir -p $R/data
for f in "$APP"/data/response/*.json "$APP"/data/source/*.json; do
  [ -f "$f" ] || continue
  $FIXTURE_PHP -r 'echo json_encode(json_decode(file_get_contents($argv[1])), JSON_PRETTY_PRINT|JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE), "\n";' "$f" \
    > "$R/data/$(basename "$(dirname "$f")")-$(basename "$f").txt"
done
"${REDIS[@]}" --scan | sort | while read -r k; do
  ttl=$("${REDIS[@]}" ttl "$k")
  [ "$ttl" -gt 0 ] && ttl=$(( (ttl + 599) / 600 * 600 ))
  echo "$k $("${REDIS[@]}" type "$k") $ttl"
done > $R/redis-keys.txt
(cd "$APP/data" && ls response source) > $R/data-files.txt

# --- Summaries --------------------------------------------------------------------------
# PHP error log without timestamps and paths, counted by message
sed -E 's/^\[[^]]*\] //; s#'"$APP"'/##g; s#'"$ROOT"'/##g' "$ERRLOG" 2>/dev/null | sort | uniq -c | sort -rn > "$OUT/php-errors-summary.txt"
fatals=$(grep -ciE 'fatal|uncaught' "$OUT/php-errors-summary.txt")
echo "$(basename "$OUT"): $pass checks passed, $fail failed; $(ls $R/*.txt | grep -vc effects) responses; php error log: $(wc -l < "$OUT/php-errors-summary.txt") distinct messages, $fatals fatal"
[ "$fail" = "0" ]
