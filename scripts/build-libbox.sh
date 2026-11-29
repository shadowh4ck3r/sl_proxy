#!/usr/bin/env bash
# Builds Frameworks/Libbox.xcframework (sing-box core for iOS) from a pinned release.
# Requires: Go 1.22+, Xcode command line tools.
#   SINGBOX_VERSION  git tag to build (default v1.11.15)
#   GO_TOOLCHAIN     Go release to use, fetched automatically (default go1.23.10)
#   FORCE_REBUILD=1  rebuild even if the framework already exists
#   LIBBOX_PLATFORM  comma-separated sing-box platforms to build (default ios). The Mac Catalyst
#                    build uses `maccatalyst`; `ios,maccatalyst` makes one framework for both.
set -euo pipefail

SINGBOX_VERSION="${SINGBOX_VERSION:-v1.11.15}"
export GOTOOLCHAIN="${GO_TOOLCHAIN:-go1.23.10}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$REPO_ROOT/Frameworks"
OUT="$OUT_DIR/Libbox.xcframework"
LIBBOX_PLATFORM="${LIBBOX_PLATFORM:-ios}"

# True when every requested platform has a slice in the xcframework at $1.
slices_present() {
  local dir="$1" p
  for p in ${LIBBOX_PLATFORM//,/ }; do
    case "$p" in
      ios)         compgen -G "$dir/ios-arm64" >/dev/null ;;
      maccatalyst) compgen -G "$dir/*maccatalyst*" >/dev/null ;;
      macos)       compgen -G "$dir/macos-*" >/dev/null ;;
      *)           true ;;
    esac || return 1
  done
}

if [ -d "$OUT" ] && [ "${FORCE_REBUILD:-0}" != "1" ] && slices_present "$OUT"; then
  echo "Libbox.xcframework already present at $OUT with the $LIBBOX_PLATFORM slice (set FORCE_REBUILD=1 to rebuild)"
  exit 0
fi

command -v go >/dev/null 2>&1 || { echo "Go is required (brew install go)"; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode command line tools are required"; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "Cloning sing-box $SINGBOX_VERSION"
git clone --quiet --depth 1 --branch "$SINGBOX_VERSION" https://github.com/SagerNet/sing-box.git "$WORK_DIR/sing-box"
cd "$WORK_DIR/sing-box"

# sing-box's cmd/internal/build_libbox does not search PATH: it requires $GOPATH/bin/gomobile.
# `go install` writes to $GOBIN (if the runner image sets one) or to the first GOPATH entry, so
# pin both to the same single directory before installing the toolchain.
export GOPATH="${GOPATH:-$(go env GOPATH)}"
export GOPATH="${GOPATH%%:*}"
export GOBIN="$GOPATH/bin"
export PATH="$PATH:$GOBIN"
mkdir -p "$GOBIN"
echo "Using $(go version) (GOTOOLCHAIN=$GOTOOLCHAIN, GOPATH=$GOPATH, GOBIN=$GOBIN)"

echo "Installing gomobile toolchain"
make lib_install
for tool in gomobile gobind; do
  if [ ! -x "$GOBIN/$tool" ]; then
    echo "error: $tool was not installed to $GOBIN, which is where build_libbox looks for it"
    echo "--- go env"
    go env GOPATH GOBIN GOROOT GOTOOLCHAIN
    echo "--- $GOBIN"
    ls -la "$GOBIN" || true
    echo "--- PATH lookup"
    command -v "$tool" || echo "$tool not on PATH either"
    exit 1
  fi
done
echo "gomobile toolchain ready in $GOBIN"

# Mac Catalyst: gomobile defaults to iOS 13.0, and clang rejects `-target ...-apple-ios13.0-macabi`
# ("invalid version number"): macabi starts at iOS 13.1. build_libbox calls $GOBIN/gomobile
# directly, so wrap it and force a valid -iosversion on `bind` (16.0 = macOS 13, the app's floor).
case ",$LIBBOX_PLATFORM," in
  *,maccatalyst,*)
    GOMOBILE_IOSVERSION="${GOMOBILE_IOSVERSION:-16.0}"
    if [ ! -x "$GOBIN/gomobile.real" ]; then mv "$GOBIN/gomobile" "$GOBIN/gomobile.real"; fi
    cat > "$GOBIN/gomobile" <<WRAP
#!/usr/bin/env bash
real="\$(dirname "\$0")/gomobile.real"
args=()
for a in "\$@"; do
  case "\$a" in -iosversion=*|--iosversion=*) ;; *) args+=("\$a") ;; esac
done
if [ "\${args[0]:-}" = "bind" ]; then
  exec "\$real" bind -iosversion=$GOMOBILE_IOSVERSION "\${args[@]:1}"
fi
exec "\$real" "\${args[@]}"
WRAP
    chmod +x "$GOBIN/gomobile"
    echo "gomobile wrapped: bind runs with -iosversion=$GOMOBILE_IOSVERSION"
    ;;
esac

echo "Building Libbox for platform(s): $LIBBOX_PLATFORM"
# Newer releases use `-target apple -platform <list>`; older ones only know `-target ios`.
if ! go run ./cmd/internal/build_libbox -target apple -platform "$LIBBOX_PLATFORM"; then
  if [ "$LIBBOX_PLATFORM" = "ios" ]; then
    echo "Falling back to legacy build flags"
    go run ./cmd/internal/build_libbox -target ios
  else
    echo "error: the Libbox build for -platform $LIBBOX_PLATFORM failed (the first compiler error is above the package list)."
    echo "       If the message mentions an unknown platform, set LIBBOX_PLATFORM to a value sing-box lists."
    exit 1
  fi
fi

[ -d Libbox.xcframework ] || { echo "Libbox.xcframework was not produced"; exit 1; }

echo "Slices in the built xcframework:"
ls -1 Libbox.xcframework | sed 's/^/  /'
slices_present Libbox.xcframework || {
  echo "error: the framework lacks a slice for $LIBBOX_PLATFORM (list above)."
  echo "       If the slice name differs from the one project.yml expects, update FRAMEWORK_SEARCH_PATHS there."
  exit 1
}

mkdir -p "$OUT_DIR"
rm -rf "$OUT"
mv Libbox.xcframework "$OUT"
echo "Libbox.xcframework ready at $OUT"
