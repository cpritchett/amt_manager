#!/usr/bin/env bash
# Run from a clean checkout. No release token or write permission required.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
if [[ ${1:-} != --local ]]; then
  fetch() {
    curl --fail --location --retry 3 "https://github.com/$1" -o "$tmp/$2"
    echo "$3  $tmp/$2" | sha256sum --check
  }
  fetch gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz leaks.tgz \
    551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
  fetch google/osv-scanner/releases/download/v2.8.1/osv-scanner_linux_amd64 osv-scanner \
    57f5f728d1d2e5fe74c38e9e900d3ce707316b206360cfc3a798eb997d183b1f
  fetch zizmorcore/zizmor/releases/download/v1.33.1/zizmor-x86_64-unknown-linux-gnu.tar.gz zizmor.tgz \
    3e6a301c7a820a2501915f5a9de8c0486da82bdec7965f068477538a98743d43
  tar -xzf "$tmp/leaks.tgz" -C "$tmp" gitleaks
  tar -xzf "$tmp/zizmor.tgz" -C "$tmp" zizmor
  chmod +x "$tmp/osv-scanner"
  export PATH="$tmp:$PATH"
fi

# Self-test the detectors without adding a token or an unsafe workflow to git.
mkdir "$tmp/fixture"
printf 'token = "ghp_%s"\n' 'aBcDeFgH1234567890ijKLMNOPqrstUVwxYz' > "$tmp/fixture/example.txt"
status=0
gitleaks dir --redact=100 --no-banner --exit-code 17 "$tmp/fixture" >/dev/null 2>&1 || status=$?
[[ $status == 17 ]] || { echo 'Gitleaks did not flag the dummy token'; exit 1; }

mkdir "$tmp/source"
git archive HEAD | tar -xf - -C "$tmp/source"
gitleaks dir --redact=100 --no-banner "$tmp/source"
zizmor --offline --min-severity high .github/workflows
python3 scripts/check-advisories.py
