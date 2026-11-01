#!/bin/sh
# End-to-end: local feed served by python, daemon in a temp dir, socket + HTTP + SSE checks.
set -e
cd "$(dirname "$0")/.."
D=$(mktemp -d); export FEEDDAEMON_DATA=$D/data FEEDDAEMON_SOCKET=$D/s.sock
mkdir -p $D/www $FEEDDAEMON_DATA; echo '{"allow_private_hosts": true}' > $FEEDDAEMON_DATA/config.json  # the test feed is on 127.0.0.1
 cat > $D/www/f.xml <<X
<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x/</link><description>d</description>
<item><title>Eins</title><link>http://x/1</link><guid>1</guid><pubDate>Wed, 07 Oct 2026 10:00:00 GMT</pubDate></item></channel></rss>
X
python3 -m http.server 8099 -d $D/www >/dev/null 2>&1 & W=$!
nim c --hints:off -d:debug -o:feeddaemon src/feeddaemon.nim
./feeddaemon run --http 127.0.0.1:8766 & P=$!
trap 'kill $P $W 2>/dev/null; rm -rf $D' EXIT
sleep 1.5
TOKEN=$(./feeddaemon token create winpc 5)
curl -sf -H "Authorization: Bearer $TOKEN" -d '{"action":"subscribe","url":"http://127.0.0.1:8099/f.xml"}' http://127.0.0.1:8766/rpc >/dev/null
sleep 4
curl -sf -H "Authorization: Bearer $TOKEN" -d '{"action":"articles","after_id":0}' http://127.0.0.1:8766/rpc | grep -q '"title":"Eins"'
[ "$(curl -s -o /dev/null -w '%{http_code}' -d '{"action":"ping"}' http://127.0.0.1:8766/rpc)" = 401 ]
./feeddaemon status | grep -q winpc
# token management: local socket only
sockcall() { python3 -c 'import socket,sys;s=socket.socket(socket.AF_UNIX);s.connect(sys.argv[1]);s.sendall((sys.argv[2]+"\n").encode());print(s.makefile().readline())' "$FEEDDAEMON_SOCKET" "$1"; }
T2=$(sockcall '{"action":"create_token","app_id":"newsboard"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])')
curl -sf -H "Authorization: Bearer $T2" -d '{"action":"status"}' http://127.0.0.1:8766/rpc | grep -q '"ok":true'
curl -s -H "Authorization: Bearer $T2" -d '{"action":"create_token","app_id":"x"}' http://127.0.0.1:8766/rpc | grep -q 'local socket'
sockcall '{"action":"create_token","app_id":"Bad Id"}' | grep -q '"ok":false'
sockcall '{"action":"revoke_token","app_id":"newsboard"}' | grep -q '"revoked":1'
[ "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $T2" -d '{"action":"status"}' http://127.0.0.1:8766/rpc)" = 401 ]
# monitor token: every app readable, refresh allowed, nothing else; never shows up as an app itself
TM=$(./feeddaemon token create --all)
rpcm() { curl -s -H "Authorization: Bearer $TM" -d "$1" http://127.0.0.1:8766/rpc; }
rpcm '{"action":"status"}' | grep -q '"app_id":"winpc"'
rpcm '{"action":"list_feeds","app_id":"winpc"}' | grep -q '127.0.0.1:8099/f.xml'
rpcm '{"action":"refresh","app_id":"winpc"}' | grep -q '"ok":true'
rpcm '{"action":"subscribe","app_id":"winpc","url":"http://e/x"}' | grep -q 'monitor token'
rpcm '{"action":"register","app_id":"evil"}' | grep -q 'monitor token'
rpcm '{"action":"set_config","retention_days":1}' | grep -q 'monitor token'
! ./feeddaemon apps | grep -qF '"*"'
[ "$(./feeddaemon token revoke --all)" = "revoked 1 token(s)" ]
echo OK
