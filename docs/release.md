# Releasing Ties

## Where things stand

No Ties release so far is signed with a Developer ID or notarized. Every DMG on the releases page
is signed ad-hoc, so macOS blocks it after a download until the quarantine flag is cleared by hand
(README › Install). The one way to get a copy that opens with a plain double-click today is to
build it on the Mac that will run it: `scripts/install.sh`, or `make install` from a checkout.

The pipeline for a notarized release is written and waiting for a certificate. Nothing below has
run end to end yet, because the certificate does not exist yet.

## What a notarized release needs

### Buy or check

1. **Apple Developer Program membership**, $99 a year, at
   [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/). Enrol as
   an individual (your own name on the certificate) or as an organisation (the company name,
   which needs a D-U-N-S number and takes longer).

   Already have an **Apple Development** certificate on this Mac? That alone doesn't mean you
   are enrolled: Xcode makes one for any Apple ID, under a free "Personal Team". Look at
   [developer.apple.com/account](https://developer.apple.com/account): if Membership says *Apple
   Developer Program* you are enrolled and can skip straight to step 2.

Nothing else costs money. Notarization is included in the membership.

### Set up once

2. **A Developer ID Application certificate.** Only the account holder can create one. Easiest
   way: Xcode › Settings › Accounts › your team › Manage Certificates… › **+** › *Developer ID
   Application*. Xcode makes the private key in your login keychain. Then check:

   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

   Back up the certificate with its private key (Keychain Access › right-click it › Export, as
   `.p12`). Losing the key means making a new certificate, not the end of the world, but Full
   Disk Access grants are tied to the signature, so users would re-grant once.

3. **Notary credentials.** Pick one:

   - *On your Mac:* an app-specific password from [account.apple.com](https://account.apple.com)
     › Sign-In and Security › App-Specific Passwords, stored in the keychain once:

     ```sh
     xcrun notarytool store-credentials ties-notary \
       --apple-id you@example.com --team-id TEAMID
     # it asks for the app-specific password
     ```

   - *For CI:* an App Store Connect API key with the **Developer** role, from
     [App Store Connect › Users and Access › Integrations](https://appstoreconnect.apple.com/access/integrations/api).
     Note the Key ID and the Issuer ID, and download the `.p8` (you can download it once).

`TEAMID` is the ten characters in brackets at the end of the certificate's name.

## Cutting a release

### From your Mac

```sh
# bump MARKETING_VERSION in project.yml first, and commit
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=ties-notary \
REQUIRE_NOTARIZATION=1 \
scripts/build-dmg.sh
```

The script builds the release app, puts the MCP server inside it, signs both with the hardened
runtime and a secure timestamp, notarizes the app and staples the ticket, packs the DMG, signs
it, notarizes and staples that too, then prints Gatekeeper's own verdict (`spctl --assess`) and
the DMG's SHA-256. It refuses an Apple Development identity, which can't be notarized, and with
`REQUIRE_NOTARIZATION=1` it fails rather than produce a DMG that isn't notarized.

### From GitHub

Tag it. `.github/workflows/release.yml` runs on any tag matching `v*`:

```sh
git tag v0.3.0 && git push origin v0.3.0
```

Set these under **Settings › Secrets and variables › Actions** first:

| Secret | Where it comes from |
| --- | --- |
| `DEVELOPER_ID_P12` | The `.p12` from step 2, as base64: `base64 -i cert.p12 \| pbcopy`. |
| `DEVELOPER_ID_P12_PASSWORD` | The password you gave the `.p12` when exporting it. |
| `NOTARY_KEY_ID` | The API key's Key ID, from step 3. |
| `NOTARY_ISSUER_ID` | The Issuer ID shown above the key list. |
| `NOTARY_KEY_P8` | The whole contents of `AuthKey_<KEYID>.p8`. |

With all five set, the workflow imports the certificate into a throwaway keychain, builds with
`REQUIRE_NOTARIZATION=1`, deletes the signing material, and publishes the DMG without a
first-launch note. With any of them missing it builds ad-hoc exactly as before, and the release
notes carry the `xattr` step, because that build needs it.

## The Homebrew cask

`packaging/homebrew/ties.rb` is the source of truth. It is worth publishing only once releases
are notarized: a cask for a build that isn't installs fine and is then blocked on first launch.
After a notarized release exists:

1. Take the DMG's checksum from the last line of `scripts/build-dmg.sh`, or run
   `shasum -a 256 build/Ties.dmg`.
2. In `packaging/homebrew/ties.rb`, set `version` and `sha256`.
3. Copy it into a tap repository, `1-800-CASUALME/homebrew-ties`, as `Casks/ties.rb`, and push.
   That is what makes `brew install --cask 1-800-CASUALME/ties/ties` work. Commit the updated
   `ties.rb` here too, so the two stay in step.
