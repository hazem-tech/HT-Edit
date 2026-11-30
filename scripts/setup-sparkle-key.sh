#!/bin/zsh
# Sets up the key HT Edit's updates are signed with. Run it once on your Mac:
#
#   zsh scripts/setup-sparkle-key.sh
#
# (or, without a clone of the repository:
#   curl -fsSL https://raw.githubusercontent.com/hazem-tech/HT-Edit/main/scripts/setup-sparkle-key.sh | zsh
#  with the branch name in place of main until it's merged)
#
# What it does:
# 1. Downloads Sparkle's own key tool (generate_keys) from Sparkle's latest release.
# 2. Makes an EdDSA key pair, kept in your login Keychain under the account
#    "ht-edit" (if one is already there, it's reused: run it again any time).
# 3. Saves the private key as the repository secret SPARKLE_PRIVATE_KEY, with
#    the GitHub CLI if you have it, otherwise through the clipboard and the
#    GitHub settings page. The private key never goes anywhere else.
# 4. Prints the public key. If the app doesn't have it yet, put it in
#    SUPublicEDKey in Config/HT-Edit-Info.plist (it isn't secret: paste it to
#    Claude or commit it yourself).
#
# Keep the Keychain item: every future update has to be signed with this key.

set -euo pipefail
repo="hazem-tech/HT-Edit"
account="ht-edit"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "== Downloading Sparkle's key tool =="
latest="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/sparkle-project/Sparkle/releases/latest)"
version="${latest##*/}"
curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" | tar -xJ -C "$work"
tool="$work/bin/generate_keys"
[[ -x "$tool" ]] || { echo "✗ generate_keys not found in Sparkle $version"; exit 1; }
echo "✓ Sparkle $version"

echo "\n== Key pair (Keychain account \"$account\") =="
if public="$("$tool" --account "$account" -p 2>/dev/null)" && [[ -n "$public" ]]; then
  echo "✓ Using the key already in your Keychain"
else
  "$tool" --account "$account" >/dev/null
  public="$("$tool" --account "$account" -p)"
  echo "✓ Made a new key and saved it in your Keychain"
fi
public="$(print -r -- "$public" | tail -1 | tr -d '[:space:]')"

"$tool" --account "$account" -x "$work/private" >/dev/null
echo "\n== Repository secret SPARKLE_PRIVATE_KEY =="
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  gh secret set SPARKLE_PRIVATE_KEY --repo "$repo" < "$work/private"
  echo "✓ Saved with the GitHub CLI"
else
  pbcopy < "$work/private"
  open "https://github.com/$repo/settings/secrets/actions/new"
  echo "The private key is on your clipboard, and GitHub's \"New secret\" page is opening."
  echo "Name it SPARKLE_PRIVATE_KEY, paste the key as its value and click \"Add secret\"."
  # From the terminal: when this script is piped into zsh, stdin is the script.
  read -r "?Press Return once it's saved… " < /dev/tty
  pbcopy < /dev/null
  echo "✓ Clipboard cleared"
fi
rm -f "$work/private"

echo "\n== Public key (not secret) =="
echo "$public"
current="$(curl -fsSL "https://raw.githubusercontent.com/$repo/main/Config/HT-Edit-Info.plist" 2>/dev/null \
  | plutil -extract SUPublicEDKey raw -o - - 2>/dev/null || true)"
if [[ "$current" == "$public" ]]; then
  echo "✓ The app already has this public key. Updates are ready: the next release is signed."
else
  echo "! The app has a different public key${current:+ ($current)}."
  echo "  Send the public key above to Claude, or set it as SUPublicEDKey in Config/HT-Edit-Info.plist."
fi
