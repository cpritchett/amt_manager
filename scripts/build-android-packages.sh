#!/usr/bin/env bash
# Retry only the affected unsigned package, after Flutter's own quick retry.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
log="$tmp/build.log"

for package in apk appbundle; do
  if flutter build "$package" --release 2>&1 | tee "$log"; then
    continue
  else
    status=$?
  fi
  if ! grep -Eq "Could not (GET|HEAD) 'https://repo[.]maven[.]apache[.]org/[^']+'[.] Received status code 429 " "$log"; then
    exit "$status"
  fi
  echo "Maven Central rate limited the $package build. Retrying once in 60 seconds." >&2
  # The Flutter SDK's included Gradle build gets Kotlin from the plugin
  # portal, which redirects to Central. Keep the fallback out of app repos
  # and never install an init script in a developer's Gradle home.
  if [[ ${GITHUB_ACTIONS:-} == true && -n ${FLUTTER_ROOT:-} ]] &&
      grep -Eq "Could not (GET|HEAD) 'https://repo[.]maven[.]apache[.]org/maven2/org/jetbrains/kotlin/[^']+'[.] Received status code 429 " "$log"; then
    export GRADLE_USER_HOME="$tmp/gradle"
    mkdir -p "$GRADLE_USER_HOME/init.d"
    echo "Retrying Kotlin plugin dependencies via Google's Maven Central mirror." >&2
    cat >"$GRADLE_USER_HOME/init.d/kotlin.init.gradle" <<'GRADLE'
gradle.beforeSettings { settings ->
    def flutterTools = new File(System.getenv("FLUTTER_ROOT"), "packages/flutter_tools/gradle")
    if (settings.settingsDir.canonicalFile == flutterTools.canonicalFile) {
        settings.pluginManagement.repositories {
            maven {
                url = uri("https://maven-central.storage-download.googleapis.com/maven2/")
                content { includeGroup("org.jetbrains.kotlin") }
            }
            gradlePluginPortal()
        }
    }
}
GRADLE
  fi
  sleep 60
  flutter build "$package" --release
done
