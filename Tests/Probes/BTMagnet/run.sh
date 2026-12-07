#!/bin/zsh
# 先运行 scripts/make-app.sh，再单独运行此联网探针。
set -eu
mode=${1:-magnet}
[[ "$mode" == magnet || "$mode" == debian-resume || "$mode" == delete || "$mode" == delete-live ]] || { echo "usage: $0 [magnet|debian-resume [退出字节数]|delete|delete-live]" >&2; exit 2; }
setopt extended_glob
unsetopt bg_nice
cd "${0:A:h}/../../.."
checkpoint=${2:-4194304}
[[ "$checkpoint" == <1-492388352> && $# -le 2 && ( "$mode" == debian-resume || $# -lt 2 ) ]] || { echo "阶段 A 的退出位置应为 1 至 492388352 字节" >&2; exit 2; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
helper="$PWD/.build/Rainkeep.app/Contents/Helpers/aria2c"
test -x "$helper" && test -f .build/debug/RainkeepCore.o || { echo "请先运行 ./scripts/make-app.sh" >&2; exit 1; }
work=$(mktemp -d "$PWD/.build/bt-magnet-probe.XXXXXX")
cleanup() {
    local logfile phase
    for logfile in "$work"/*.log(N); do
        phase=${logfile:t:r}
        # system.multicall 来自探针；仅输出 App 的方法名和 web seed 的范围请求。
        awk -v phase="$phase" '/^Range: bytes=|^HTTP\/1\.1 (206|404|416|503)|^GET \/cdimage\// { print "webseed phase="phase, $0 }
        /Executing RPC method aria2\./ {
            bucket = substr($2,1,6) sprintf("%02d", int(substr($2,7,2)/5)*5)
            if (bucket != last && count) { print "rpc phase="phase, last, "tellStatus="count; count=0 }
            last=bucket
            if ($NF == "aria2.tellStatus") count++
            else print "rpc phase="phase, $2, $NF
        } END { if (count) print "rpc phase="phase, last, "tellStatus="count }' "$logfile" || true
    done
    rm -rf "$work"
}
trap cleanup EXIT
probe_pid=
stop_probe() {
    if [[ -n "$probe_pid" ]]; then
        kill -TERM "$probe_pid" 2>/dev/null || true
        wait "$probe_pid" || true
    fi
    exit 1
}
trap stop_probe HUP INT TERM
mkdir -p "$work/Contents/Helpers" "$work/tmp" "$work/home"
export TMPDIR="$work/tmp/" CFFIXED_USER_HOME="$work/home" XDG_CACHE_HOME="$work/cache"
if [[ "$mode" == debian-resume ]]; then
    curl -fsSL -o "$work/debian.torrent" https://cdimage.debian.org/debian-cd/current/amd64/bt-cd/debian-13.8.0-amd64-netinst.iso.torrent
fi
export BT_PROBE_HELPER="$helper"
cat > "$work/Contents/Helpers/aria2c" <<'HELPER'
#!/bin/sh
if [ "${BT_PROBE_PHASE:-}" = delete-live ]; then set -- "$@" --enable-dht=false --enable-dht6=false --interface=lo0; fi
exec "$BT_PROBE_HELPER" "$@" --log="$BT_PROBE_LOG" --log-level=info
HELPER
chmod +x "$work/Contents/Helpers/aria2c"
probe=Tests/Probes/BTMagnet/Probe.swift
if [[ "$mode" == delete* ]]; then probe=Tests/Probes/BTDeletion/Probe.swift; fi
swiftc -swift-version 6 -module-cache-path "$work/modules" -parse-as-library -I .build/debug .build/debug/RainkeepCore.o \
    Sources/Rainkeep/*.swift~*RainkeepApp.swift "$probe" -o "$work/Probe"
run_phase() {
    local phase=$1 rc=0
    export BT_PROBE_LOG="$work/$phase.log" BT_PROBE_PHASE="$phase"
    "$work/Probe" "$work" "$checkpoint" "$phase" &
    probe_pid=$!
    wait "$probe_pid" || rc=$?
    probe_pid=
    return "$rc"
}
if [[ "$mode" == debian-resume ]]; then
    run_phase A || exit $?
    run_phase B || exit $?
else
    run_phase "$mode" || exit $?
fi
