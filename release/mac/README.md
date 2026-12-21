# Sign and upload Telly on a Mac

Use an up-to-date Xcode with your Apple account signed in under **Xcode → Settings → Accounts**. Your paid Developer Program team needs automatic signing access and permission to upload builds. Select the full Xcode installation under **Settings → Locations → Command Line Tools**.

## Updates

Use the existing Telly record (Apple ID 6849915763) and its original bundle ID. Set the release version in the Xcode target, use a new build number and follow the direct commands below. Check the [listing and submission instructions](../store/README.md) before review.

## First release of a separate app

From the Telly repository root in Terminal, run one command.

```sh
bash release/mac/release.sh guide
```

1. Enter your [Team ID](https://developer.apple.com/account/). Use a new build number and your unique bundle ID. Xcode can register the App ID while signing. If needed, register the same explicit bundle ID under [Identifiers](https://developer.apple.com/account/resources/identifiers/list) and rerun. If another team owns the ID, choose your own unique one.
2. After local validation, keep Terminal open. In [App Store Connect](https://appstoreconnect.apple.com/apps), choose **+ → New App** and use the exact bundle ID shown in Terminal. Use a unique name and SKU for your app. If a record already exists for that ID, use it.
3. Type **UPLOAD** in Terminal to send the same archive, or press Return to skip. The guide uses your signed-in Xcode account. Keep passwords and signing keys private.

## Direct commands

Replace the example values. Omit the last argument to use the project bundle ID. Each invocation creates a fresh archive and verifies the exported IPA’s signature, team, bundle ID, build and interface. Use a higher build number after each upload.

```sh
bash release/mac/release.sh validate ABCDE12345 2 com.example.telly
bash release/mac/release.sh upload ABCDE12345 2 com.example.telly
```

Files stay under `~/Library/Developer/Xcode/Telly/`. The `validate` command only performs local checks after signing. The `upload` command sends the checked archive without a prompt. After Apple processes it, select the build for the matching version, complete the listing and required declarations and submit for App Review. Public downloads require approval and release.
