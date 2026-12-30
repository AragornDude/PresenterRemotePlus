#!/usr/bin/env bash
# Publishes a GitHub release with a signed APK (picked up by Obtainium).
#
#   tool/release.sh 1.2.0 ["What changed"]
#
# Sets pubspec's version to 1.2.0 with the next build number, runs the
# tests, builds the APK, checks it is signed with the release key, commits,
# tags v1.2.0, pushes and creates the release. Needs: a clean git tree,
# android/key.properties (see README → Releasing) and the GitHub CLI (gh).
set -euo pipefail
cd "$(dirname "$0")/.."

# SHA-256 of the release certificate. Every release must match it, or
# installed copies refuse the update.
RELEASE_CERT=f0d68a1cb34ae04b691643e8668dd6c8cb0684c040da58ec7f1b75f24bf546e9

version=${1:?usage: tool/release.sh <version, e.g. 1.2.0> [notes]}
notes=${2:-}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.0"; exit 1; }
tag="v$version"

command -v gh >/dev/null || { echo "Install the GitHub CLI first: sudo pacman -S github-cli && gh auth login"; exit 1; }
[[ -f android/key.properties ]] || { echo "android/key.properties is missing (release signing key)"; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo "Commit or stash your changes first"; exit 1; }
git rev-parse -q --verify "refs/tags/$tag" >/dev/null && { echo "$tag already exists"; exit 1; }

build=$(sed -n 's/^version: [0-9.]*+\([0-9]*\)$/\1/p' pubspec.yaml)
next=$((build + 1))
sed -i "s/^version: .*/version: $version+$next/" pubspec.yaml

flutter test
flutter build apk --release

apk=build/app/outputs/flutter-apk/app-release.apk
apksigner=$(ls -d "${ANDROID_HOME:-/opt/android-sdk}"/build-tools/* | sort -V | tail -1)/apksigner
cert=$("$apksigner" verify --print-certs "$apk" | sed -n 's/.*certificate SHA-256 digest: //p' | head -1)
if [[ $cert != "$RELEASE_CERT" ]]; then
  git checkout -- pubspec.yaml
  echo "APK is signed with the wrong key ($cert); not releasing"
  exit 1
fi

out=build/PresenterRemotePlus-$tag.apk
cp "$apk" "$out"

git commit -qam "Release $tag"
git tag -a "$tag" -m "Release $tag"
git push -q origin HEAD "$tag"

if [[ -n $notes ]]; then
  gh release create "$tag" "$out" --title "$tag" --notes "$notes"
else
  gh release create "$tag" "$out" --title "$tag" --generate-notes
fi
echo "Released $tag"
