#!/usr/bin/env bash
# Build the Flatpak repository (unkai-mail#604):
#
#   <out>/repo/                  ostree repository (commit + summary signed)
#   <out>/unkai-mail.flatpakref  one-click install: adds the remote + key
#   <out>/unkai-mail.flatpakrepo the remote on its own
#
# Imports the .flatpak bundle attached to the newest release that has
# one.  Importing keeps the commit id from the release build, so the
# daily rebuild never looks like an update to users.  Only one version
# is served: a Flatpak branch has a single head.
#
# Without any bundle nothing is written to <out> and the script exits 0;
# callers check for <out>/repo.
#
# Needs flatpak, ostree, gnupg2 and curl (Fedora container in CI).
#
#   TAGS='["v0.7.0"]' PACKAGING_GPG_PRIVATE_KEY=... unkai/scripts/build-flatpak.sh out/unkai/flatpak
set -euo pipefail

out="$(realpath -m "${1:?usage: build-flatpak.sh <out-dir>}")"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source_repo="${SOURCE_REPO:-firn-labs/unkai-mail}"
base_url="https://firn-labs.github.io/packages/unkai/flatpak"
app_id="io.github.firn_labs.unkai_mail"

export GNUPGHOME="${GNUPGHOME:-$(getent passwd "$(id -u)" | cut -d: -f6)/.gnupg}"
fpr="$(bash "$here/../../scripts/gpg-import.sh")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

found=""
for tag in $(echo "$TAGS" | tr -d '[]"' | tr ',' ' '); do
  [ -n "$tag" ] || continue
  asset="Unkai-Mail_${tag#v}_x86_64.flatpak"
  # BUNDLE_DIR: use local bundles instead of downloading (dry runs).
  if [ -n "${BUNDLE_DIR:-}" ]; then
    [ -f "$BUNDLE_DIR/$asset" ] && cp "$BUNDLE_DIR/$asset" "$tmp/app.flatpak" && found="$tag" && break
    continue
  fi
  # Only a 404 means "this release has no bundle"; anything else must
  # fail the build, or a network blip would unpublish the repository.
  status="$(curl -sSL --retry 3 -o "$tmp/app.flatpak" -w '%{http_code}' \
    "https://github.com/${source_repo}/releases/download/${tag}/${asset}")"
  case "$status" in
    200) found="$tag"; break ;;
    404) echo "$tag has no $asset" ;;
    *) echo "fetching $asset failed: HTTP $status" >&2; exit 1 ;;
  esac
done

if [ -z "$found" ]; then
  echo "::warning::no release in $TAGS has a Flatpak bundle — skipping the Flatpak repository"
  exit 0
fi
echo "importing $found"

mkdir -p "$out"
ostree init --repo="$out/repo" --mode=archive-z2
flatpak build-import-bundle --no-update-summary \
  --gpg-sign="$fpr" --gpg-homedir="$GNUPGHOME" "$out/repo" "$tmp/app.flatpak"
flatpak build-update-repo --title="Unkai Mail (Firn Labs)" --default-branch=stable \
  --gpg-sign="$fpr" --gpg-homedir="$GNUPGHOME" "$out/repo"
# The signature must verify with the public key users get.  ostree only
# checks against a remote's keyring, so attach one for the moment.
gpg --batch --export "$fpr" > "$tmp/pub.gpg"
ostree --repo="$out/repo" remote add --gpg-import="$tmp/pub.gpg" verify "$base_url/repo/"
ostree --repo="$out/repo" show --gpg-verify-remote=verify "app/$app_id/x86_64/stable" | grep 'Good signature'
ostree --repo="$out/repo" remote delete verify

key="$(gpg --batch --export "$fpr" | base64 -w0)"
cat > "$out/unkai-mail.flatpakref" <<EOF
[Flatpak Ref]
Name=$app_id
Branch=stable
Title=Unkai Mail
IsRuntime=false
Url=$base_url/repo/
SuggestRemoteName=firn-labs-unkai
Homepage=https://github.com/firn-labs/unkai-mail
RuntimeRepo=https://dl.flathub.org/repo/flathub.flatpakrepo
GPGKey=$key
EOF
cat > "$out/unkai-mail.flatpakrepo" <<EOF
[Flatpak Repo]
Title=Unkai Mail (Firn Labs)
Url=$base_url/repo/
Homepage=https://github.com/firn-labs/unkai-mail
DefaultBranch=stable
GPGKey=$key
EOF
du -sh "$out"
