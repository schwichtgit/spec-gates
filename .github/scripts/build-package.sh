#!/bin/bash
set -euo pipefail

# Build the installable extension package, gates-<version>.zip, into <outdir>.
#
#   build-package.sh <outdir>     # writes <outdir>/gates/ and <outdir>/gates-<version>.zip
#   build-package.sh --probes     # prints the files the package must carry
#
# The spec-kit installer resolves extension.yml at the archive root
# (descending at most one directory), and this repo keeps the manifest in
# extension/, so the source archive does not install and the release
# carries a flat asset:
#   gates-X.Y.Z.zip
#   └── gates/
#       ├── extension.yml
#       ├── commands/  runtime/  ci/  constitution/
#       ├── README.md  LICENSE  CHANGELOG.md  .markdownlint-cli2.jsonc
# The version is read from extension.yml; release.yml checks first that the
# tag, extension.yml and package.json agree. Used by release.yml, by the
# Linux end-to-end check (tests/linux/e2e.sh) and by tests/test-package.sh,
# so the package they test is the one that ships.

# The manifest AND every consumable the commands depend on: the
# constitution corpus was silently missing from the 0.3.0 asset (issue #31),
# leaving the guided session unrunnable on stock installs.
PROBES=(
    gates/extension.yml
    gates/CHANGELOG.md
    gates/constitution/manifest.yml
    gates/runtime/constitution.sh
    gates/runtime/pr-check.sh
    gates/runtime/project.sh
    gates/runtime/install-shellcheck.sh
    gates/runtime/shellcheck.sha256
    gates/runtime/lib/manifest.sh
    gates/runtime/lib/known-releases.sha256
    gates/runtime/lib/message.sh
    gates/runtime/hooks/git/stub.sh
    gates/runtime/hooks/git/pre-commit
    gates/runtime/hooks/git/commit-msg
    gates/runtime/hooks/git/pre-merge-commit
    gates/.markdownlint-cli2.jsonc
)

die() { echo "build-package: $*" >&2; exit 1; }

[[ $# -eq 1 ]] || die "usage: build-package.sh <outdir> | --probes"
if [[ "$1" == "--probes" ]]; then
    printf '%s\n' "${PROBES[@]}"
    exit 0
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$1"
VERSION="$(sed -n 's/^  version: "\(.*\)"$/\1/p' "$ROOT/extension/extension.yml")"
VERSION="${VERSION%%$'\n'*}"
[[ -n "$VERSION" ]] || die "no version in extension/extension.yml"
# A leftover gates/ from an earlier build would be zipped along.
[[ ! -e "$OUT/gates" ]] || die "$OUT/gates exists; build into a fresh directory"

mkdir -p "$OUT/gates"
cp -R "$ROOT/extension/extension.yml" "$ROOT/extension/commands" "$ROOT/extension/runtime" \
    "$ROOT/extension/ci" "$ROOT/extension/constitution" "$OUT/gates/"
# Dotfile: keeps our vendored markdown out of a consumer's repo-wide lint
# sweep (nearest-config resolution). cp -R above skips it.
cp "$ROOT/extension/.markdownlint-cli2.jsonc" "$OUT/gates/"
cp "$ROOT/README.md" "$ROOT/LICENSE" "$ROOT/CHANGELOG.md" "$OUT/gates/"
(cd "$OUT" && zip -qr "gates-$VERSION.zip" gates)

# The listing is read once: `unzip -l | grep -q` can fail on SIGPIPE under
# pipefail (#117).
LISTING="$(unzip -l "$OUT/gates-$VERSION.zip")"
for probe in "${PROBES[@]}"; do
    grep -qF "$probe" <<<"$LISTING" \
        || die "package sanity check failed: $probe missing from gates-$VERSION.zip"
done
echo "$OUT/gates-$VERSION.zip"
