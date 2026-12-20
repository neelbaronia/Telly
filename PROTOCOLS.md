# Local remote protocols

Telly offers a single set of buttons and selects an adapter at pairing time. Bonjour names suggest a system. Only the selected TV receives pairing requests. No subnet sweep is performed.

| System | Implementation references |
| --- | --- |
| Google TV | [Polo pairing messages](https://github.com/tronikos/androidtvremote2/blob/main/src/androidtvremote2/polo.proto) and [Remote v2 messages](https://github.com/tronikos/androidtvremote2/blob/main/src/androidtvremote2/remotemessage.proto) over TLS on 6467 and 6466 |
| Apple TV | [SwiftATV 0.4.0](https://github.com/jakejarvis/swift-atv/tree/0.4.0) implements the unofficial Companion protocol. Discovery checks Companion and AirPlay metadata to distinguish TVs from phones and speakers. The Companion port is advertised separately. |
| Samsung | [Samsung WebSocket remote](https://github.com/xchwarze/samsung-tv-ws-api) for the Tizen v2 remote channel. Telly only uses WSS. |
| LG | [Connect SDK registration](https://github.com/ConnectSDK/Connect-SDK-iOS-Core/blob/master/Services/Helpers/WebOSTVServiceSocketClient.m) and [webOS services](https://github.com/ConnectSDK/Connect-SDK-iOS-Core/blob/master/Services/WebOSTVService.m). The secondary pointer socket must match the TV host, secure port and pinned certificate. |
| VIZIO | [SmartCast pairing and controls](https://github.com/exiva/Vizio_SmartCast_API) and [key mappings](https://github.com/raman325/pyvizio/blob/master/pyvizio/const.py) |
| Sony IP control | ScalarWebAPI registration, system information, IRCC and audio commands. HTTP is restricted to the Sony paths in TVBridge.swift. |
| Philips legacy | [jointSPACE system identity](https://jointspace.sourceforge.net/projectdata/documentation/jasonApi/1/doc/API-Method-system-GET.html) and [remote button names](https://jointspace.sourceforge.net/projectdata/documentation/jasonApi/1/doc/API-Method-input-key-POST.html) on port 1925 |
| Panasonic legacy | [VIERA network control](https://github.com/florianholzapfel/panasonic-viera) on 55000. Telly checks the device description and remote service capabilities and declines PIN or encryption-enabled endpoints. |

The Samsung, LG and VIZIO adapters remember the first accepted certificate and verify it on reconnect. A certificate change requires deliberate re-pairing. Confirm prompts on your own TV and use a trusted network. Plain HTTP on the legacy adapters cannot authenticate the server. Device identifiers on those adapters only help detect address reassignment.

Test each additional model with pairing, an incorrect code or declined request, a single navigation action, repeat, reconnect after relaunch and forget. Verify the old device is never commanded after switching. Do not include network captures or credentials in public bug reports.
