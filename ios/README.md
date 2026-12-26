# Harbor for iPhone and iPad

A native SwiftUI app (iOS 17.4 or later) with movies, shows, anime, live TV, library, calendar, addons, manga, books and music. The games category is not included.

## Install without a paid developer account

1. Open the newest green run of the **iOS** workflow and download the `Harbor-ipa` artifact. GitHub wraps it in a zip: unzip that to get `Harbor.ipa`, about 13 MB.
2. Install it with [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io), signed in with your Apple ID. An iPhone cannot open the file by itself, because it is not signed until one of these signs it for you.
3. On the phone, trust the certificate under Settings, General, VPN & Device Management, and turn on Developer Mode under Settings, Privacy & Security.

Apple's free certificates last 7 days. Install again over the old app to renew; your data stays.

## Build

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). With Xcode 26.6, run `scripts/prepare-engine.sh` after `xcodegen` and build with `-derivedDataPath build`.

```
cd ios
xcodegen
open Harbor.xcodeproj
```

## Layout

| Folder | Holds |
| --- | --- |
| `Harbor/App` | entry point, colours, picture loading, playback test |
| `Harbor/Core` | addons, sources, library, live TV, manga, books, music; no views |
| `Harbor/Player` | controller and screen around [AetherEngine](https://github.com/superuser404notfound/AetherEngine) |
| `Harbor/Features` | one file per area |
| `scripts` | test clips and the simulator playback test |

## Tests

`HarborTests` covers parsing and the library. `scripts/smoke.sh` plays H.264, HEVC, VP9, HLS and MPEG-TS clips through the real player in the simulator and checks picture, sound, pause, seek, subtitles, audio switching, resume and fallback. It does so twice: once with software decoding, and once on the AVPlayer route that iPhones take, which `scripts/setup.sh test` opens up for a Mac without a hardware decoder. Battery use has to be measured on a phone.
