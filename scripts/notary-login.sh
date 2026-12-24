#!/usr/bin/env bash
# Once per Mac: saves what Apple's notary service needs into this Mac's
# keychain, where package-app.sh finds it by name. Asks for the Apple Account
# and an app-specific password (account.apple.com → Sign-In and Security);
# notarytool takes the password itself, unseen, and checks both with Apple.
# Nothing is written to the repository or printed.
set -euo pipefail

[ -t 0 ] || {
    echo "notary-login: run it yourself in a terminal — it asks for a password" >&2
    exit 1
}

# The team is read from the certificate, so nobody has to look it up.
team=$(security find-identity -v -p codesigning |
    sed -nE 's/.*"Developer ID Application: .*\(([A-Z0-9]{10})\)"$/\1/p' | sort -u)
case "$(grep -c . <<<"$team")" in
1) ;;
0)
    echo "notary-login: no Developer ID Application certificate yet — docs/WORKFLOW.md, Releasing the app" >&2
    exit 1
    ;;
*) read -r -p "Several teams have a certificate here. Team ID to use: " team ;;
esac

read -r -p "Apple Account (email): " account
xcrun notarytool store-credentials agent-usage-notary --apple-id "$account" --team-id "$team"
