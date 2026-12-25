#!/bin/zsh
set -e
D="${FIX_DIR:-$HOME/sideloadly-gsa-fix}"
mkdir -p "$D" && chmod 700 "$D" && cd "$D"

# 1. Isolated Python env with mitmproxy
python3 -m venv venv
./venv/bin/pip install -q mitmproxy

# 2. Generate the proxy's CA (stays in this folder, NOT added to the system keychain)
./venv/bin/mitmdump --set confdir="$D/mitm" -p 18899 -q & P=$!
for i in {1..60}; do [ -f mitm/mitmproxy-ca-cert.pem ] && break; sleep 1; done; kill $P

# 3. CA bundles: Sideloadly trusts its own certifi + our proxy CA; proxy trusts Apple's roots upstream
cat /Applications/Sideloadly.app/Contents/Frameworks/certifi/cacert.pem mitm/mitmproxy-ca-cert.pem > ca-bundle.pem
security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain > upstream-ca.pem

# 4. Addon: swap the blocked Xcode client id for akd (header AND request body)
cat > fix_gsa.py <<'PY'
import re, plistlib
from mitmproxy import http

def fix(ci: str) -> str:
    return re.sub(r"com\.apple\.dt\.Xcode/[0-9.]+", "com.apple.akd/1.0", ci)

def request(flow: http.HTTPFlow):
    h = flow.request.headers
    if "X-MMe-Client-Info" in h:
        h["X-MMe-Client-Info"] = fix(h["X-MMe-Client-Info"])
    try:
        doc = plistlib.loads(flow.request.raw_content)
        cpd = doc.get("Request", {}).get("cpd")
        if isinstance(cpd, dict) and "X-MMe-Client-Info" in cpd:
            cpd["X-MMe-Client-Info"] = fix(cpd["X-MMe-Client-Info"])
            flow.request.content = plistlib.dumps(doc, fmt=plistlib.FMT_XML)
    except Exception:
        pass
PY

# 5. Launcher
cat > "Sideloadly (fix).command" <<'SH'
#!/bin/zsh
D="$(cd "$(dirname "$0")" && pwd)"
osascript -e 'quit app "Sideloadly"' 2>/dev/null; sleep 2
"$D/venv/bin/mitmdump" --set confdir="$D/mitm" --set ssl_verify_upstream_trusted_ca="$D/upstream-ca.pem" \
  --listen-host 127.0.0.1 -p 8899 --allow-hosts '^gsa\.apple\.com(:443)?$' -s "$D/fix_gsa.py" > "$D/proxy.log" 2>&1 &
PROXY=$!; sleep 3
HTTPS_PROXY=http://127.0.0.1:8899 HTTP_PROXY=http://127.0.0.1:8899 NO_PROXY=localhost,127.0.0.1 \
REQUESTS_CA_BUNDLE="$D/ca-bundle.pem" SSL_CERT_FILE="$D/ca-bundle.pem" \
  /Applications/Sideloadly.app/Contents/MacOS/Sideloadly >/dev/null 2>&1
kill $PROXY 2>/dev/null
SH
chmod +x "Sideloadly (fix).command"
echo "Done. Launch Sideloadly via: $D/Sideloadly (fix).command"