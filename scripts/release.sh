#!/usr/bin/env bash
set -euo pipefail

OWNER="KasperLuna"
REPO="mixper"
BRANCH="master"
DEFAULT_KEY_FILE="$HOME/.config/mixper/release-ed25519.key"
KEY_FILE="${MIXPER_RELEASE_KEY_FILE:-$DEFAULT_KEY_FILE}"

INVOKE_DIR="$PWD"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT_YML="$ROOT/project.yml"
UPDATER_SOURCE="$ROOT/Mixper/Core/Updates/AppUpdater.swift"
CACHE_DIR="$ROOT/.build/release/DerivedData"

usage() {
  cat <<'USAGE'
Usage:
  scripts/release.sh <version> [options]
  scripts/release.sh --init-key

Builds, ad-hoc signs, zips, signs appcast.json, publishes to GitHub Releases,
and verifies the uploaded assets.

Arguments:
  <version>             Release version in MAJOR.MINOR.PATCH form (e.g. 1.0.0).
                        project.yml is updated, regenerated, committed, and
                        pushed when the version differs from MARKETING_VERSION.

Options:
  --dry-run             Build and stage artifacts locally; do not commit, tag,
                        push, or create a release.
  --skip-tests          Skip the xcodebuild test gate.
  --force               Replace an existing tag and release.
  --notes-file <path>   Append this Markdown file to the release notes.
  --init-key            Generate the Ed25519 release key at
                        ~/.config/mixper/release-ed25519.key (or
                        MIXPER_RELEASE_KEY_FILE) and print its public key.
  -h, --help            Show this help.

Environment:
  MIXPER_RELEASE_KEY_FILE  Override the release private key path.
USAGE
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

note() {
  printf '==> %s\n' "$*"
}

swift_priv_pub() {
  PRIV_B64="$1" swift -e '
import CryptoKit
import Foundation
let env = ProcessInfo.processInfo.environment
guard let data = Data(base64Encoded: env["PRIV_B64"] ?? ""),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { exit(1) }
print(key.publicKey.rawRepresentation.base64EncodedString())
'
}

swift_sign() {
  PRIV_B64="$1" SIGN_INPUT="$2" swift -e '
import CryptoKit
import Foundation
let env = ProcessInfo.processInfo.environment
guard let keyData = Data(base64Encoded: env["PRIV_B64"] ?? ""),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData),
      let input = env["SIGN_INPUT"] else { exit(1) }
let data = try Data(contentsOf: URL(fileURLWithPath: input))
let signature = try key.signature(for: data)
print(signature.base64EncodedString())
'
}

swift_verify() {
  PUB_B64="$1" SIGN_INPUT="$2" SIG_B64="$3" swift -e '
import CryptoKit
import Foundation
let env = ProcessInfo.processInfo.environment
guard let pubData = Data(base64Encoded: env["PUB_B64"] ?? ""),
      let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData),
      let signature = Data(base64Encoded: env["SIG_B64"] ?? ""),
      let input = env["SIGN_INPUT"] else { exit(1) }
let data = try Data(contentsOf: URL(fileURLWithPath: input))
exit(pub.isValidSignature(signature, for: data) ? 0 : 1)
'
}

init_key() {
  local dir out priv pub
  dir="$(dirname "$KEY_FILE")"
  mkdir -p "$dir"
  chmod 700 "$dir"
  if [ -e "$KEY_FILE" ]; then
    die "Release key already exists at $KEY_FILE"
  fi
  out="$(swift -e '
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
')"
  priv="$(printf '%s\n' "$out" | sed -n '1p')"
  pub="$(printf '%s\n' "$out" | sed -n '2p')"
  umask 077
  printf '%s\n' "$priv" > "$KEY_FILE"
  chmod 600 "$KEY_FILE"
  note "Wrote release private key to $KEY_FILE"
  printf 'Public key (embed in AppUpdater.productionPublicKey): %s\n' "$pub"
}

semver_gt() {
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<< "$1"
  IFS=. read -r b1 b2 b3 <<< "$2"
  if [ "$a1" -ne "$b1" ]; then [ "$a1" -gt "$b1" ]; return $?; fi
  if [ "$a2" -ne "$b2" ]; then [ "$a2" -gt "$b2" ]; return $?; fi
  [ "$a3" -gt "$b3" ]
}

MODE="release"
VERSION=""
DRY_RUN=0
SKIP_TESTS=0
FORCE=0
NOTES_FILE=""

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

case "$1" in
  --init-key)
    MODE="init-key"
    shift
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  -*)
    die "missing version (first argument); run scripts/release.sh --help"
    ;;
  *)
    VERSION="$1"
    shift
    ;;
esac

if [ "$MODE" = "init-key" ]; then
  [ $# -eq 0 ] || die "--init-key takes no other arguments"
  init_key
  exit 0
fi

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --force) FORCE=1; shift ;;
    --notes-file)
      [ $# -ge 2 ] || die "--notes-file needs a path"
      NOTES_FILE="$2"
      shift 2
      ;;
    --notes-file=*)
      NOTES_FILE="${1#--notes-file=}"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
  || die "version must be MAJOR.MINOR.PATCH (for example 1.2.3)"
TAG="v$VERSION"

if [ -n "$NOTES_FILE" ]; then
  case "$NOTES_FILE" in
    /*) ;;
    *) NOTES_FILE="$INVOKE_DIR/$NOTES_FILE" ;;
  esac
  [ -f "$NOTES_FILE" ] || die "notes file not found: $NOTES_FILE"
fi

if [ "$(uname -s)" != "Darwin" ]; then
  die "release builds require macOS"
fi

for tool in git xcodegen xcodebuild swift gh codesign ditto shasum unzip lipo; do
  command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done

gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run gh auth login"

[ -f "$KEY_FILE" ] || die "release key not found at $KEY_FILE (run scripts/release.sh --init-key)"
[ "$(stat -f '%Lp' "$KEY_FILE")" = "600" ] || die "release key $KEY_FILE must be chmod 600"

PRIV_B64="$(tr -d '[:space:]' < "$KEY_FILE")"
DERIVED_PUB="$(swift_priv_pub "$PRIV_B64")" || die "release key is not a valid Ed25519 private key"
EMBEDDED_PUB="$(sed -n 's/.*static let productionPublicKey = "\([^"]*\)".*/\1/p' "$UPDATER_SOURCE" | head -1)"
[ -n "$EMBEDDED_PUB" ] || die "could not read productionPublicKey from $UPDATER_SOURCE"
[ "$DERIVED_PUB" = "$EMBEDDED_PUB" ] \
  || die "release key public half ($DERIVED_PUB) does not match AppUpdater.productionPublicKey ($EMBEDDED_PUB)"

[ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || die "release must run on branch $BRANCH"
[ -z "$(git status --porcelain)" ] || die "working tree is not clean; commit or stash changes first"

ORIGIN_URL="$(git remote get-url origin)"
printf '%s' "$ORIGIN_URL" | grep -Eq "github\.com[:/]$OWNER/$REPO(\.git)?$" \
  || die "origin does not point to $OWNER/$REPO ($ORIGIN_URL)"

git fetch origin "$BRANCH" --quiet
[ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/$BRANCH")" ] \
  || die "local $BRANCH must match origin/$BRANCH before releasing"

LOCAL_TAG=0
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  LOCAL_TAG=1
fi
REMOTE_TAG="$(git ls-remote --tags origin "refs/tags/$TAG" | tr -d '\n')"
RELEASE_EXISTS=0
if gh release view "$TAG" --repo "$OWNER/$REPO" >/dev/null 2>&1; then
  RELEASE_EXISTS=1
fi

if [ "$FORCE" != 1 ]; then
  [ "$LOCAL_TAG" = 0 ] || die "tag $TAG already exists locally (use --force to replace)"
  [ -z "$REMOTE_TAG" ] || die "tag $TAG already exists on origin (use --force to replace)"
  [ "$RELEASE_EXISTS" = 0 ] || die "release $TAG already exists (use --force to replace)"
fi

CURRENT_VERSION="$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*//p' "$PROJECT_YML" | head -1 | tr -d '\"')"
CURRENT_BUILD="$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*//p' "$PROJECT_YML" | head -1 | tr -d '\"')"
[ -n "$CURRENT_VERSION" ] && [ -n "$CURRENT_BUILD" ] \
  || die "could not read MARKETING_VERSION/CURRENT_PROJECT_VERSION from $PROJECT_YML"
printf '%s' "$CURRENT_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
  || die "MARKETING_VERSION in project.yml is not MAJOR.MINOR.PATCH"
printf '%s' "$CURRENT_BUILD" | grep -Eq '^[0-9]+$' \
  || die "CURRENT_PROJECT_VERSION in project.yml is not a number"

STAGE="$ROOT/.build/release/$TAG"
VERSION_MUTATED=0

cleanup() {
  if [ "$DRY_RUN" = 1 ] && [ "$VERSION_MUTATED" = 1 ]; then
    git checkout -- project.yml Mixper.xcodeproj 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [ "$VERSION" != "$CURRENT_VERSION" ]; then
  semver_gt "$VERSION" "$CURRENT_VERSION" \
    || die "version $VERSION must be greater than current MARKETING_VERSION $CURRENT_VERSION"
  NEXT_BUILD=$((CURRENT_BUILD + 1))
  note "Updating project.yml: $CURRENT_VERSION (build $CURRENT_BUILD) -> $VERSION (build $NEXT_BUILD)"
  sed -i '' -E "s/^([[:space:]]*MARKETING_VERSION:[[:space:]]*).*/\1$VERSION/" "$PROJECT_YML"
  sed -i '' -E "s/^([[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*).*/\1$NEXT_BUILD/" "$PROJECT_YML"
  VERSION_MUTATED=1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE" "$CACHE_DIR"

note "Generating Xcode project"
if ! xcodegen generate > "$STAGE/xcodegen.log" 2>&1; then
  cat "$STAGE/xcodegen.log" >&2
  die "xcodegen generate failed"
fi

if [ "$VERSION_MUTATED" = 1 ]; then
  if [ "$DRY_RUN" = 1 ]; then
    note "Dry run: project version changes will be reverted"
  else
    git add project.yml Mixper.xcodeproj
    git commit -m "chore: release $TAG" >/dev/null
    git push origin "$BRANCH"
    [ -z "$(git status --porcelain)" ] || die "working tree is not clean after release commit"
    note "Committed and pushed version bump ($TAG)"
  fi
else
  if [ -n "$(git status --porcelain -- project.yml Mixper.xcodeproj)" ]; then
    die "xcodegen generate changed project files; commit them before releasing"
  fi
fi

if [ "$SKIP_TESTS" = 0 ]; then
  note "Running test suite"
  if ! xcodebuild test \
    -project Mixper.xcodeproj \
    -scheme Mixper \
    -destination 'platform=macOS' \
    -derivedDataPath "$CACHE_DIR" \
    > "$STAGE/tests.log" 2>&1; then
    tail -80 "$STAGE/tests.log" >&2
    die "tests failed (see $STAGE/tests.log)"
  fi
else
  note "Skipping tests (--skip-tests)"
fi

note "Building Release (universal arm64 + x86_64)"
if ! xcodebuild build \
  -project Mixper.xcodeproj \
  -scheme Mixper \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$CACHE_DIR" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  > "$STAGE/build.log" 2>&1; then
  tail -80 "$STAGE/build.log" >&2
  die "xcodebuild failed (see $STAGE/build.log)"
fi

BUILT_APP="$CACHE_DIR/Build/Products/Release/Mixper.app"
[ -d "$BUILT_APP" ] || die "built app not found at $BUILT_APP"

APP="$STAGE/Mixper.app"
ditto "$BUILT_APP" "$APP"

note "Ad-hoc signing app bundle"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

ARCHS_FOUND="$(lipo -archs "$APP/Contents/MacOS/Mixper")"
printf '%s' "$ARCHS_FOUND" | grep -qw arm64 || die "missing arm64 slice: $ARCHS_FOUND"
printf '%s' "$ARCHS_FOUND" | grep -qw x86_64 || die "missing x86_64 slice: $ARCHS_FOUND"

ZIP="$STAGE/Mixper-$VERSION.zip"
note "Packaging zip"
( cd "$STAGE" && ditto -c -k --keepParent "Mixper.app" "Mixper-$VERSION.zip" )
unzip -tq "$ZIP" >/dev/null || die "zip integrity check failed"
TOP_ENTRIES="$(unzip -Z1 "$ZIP" | cut -d/ -f1 | sort -u)"
[ "$TOP_ENTRIES" = "Mixper.app" ] || die "unexpected zip root entries: $TOP_ENTRIES"

SHA256="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
SIGNATURE_B64="$(swift_sign "$PRIV_B64" "$ZIP")"
[ -n "$SIGNATURE_B64" ] || die "failed to sign zip bytes"
swift_verify "$EMBEDDED_PUB" "$ZIP" "$SIGNATURE_B64" \
  || die "signature does not verify against embedded productionPublicKey"

APPCAST="$STAGE/appcast.json"
cat > "$APPCAST" <<EOF
{
  "version": "$VERSION",
  "zipURL": "https://github.com/$OWNER/$REPO/releases/download/$TAG/Mixper-$VERSION.zip",
  "sha256": "$SHA256",
  "signature": "$SIGNATURE_B64"
}
EOF

( cd "$STAGE" && shasum -a 256 "Mixper-$VERSION.zip" "appcast.json" > SHA256SUMS )

if [ "$DRY_RUN" = 1 ]; then
  note "Dry run complete: no tag, push, or release was created"
  printf 'Version: %s\nSHA-256: %s\nArtifacts: %s\n' "$VERSION" "$SHA256" "$STAGE"
  exit 0
fi

NOTES_MD="$STAGE/release-notes.md"
{
  cat <<EOF
## Install (first launch on a new Mac)

1. Download \`Mixper-$VERSION.zip\`, unzip it, and move \`Mixper.app\` to \`/Applications\`.
2. Try to open Mixper once. macOS will report that it cannot verify the app.
3. Open System Settings → Privacy & Security, click **Open Anyway**, authenticate, then click **Open**.

That step is needed once per Mac. Use **Mixper → Check for Updates…** to check for a newer release, and **Roll Back to Previous Version…** to restore the previous app if needed.

EOF
  if [ -n "$NOTES_FILE" ]; then
    cat "$NOTES_FILE"
    printf '\n'
  else
    GENERATED_NOTES="$(gh api -X POST "repos/$OWNER/$REPO/releases/generate-notes" \
      -f tag_name="$TAG" \
      -f target_commitish="$(git rev-parse HEAD)" \
      --jq .body 2>/dev/null || true)"
    if [ -n "$GENERATED_NOTES" ]; then
      printf '%s\n' "$GENERATED_NOTES"
    else
      printf 'Mixper %s\n' "$VERSION"
    fi
  fi
} > "$NOTES_MD"

note "Tagging $TAG"
if [ "$LOCAL_TAG" = 1 ] || [ -n "$REMOTE_TAG" ]; then
  git tag -f -a "$TAG" -m "Mixper $VERSION"
  git push --force origin "refs/tags/$TAG"
else
  git tag -a "$TAG" -m "Mixper $VERSION"
  git push origin "refs/tags/$TAG"
fi

RELEASE_TITLE="Mixper $VERSION"
note "Publishing GitHub release $TAG"
if [ "$RELEASE_EXISTS" = 1 ]; then
  gh release edit "$TAG" --repo "$OWNER/$REPO" --title "$RELEASE_TITLE" --notes-file "$NOTES_MD" --latest
  gh release upload "$TAG" --repo "$OWNER/$REPO" \
    "$ZIP" "$APPCAST" "$STAGE/SHA256SUMS" --clobber
else
  gh release create "$TAG" --repo "$OWNER/$REPO" --verify-tag \
    --title "$RELEASE_TITLE" --notes-file "$NOTES_MD" --latest \
    "$ZIP" "$APPCAST" "$STAGE/SHA256SUMS"
fi

note "Verifying uploaded assets"
EXPECTED_ZIP_SIZE="$(stat -f '%z' "$ZIP")"
EXPECTED_APPCAST_SIZE="$(stat -f '%z' "$APPCAST")"
EXPECTED_SUMS_SIZE="$(stat -f '%z' "$STAGE/SHA256SUMS")"
ASSETS_JSON="$(gh release view "$TAG" --repo "$OWNER/$REPO" --json assets \
  --jq '.assets[] | "\(.name) \(.size)"')"
printf '%s\n' "$ASSETS_JSON" | grep -Fx "Mixper-$VERSION.zip $EXPECTED_ZIP_SIZE" >/dev/null \
  || die "uploaded zip missing or size mismatch"
printf '%s\n' "$ASSETS_JSON" | grep -Fx "appcast.json $EXPECTED_APPCAST_SIZE" >/dev/null \
  || die "uploaded appcast.json missing or size mismatch"
printf '%s\n' "$ASSETS_JSON" | grep -Fx "SHA256SUMS $EXPECTED_SUMS_SIZE" >/dev/null \
  || die "uploaded SHA256SUMS missing or size mismatch"

note "Published https://github.com/$OWNER/$REPO/releases/tag/$TAG"
printf 'SHA-256: %s\n' "$SHA256"
