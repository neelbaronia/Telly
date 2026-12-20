# Telly App Store listing

The proposed App Store name and SKU need availability checks in your Apple account. The project targets iPhone, version 1.0. The Home Screen name is Telly.

1. On your signed-in Mac run the guide in `release/mac/README.md`. It displays the actual bundle identifier for your build. In [App Store Connect](https://appstoreconnect.apple.com/apps), create an iOS record for that bundle identifier. Suggested SKU is TELLY-IOS-001. Select English (U.S.) and the Utilities category.
2. Upload the build with the guide. Wait for processing, check Apple's validation messages and select the build under the iOS version.
3. Use the individual text files under `en-US` for the product page and App Review notes. Provide real review contact details privately to Apple. Use the current copyright holder and year. Decide on price, regions and release timing.
4. Add the iPhone screenshots. Include a screenshot of the main remote. Keep simulated TV controls labeled as demo. Confirm screens match the submitted build.
5. Publish the support and privacy pages in `docs/` at accessible HTTPS URLs with your working support contact. Enter both URLs in the listing.
6. Complete App Privacy, age rating, export compliance, content rights and applicable business or regional declarations for your account. For this version, the developer receives no in-app data. The app has no trackers, analytics or third-party advertising. Confirm this disclosure matches the distributed version and any services you add.
7. Test each adapter on physical hardware and narrow the listing to confirmed support before submission. Check first pairing, rejection, saved credentials after relaunch, held volume keys, inputs, standby behavior and Forget this TV. For hardware review Apple may request a video of the app controlling an actual TV.
8. Choose Add for Review and then Submit to App Review. Check for questions in App Store Connect. Release after approval if using a manual release.

[Apple’s guide to creating an app](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/) · [Uploads](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) · [Submitting for review](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app-for-review/)


## Release gates

- The Apple TV client uses the independent [SwiftATV package](https://github.com/jakejarvis/swift-atv). It includes its own pairing implementation. Review [Apple’s encryption questionnaire](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) for the exact binary before TestFlight or App Review. No export exemption has been assumed.
- Confirm the right to use each third-party service and any required documentation under [Apple’s review guidelines](https://developer.apple.com/app-store/review/guidelines/). Keep manufacturer branding out of the app icon and name.
- Validate each model on the [compatibility list](../../README.md), including network denial, declined pairing, relaunch, switching and forgetting. The README images are interface previews. Capture current iPhone screenshots for the store.
- After internal testing, invite owners of the remaining TV models through [TestFlight](https://developer.apple.com/testflight/). Recheck release notes and privacy answers immediately before submission.
