# Telly

A free smart TV remote for iPhone. Swipe through menus, tap to select and control playback over your home Wi-Fi. No ads, subscriptions or account required.

**[Download on the App Store](https://apps.apple.com/app/id6849915763)** · [Check compatibility](#which-tvs-work) · [Setup and troubleshooting](https://neelbaronia.github.io/Telly/#pair) · [Report a compatibility issue](https://github.com/neelbaronia/Telly/issues)

<p>
  <img src="docs/remote.png" width="29%" alt="Telly remote with navigation, volume, channels and playback">
  <img src="docs/setup.png" width="29%" alt="Nearby discovery and TV system selection">
  <img src="docs/apple.png" width="29%" alt="Apple TV layout with Control Center, simulated connection">
</p>

Requires iOS 16 or later. The previews above use simulated connections. To explore the controls without pairing, tap the information button and choose **Try without a TV**.

## Which TVs work?

Check the operating system on the TV. Two sets with the same brand can require different remotes.

| Choose in Telly | Compatible devices | How to connect |
| --- | --- | --- |
| Google TV | [Google TV and Android TV](https://www.home-assistant.io/integrations/androidtv_remote/) with Android TV Remote Service v2, including compatible Sony BRAVIA, TCL, Hisense, Philips and other models | Enter the six characters on the TV. |
| Apple TV | Apple TV boxes advertising Companion Link, via [SwiftATV](https://github.com/jakejarvis/swift-atv/tree/0.4.0) | Find the box, then enter the four digits it displays. An AirPlay receiver alone is insufficient. |
| Samsung | [Tizen TVs](https://www.home-assistant.io/integrations/samsungtv/) with encrypted local remote access on 8002 | Select Allow on the TV. |
| LG | [webOS TVs](https://www.home-assistant.io/integrations/webostv/) with secure second-screen control on 3001 | Enable LG Connect Apps where available and accept the prompt. |
| VIZIO | [SmartCast](https://www.home-assistant.io/integrations/vizio/) with the local API on 7345 or 9000 | Enter the four-digit PIN. |
| Other TVs → Sony | BRAVIA with Sony IP control enabled | Choose a Sony PIN or the TV’s pre-shared key. Try Google TV first on Android models. |
| Other TVs → Philips | Older [jointSPACE v1](https://jointspace.sourceforge.net/projectdata/documentation/jasonApi/1/doc/API.html) sets | Enable jointSPACE and enter the TV’s IP address. |
| Other TVs → Panasonic | Older [VIERA](https://av.jpn.support.panasonic.com/support/global/cs/tv/vremote2/ios/) sets with TV Remote enabled and no PIN requirement | Enable TV Remote under Network and enter its IP address. |

**Hardware verified** on one Sony BRAVIA using Google TV, including saved pairing after an update and the Input and Back commands. Other paths need device testing. Some TVs require their original remote to approve the first connection. Input, channel, volume and standby support depend on the TV, receiver and active app. LG power sends standby only.

Roku OS, Fire TV, Hisense VIDAA, Philips Titan OS and protected legacy protocols are currently unsupported. [Roku restricts ECP commands from third-party mobile apps](https://developer.roku.com/dev/docs/external-control-api). [Amazon Matter Casting](https://www.developer.amazon.com/docs/fire-tv/overview-of-matter-casting) targets participating content apps. Telly does not ask users to enable developer debugging on their television.

## Pair your TV

1. Connect your iPhone and TV to the same trusted home network.
2. Tap **Connect your TV → Find nearby TVs** in Telly and allow Local Network access. If discovery misses a TV, choose the system and enter its private IPv4 address.
3. Follow the pairing prompt. Tap the TV bar to switch saved devices, check the connection or forget the active TV. Pair again if the TV’s address changes.

## Use the remote

- Swipe anywhere on the touchpad to move one step. Tap the middle to select, tap an edge arrow for precision, or hold an arrow to repeat.
- Hold either end of the volume and channel rockers to repeat. Tap **More** for the number pad on supported TVs.
- The yellow button toggles playback on Google TV, Apple TV and Philips jointSPACE. Other remotes use separate Play and Pause halves.

## Privacy

The bundled interface talks to native Swift adapters. Bonjour discovery runs on request. Pairings and the local Google TV identity use this device’s Keychain. Telly remembers one profile per local IP address. Use trusted networks, particularly with the legacy Sony, Philips and Panasonic HTTP controls. Avoid reusing a Sony TV key anywhere else. See the [privacy policy](https://neelbaronia.github.io/Telly/privacy.html).

## Install

[Get Telly on the App Store](https://apps.apple.com/app/id6849915763) for iPhone running iOS 16 or later.

### Build from source

1. [Download the source ZIP](https://github.com/neelbaronia/Telly/archive/refs/heads/main.zip) or clone this repository. Open **ios/Telly.xcodeproj** in Xcode with Swift 6.3 or later. Let Swift Package Manager resolve the pinned dependencies.
2. Choose a unique app identifier and your development team. You can set them in the target’s **Signing & Capabilities** or create a private **ios/Local.xcconfig** as shown below.
3. Connect your iPhone running iOS 16 or later, select it in Xcode and press Run. Follow iOS prompts for device trust and Developer Mode if needed.
4. Follow the [pairing steps](#pair-your-tv).

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.example.your-unique-telly
```

## Development

- Run `Tests/run.sh` on macOS for native mock tests, address validation, discovery, saved-device migration and Google TV framing.
- Run `npm install --no-save --no-package-lock playwright-core` followed by `node Tests/interface.cjs` with Google Chrome installed for the offline interface tests.
- Build without a signing identity using `xcodebuild -project ios/Telly.xcodeproj -scheme Telly -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`.
- See the [protocol references](PROTOCOLS.md), [third-party notices](ios/Remote/ThirdPartyNotices.txt) and [release checklist](release/store/README.md).

When reporting a problem, share the model, TV software version and step that failed. Omit IP addresses, device IDs, PINs, keys and tokens. Telly is independent of the manufacturers named here.
