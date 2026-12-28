#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product SiteDock
root="$(mktemp -d "$PWD/.build/UI.XXXXXXXX")"
export SITEDOCK_TEST_HOME="$root" SITEDOCK_TEST_MODE=ui
echo "检验目录 $root"
mkdir -p "$root/Fixtures/Test Site" "$root/Fixtures/SampleWeb"
cat > "$root/Fixtures/Test Site/index.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>输入测试</title>
<style>
body{margin:0;padding:16px; background:oklch(0.97 0.01 227); color:oklch(0.32 0.05 227);font:18px system-ui}
input{padding:12px 16px;font:18px system-ui;border:1px solid oklch(0.55 0.05 227);border-radius:8px}
</style>
<input aria-label="输入测试" placeholder="在这里输入内容"><p>测试本地输入、存储与滚动。</p>
<script>
const f = document.querySelector('input')
f.value = ''
function update() { document.title = '输入测试' + (f.value ? ' ' + f.value : '') }
f.oninput = update
update()
</script>
HTML
if [[ -n "${SITEDOCK_SITE_COPY:-}" && -d "$SITEDOCK_SITE_COPY" ]]; then
    cp -R "$SITEDOCK_SITE_COPY/." "$root/Fixtures/SampleWeb/"
else
    echo '<!doctype html><meta charset="utf-8"><title>第二个项目 · Python 服务</title><h1>本地 Web 服务</h1>' > "$root/Fixtures/SampleWeb/index.html"
    printf 'run:\n\tpython3 -m http.server $(PORT) --bind 127.0.0.1\n' > "$root/Fixtures/SampleWeb/Makefile"
fi
python3 - "$root" <<'PY'
import os, json, sys
root=sys.argv[1]
config={"version":1,"roots":[os.path.join(root,'Fixtures')],"excluded":[],"sites":[],"chromePath":"","keepSnapshots":True,"scanOnOpen":True,"sortByName":False}
if os.environ.get("SITEDOCK_TEST_DISCOVERY")=="1":
    config["roots"].append(os.path.expanduser("~"))
with open(os.path.join(root,"library.json"),"w") as f: json.dump(config,f)
PY
.build/debug/SiteDock
test -f "$root/passed"
