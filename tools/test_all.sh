#!/usr/bin/env bash
# Runs every automatic test, slow ones included, and says at the end what
# failed or was left out. Takes about 5 minutes.
#   tools/test_all.sh            everything this computer can run
# The network test needs Linux and root. The browser test needs Node with
# Playwright and a Chromium.
set -u
cd "$(dirname "$0")/.."
root=$PWD
logs=$(mktemp -d)
failed=0
step() { # name, folder, command...
  local name=$1 dir=$2; shift 2
  if (cd "$root/$dir" && "$@") >"$logs/$name.log" 2>&1; then
    echo "PASS     $name"
  else
    echo "FAIL     $name   see $logs/$name.log"; failed=1
  fi
}
left() { echo "NOT RUN  $1: $2"; }

(cd core && dart pub get && cd ../app && flutter pub get) >"$logs/setup.log" 2>&1 || { cat "$logs/setup.log"; exit 1; }
step engine-analyze core dart analyze
step engine-tests core dart test -j 3 -r expanded
step app-analyze app flutter analyze
step app-tests app flutter test -j 2 -r expanded
if [ "$(uname)" = Linux ] && [ "$(id -u)" = 0 ]; then
  step network . bash tools/network_test.sh
else
  left network "needs Linux and root"
fi
if NODE_PATH=$(npm root -g 2>/dev/null) node -e 'require("playwright")' 2>/dev/null; then
  step browser . node tools/browser_test.mjs
else
  left browser "needs Node with Playwright"
fi
echo "Logs: $logs"
exit $failed
