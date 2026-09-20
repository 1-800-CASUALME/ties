# Cutting a release

Tag it. `.github/workflows/release.yml` runs on any tag matching `v*`, builds the DMG with
`scripts/build-dmg.sh` and attaches it to a GitHub release.

```sh
# bump MARKETING_VERSION in project.yml first, and commit
git tag v0.3.0 && git push origin v0.3.0
```

Without signing secrets the workflow builds exactly as it always has: ad-hoc signed, not notarized,
so the download needs the first-launch step the README describes. The five secrets below turn that
into a release that opens with a double-click. Signing is skipped unless `DEVELOPER_ID_P12` is set,
and notarization unless all three notary secrets are — a half-configured key is skipped, not a
failed release — so adding the secrets later changes nothing else.

## Secrets

Set these under **Settings → Secrets and variables → Actions**.

| Secret | Where it comes from |
| --- | --- |
| `DEVELOPER_ID_P12` | A **Developer ID Application** certificate from [developer.apple.com](https://developer.apple.com/account/resources/certificates) (needs the $99/yr program). Export it from Keychain Access with its private key as a `.p12`, then `base64 -i cert.p12 \| pbcopy`. |
| `DEVELOPER_ID_P12_PASSWORD` | The password you set when exporting that `.p12`. |
| `NOTARY_KEY_ID` | The Key ID of an App Store Connect API key with the **Developer** role, from [App Store Connect → Users and Access → Integrations](https://appstoreconnect.apple.com/access/integrations/api). |
| `NOTARY_ISSUER_ID` | The Issuer ID shown above the key list on that same page. |
| `NOTARY_KEY_P8` | The contents of the `AuthKey_<KEYID>.p8` file, which App Store Connect lets you download exactly once. |

The workflow imports the certificate into a throwaway keychain, reads the identity name out of
`security find-identity`, and exports it as `SIGNING_IDENTITY` for the build script. Everything is
deleted again when the job ends.

To sign a build on your own Mac, export the same four names by hand:

```sh
export SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export NOTARY_KEY_ID=... NOTARY_ISSUER_ID=... NOTARY_KEY_PATH=~/keys/AuthKey_XXXX.p8
scripts/build-dmg.sh
```

## The Homebrew cask

`packaging/homebrew/ties.rb` is the source of truth. After the release exists, update it and copy it
to the tap:

1. Download the released DMG (or take it from `build/`) and get its checksum — the build script
   prints it as its last line, or run `shasum -a 256 build/Ties.dmg`.
2. In `packaging/homebrew/ties.rb`, set `version` to the new version and `sha256` to that checksum.
3. Copy the file into the tap repository as `Casks/ties.rb` and push:

   ```sh
   cp packaging/homebrew/ties.rb ../homebrew-ties/Casks/ties.rb
   cd ../homebrew-ties && git commit -am "ties 0.3.0" && git push
   ```

The tap is `1-800-CASUALME/homebrew-ties`, which is what makes
`brew install --cask 1-800-CASUALME/ties/ties` work. Commit the updated `ties.rb` here too, so the
two stay in step. A cask for an unsigned app installs fine but is still blocked on first launch, so
the tap is worth publishing only once notarization is on.
