#!/usr/bin/env bash
# Exercise the workflow without an SDK, network access or an actual delay.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH"
export CALLS="$tmp/calls"
export GITHUB_ACTIONS=true FLUTTER_ROOT="$tmp/sdk" GRADLE_USER_HOME="$tmp/original"
mkdir -p "$GRADLE_USER_HOME"

cat >"$tmp/flutter" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ "$1" == build && "$3" == --release ]]
if [[ "$GRADLE_USER_HOME" != "$ORIGINAL_HOME" ]]; then
  init="$GRADLE_USER_HOME/init.d/kotlin.init.gradle"
  grep -Fq 'includeGroup("org.jetbrains.kotlin")' "$init"
  grep -Fq 'packages/flutter_tools/gradle' "$init"
  grep -Fq 'https://maven-central.storage-download.googleapis.com/maven2/' "$init"
  echo "$GRADLE_USER_HOME" >"$CALLS.home"
  echo mirror >>"$CALLS"
fi
echo "$2" >>"$CALLS"
if [[ "$2" == "$FAIL_PACKAGE" ]]; then
  if [[ "$REPEAT" == no ]] && grep -q '^sleep ' "$CALLS"; then exit 0; fi
  echo "$DIAGNOSTIC" >&2
  exit 17
fi
STUB
cat >"$tmp/sleep" <<'STUB'
#!/usr/bin/env bash
echo "sleep $1" >>"$CALLS"
STUB
chmod +x "$tmp/flutter" "$tmp/sleep"

check_build() {
  export FAIL_PACKAGE=$1 DIAGNOSTIC=$2 REPEAT=$3
  export ORIGINAL_HOME="$GRADLE_USER_HOME"
  : >"$CALLS"
  rm -f "$CALLS.home"
  local status=0
  bash build-android-packages.sh >"$tmp/log" 2>&1 || status=$?
  [[ ! -e "$ORIGINAL_HOME/init.d" ]]
  if [[ -f "$CALLS.home" ]]; then
    [[ ! -e "$(cat "$CALLS.home")" ]]
  fi
  if [[ "$status" != "$4" || $(paste -sd, "$CALLS") != "$5" ]]; then
    cat "$tmp/log" "$CALLS" >&2
    exit 1
  fi
}

limit="Could not GET 'https://repo.maven.apache.org/maven2/example.pom'. Received status code 429 from server: Too Many Requests"
check_build none '' no 0 'apk,appbundle'
check_build apk "$limit" no 0 'apk,sleep 60,apk,appbundle'
check_build appbundle "$limit" no 0 'apk,appbundle,sleep 60,appbundle'
check_build apk "$limit" yes 17 'apk,sleep 60,apk'
check_build apk "Compilation failed on line 429" yes 17 'apk'
check_build appbundle "${limit/429/403}" yes 17 'apk,appbundle'
check_build apk "${limit/repo.maven.apache.org/example.invalid}" yes 17 'apk'
check_build appbundle "${limit/GET/HEAD}" yes 17 'apk,appbundle,sleep 60,appbundle'

kotlin="Could not GET 'https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-gradle-plugins-bom/2.2.20/kotlin-gradle-plugins-bom-2.2.20.pom'. Received status code 429 from server: Too Many Requests"
check_build apk "$kotlin" no 0 'apk,sleep 60,mirror,apk,mirror,appbundle'
check_build appbundle "${kotlin/GET/HEAD}" yes 17 'apk,appbundle,sleep 60,mirror,appbundle'
check_build apk "${kotlin/kotlin\//kotlinx\/}" no 0 'apk,sleep 60,apk,appbundle'
GITHUB_ACTIONS=false check_build apk "$kotlin" no 0 'apk,sleep 60,apk,appbundle'
FLUTTER_ROOT='' check_build apk "$kotlin" no 0 'apk,sleep 60,apk,appbundle'
