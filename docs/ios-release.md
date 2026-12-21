# Releasing the iPhone and iPad app

The app is the Flutter app in `quickdesk-android`. On iPhones and iPads it only gives support: iOS lets no app control
another one, so the Receive tab is left out.

## Send a build to TestFlight (no Mac needed)

Push a tag named `ios-<version>-<number>`, for example `ios-4.4.0-2`. `quickdesk-ios.yml` then builds the app, starts it on a
simulated iPhone and iPad, signs it and sends it to App Store Connect. The version comes from the `version` file, the build
number from the workflow run. Pull requests only build it, unsigned.

| Secret | What it is |
|---|---|
| `IOS_CERTIFICATE_P12`, `IOS_CERTIFICATE_PASSWORD` | "Apple Distribution" certificate with its private key |
| `IOS_PROFILE` | App Store profile for `com.dialpos.support`, base64 |
| `MAC_NOTARY_KEY`, `MAC_NOTARY_KEY_ID`, `MAC_NOTARY_ISSUER` | App Store Connect team key, shared with the Mac app |

The certificate and the profile end on December 21, 2027. To renew: at developer.apple.com make a new "Apple Distribution"
certificate from the same request file as the Mac app (see [macos-signing.md](macos-signing.md)), then a new "App Store
Connect" profile for the app, and replace the three `IOS_` secrets.
