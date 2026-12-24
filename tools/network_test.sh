#!/bin/bash
# Two separated networks joined by a virtual cable, the real command line tool on
# both ends. Unplugs the cable, loses packets, fills the disk, kills the receiver.
# Needs root on Linux. Usage: tools/network_test.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
w=$(mktemp -d); bin=$w/utransfer
(cd "$here/core" && dart compile exe bin/utransfer.dart -o "$bin" >/dev/null 2>&1) || { echo "could not compile"; exit 1; }
A=uta$$ B=utb$$
clean() { ip netns pids $A 2>/dev/null | xargs -r kill -9; ip netns pids $B 2>/dev/null | xargs -r kill -9
  ip netns del $A; ip netns del $B; umount "$w/small" 2>/dev/null; rm -rf "$w"; }
trap clean EXIT
ip netns add $A; ip netns add $B
ip link add va$$ netns $A type veth peer name vb$$ netns $B
ip -n $A addr add 10.9.0.1/24 dev va$$; ip -n $B addr add 10.9.0.2/24 dev vb$$
for n in $A $B; do ip -n $n link set lo up; done
ip -n $A link set va$$ up; ip -n $B link set vb$$ up
sleep 1
bad=0
say() { echo "$1  $2"; [ "$1" = PASS ] || bad=1; }
receiver() { mkdir -p "$1" "$w/hb"; HOME=$w/hb ip netns exec $B "$bin" receive "$1" --yes >"$w/rx.log" 2>&1 & rx=$!; sleep 1.5; }
stop() { kill -9 $rx 2>/dev/null; wait $rx 2>/dev/null; }
send() { mkdir -p "$w/ha"; HOME=$w/ha timeout "$1" ip netns exec $A "$bin" send 10.9.0.2 "${@:2}" >"$w/tx.log" 2>&1; }
ms() { date +%s%3N; }

head -c 600M /dev/urandom >"$w/big.bin"; head -c 120M /dev/urandom >"$w/mid.bin"

receiver "$w/plain"; t=$(ms); send 60 "$w/big.bin"; t=$(( $(ms) - t ))
cmp -s "$w/big.bin" "$w/plain/big.bin" && say PASS "600 MB identical ($(grep -o '[0-9.]* [KMG]B/s' "$w/rx.log" | tail -1))" || say FAIL "600 MB"
stop

# Percent of $2 bytes that have arrived in $1 so far, read from the receiver's own record.
percent() { cat "$1"/.universal-transfer/*/arrived 2>/dev/null | awk -v t="$2" 'NF==3 {s+=$3-$2} END {print int(s*100/t)}'; }
size=$(stat -c %s "$w/big.bin")
# Waits until some, but not all, has arrived.
middle() { for _ in $(seq 200); do at=$(percent "$1" $size); [ "$at" -ge 15 ] && break; sleep .1; done; }

receiver "$w/cable"; t=$(ms); send 100 "$w/big.bin" & s=$!
middle "$w/cable"; ip -n $B link set vb$$ down; sleep 24; still=$(percent "$w/cable" $size); ip -n $B link set vb$$ up; wait $s
cmp -s "$w/big.bin" "$w/cable/big.bin" && [ "$still" -lt 90 ] && [ "$at" -ge 15 ] && say PASS "cable pulled at $at% for 24 s: continued by itself, identical, $(( ($(ms) - t) / 1000 )) s in all" || say FAIL "cable pulled at $at%/$still%: $(tail -c 200 "$w/tx.log")"
stop

receiver "$w/killed"; send 100 "$w/big.bin" & s=$!
middle "$w/killed"; stop; still=$(percent "$w/killed" $size); receiver "$w/killed"; wait $s
cmp -s "$w/big.bin" "$w/killed/big.bin" && [ "$still" -ge 15 ] && [ "$still" -lt 90 ] && say PASS "receiver killed at $still% and started again: continued, identical" || say FAIL "receiver killed at $still%: $(tail -c 200 "$w/tx.log")"
stop

for n in $A $B; do ip netns exec $n iptables -A INPUT -p tcp -m statistic --mode random --probability 0.03 -j DROP; done
receiver "$w/lossy"; t=$(ms); send 90 "$w/mid.bin" "hello"; t=$(( $(ms) - t ))
lost=$(ip netns exec $B iptables -nvxL INPUT | awk '/statistic/ {print $1}')
cmp -s "$w/mid.bin" "$w/lossy/mid.bin" && [ "$lost" -gt 10 ] && say PASS "3% of packets lost each way ($lost at the receiver): 120 MB identical in $(( t / 1000 )) s" || say FAIL "lossy, $lost lost, $(cmp -s "$w/mid.bin" "$w/lossy/mid.bin" && echo identical || echo different): $(tail -c 200 "$w/tx.log")"
stop
for n in $A $B; do ip netns exec $n iptables -F; done

mkdir "$w/small"; mount -t tmpfs -o size=20M none "$w/small"
receiver "$w/small"; t=$(ms); send 40 "$w/mid.bin"; t=$(( $(ms) - t ))
grep -q "no space" "$w/tx.log" && [ $t -lt 15000 ] && say PASS "full disk: sender is told at once" || say FAIL "full disk after $t ms: $(tail -c 300 "$w/tx.log")"
stop

mkdir "$w/many"; for i in $(seq 5000); do echo $i >"$w/many/$i.txt"; done
receiver "$w/lots"; t=$(ms); send 60 "$w/many"
diff -rq "$w/many" "$w/lots/many" >/dev/null && say PASS "5,000 small files identical in $(( ($(ms) - t) / 1000 )) s" || say FAIL "small files: $(tail -c 200 "$w/tx.log")"
stop
exit $bad
