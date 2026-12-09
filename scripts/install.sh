#!/bin/zsh
set -euo pipefail

# Builds Kōbō in Release, installs it in /Applications and opens it.
# Signs with Island's local certificate when it is there, so macOS keeps Kōbō's
# permissions (notifications, login item) from one install to the next.
cd "$(dirname "$0")/.."
identity="-"
if security find-certificate -c "Island Local Signing" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
    identity="Island Local Signing"
fi
xcodegen generate --quiet
xcodebuild -project Kobo.xcodeproj -scheme Kobo -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath build -quiet CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" build
osascript -e 'tell application id "com.tguillain.kobo" to quit' 2>/dev/null || true
while pgrep -x Kobo >/dev/null; do sleep 0.2; done
ditto build/Build/Products/Release/Kobo.app /Applications/Kobo.app
# kobo:// links (Island, notifications) go to the installed copy, not to a development build.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$lsregister" -u build/Build/Products/Debug/Kobo.app 2>/dev/null || true
"$lsregister" -f /Applications/Kobo.app
defaults write com.tguillain.kobo installedCommit "$(git rev-parse HEAD)"
open /Applications/Kobo.app
echo "Kōbō est installé dans /Applications et lancé (signature : $identity)."
