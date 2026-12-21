# Telly App Store listing

[Download Telly](https://apps.apple.com/app/id6849915763) · [Product and support page](https://neelbaronia.github.io/Telly/) · [Privacy policy](https://neelbaronia.github.io/Telly/privacy.html)

Telly is a free iPhone utility. All controls are included, with no ads, in-app purchases, subscriptions, accounts, tracking or rating prompts. The Home Screen name is **Telly**.

## Update the existing app

1. In [App Store Connect](https://appstoreconnect.apple.com/apps), open Telly (Apple ID 6849915763). Add the new iOS version to the existing record. Use the release target’s marketing version and the same bundle ID as the previous release.
2. [Validate and upload the signed build](../mac/README.md). After processing, select the matching build and check the encryption declaration against its dependencies and distribution regions.
3. Use `en-US/name.txt` and `en-US/subtitle.txt` in App Information. The remaining files in [en-US](en-US/) supply the version fields. Use `release_notes.txt` for What’s New and `review_notes.txt` for the private App Review notes. Keep all contact details for App Review out of the repository.
4. In Media Manager use the five [large](screenshots/) and [medium](screenshots/medium/) iPhone PNGs in numerical order. Confirm preview order, demo labels and the absence of personal data.
5. Use the product page above for the marketing and support URLs. Verify the privacy link, GitHub Issues and App Store download on the live site. Keep the existing free price, storefronts, privacy disclosures and manual release selection unless the release requires a change.
6. Submit for App Review. With manual release, publish the approved version separately.

## Recreate the screenshots

Use macOS with Chrome and the same Playwright dependency as the interface tests. Supply a folder with original iPhone captures named `01-remote.png`, `02-setup.png` and `03-keypad.png` at 1320 × 2868, with corresponding 1206 × 2622 captures under `medium/`. Use demo mode and omit personal connection information.

```sh
npm install --no-save --no-package-lock --ignore-scripts playwright-core@1.66.1
node release/store/screenshots.cjs /path/to/original-captures /tmp/telly-preview.png
```

The touchpad and TV switcher use the bundled remote interface with simulated native responses. Device names and local addresses in the switcher are fictional. Inspect the preview and both sets of PNGs before uploading.

## Release gates

- The Apple TV client uses the independent [SwiftATV package](https://github.com/jakejarvis/swift-atv). It includes its own pairing implementation. Review [Apple’s encryption questionnaire](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) for the exact binary before TestFlight or App Review. No export exemption has been assumed.
- Confirm the right to use each third-party service and any required documentation under [Apple’s review guidelines](https://developer.apple.com/app-store/review/guidelines/). Keep manufacturer branding out of the app icon and name.
- Validate each model on the [compatibility list](../../README.md), including network denial, declined pairing, relaunch, switching and forgetting. The README images are interface previews. Capture current iPhone screenshots for the store.
- Recheck release notes and privacy answers immediately before submission.
