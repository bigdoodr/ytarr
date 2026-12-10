# Releasing

1. Bump `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in the Xcode target and update `RELEASE_NOTES.md`.
2. `cd YTArr && swift test`.
3. Xcode: Product > Archive > Distribute App > Direct Distribution (Developer ID, notarize). Export the notarized `YTArr.app`.
4. `ditto -c -k --keepParent YTArr.app YTArr.zip`
5. `xcrun stapler validate YTArr.app` and `spctl -a -vv YTArr.app` (should say "accepted, source=Notarized Developer ID").
6. `git tag v1.0.0 && git push --tags`, then create the GitHub release with `RELEASE_NOTES.md` and attach `YTArr.zip`:
   `gh release create v1.0.0 YTArr.zip --title "YTArr 1.0" --notes-file RELEASE_NOTES.md`

## Automated release (GitHub Actions)
`.github/workflows/release.yml` does steps 3-6 above: it runs the tests, builds, signs with Developer ID, notarizes,
staples, zips, and creates the GitHub release with `RELEASE_NOTES.md`, `YTArr.zip` and the Sparkle `appcast.xml`. It runs:

- **When a labelled pull request is merged into main.** Put `release:patch`, `release:minor` or `release:major` on the PR
  (update `RELEASE_NOTES.md` in the PR). On merge, the version is the next one after the newest `vX.Y.Z` tag, and the tag
  is created on the merge commit. A PR without one of those labels is merged without a release.
  The release notes start with "YTArr <version>" and a "What's new" line from the PR's title, followed by
  `RELEASE_NOTES.md` (its own first `# ` heading is dropped, so keep the version out of it).
- **When you push a tag** like `v1.3.1` (the tag sets the version), as before.

Build numbers (`CFBundleVersion`) are UTC timestamps (`20261209162000`), shared by releases and beta builds, so
Sparkle always sees the newer build as newer.

## Beta builds of pull requests
`.github/workflows/beta.yml` builds every push to a pull request (from this repo, not drafts) the same way and publishes
it as a pre-release named `pr-<number>`, replacing that PR's previous build. It also comments on the PR with the link.
The version shown is the version the PR would release as, plus "beta (PR #n, commit)".

To try one without Xcode: in the YTArr menu, turn on **Get Beta Updates**, then **Check for YTArr Updates...**. With
beta updates on, the app reads `appcast-beta.xml` from the `beta-feed` pre-release, which always lists the newest PR build
or release (whichever came last). When the PR is merged with a release label, the release is newer, so beta Macs move to
it. Turn the toggle off to only get releases; a Mac on a beta build stays on it until the next release.

When a pull request closes, its pre-release and tag are deleted, and if the beta feed still pointed at it, the feed goes
back to the latest release. Don't delete the `beta-feed` pre-release; the workflows recreate it if it's missing.

Each beta build is notarized, so it takes about as long as a release. Pushes to the same PR cancel a build in progress.

One-time setup: repo Settings > Secrets and variables > Actions > New repository secret.

| Secret | What it is |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Your "Developer ID Application" certificate with its private key, exported from Keychain Access as .p12, then `base64 -i cert.p12 \| pbcopy` |
| `DEVELOPER_ID_P12_PASSWORD` | The password you set when exporting the .p12 |
| `NOTARY_KEY_P8_BASE64` | An App Store Connect API key (Users and Access > Integrations > Team Keys, Developer access): `base64 -i AuthKey_XXXX.p8 \| pbcopy` |
| `NOTARY_KEY_ID` | That key's Key ID |
| `NOTARY_ISSUER_ID` | The Issuer ID shown on the same page |

The team ID (`C7ZFPH2CB5`) is set in the workflow. Delete the .p12 and .p8 from your Mac's Downloads afterwards.
Then: `git tag v1.0.0 && git push origin v1.0.0`.

## Sparkle updates (in-app updater)
The app checks `https://github.com/bigdoodr/ytarr/releases/latest/download/appcast.xml`; the release workflow signs `YTArr.zip` and attaches that file.

One-time setup (the private key never leaves your Mac and GitHub):
1. In Xcode: File > Add Package Dependencies > `https://github.com/sparkle-project/Sparkle` > add the **Sparkle** product to the `ytarr` target.
2. Get Sparkle's command-line tools: download the latest `Sparkle-2.x.tar.xz` from https://github.com/sparkle-project/Sparkle/releases and unpack it.
3. `./bin/generate_keys` creates the key in your login Keychain and prints the public key. Paste it into `ytarr-Info.plist` as `SUPublicEDKey` (replacing `REPLACE_WITH_PUBLIC_KEY`).
4. `./bin/generate_keys -x ~/sparkle_private_key` exports the private key. Add its contents as the repo secret `SPARKLE_ED_PRIVATE_KEY`, then delete that file (the key stays in your Keychain; back it up in your password manager, since losing it means users must reinstall by hand).

| Secret | What it is |
| --- | --- |
| `SPARKLE_ED_PRIVATE_KEY` | Contents of the exported Sparkle private key file |

Until the public key is set the "Check for YTArr Updates..." menu item stays disabled. Updates only reach people running a build that includes Sparkle, so the first Sparkle release must be installed by hand.
