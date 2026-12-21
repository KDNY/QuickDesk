# Signing the Mac app

macOS refuses an app from the internet unless it is signed with a paid Apple Developer account and checked by Apple
("notarized"). `quickdesk-macos.yml` does both when these repository secrets exist, and signs ad hoc when they don't:

| Secret | What it is |
|---|---|
| `MAC_CERTIFICATE_P12`, `MAC_CERTIFICATE_PASSWORD` | "Developer ID Application" certificate with its private key |
| `MAC_NOTARY_KEY`, `MAC_NOTARY_KEY_ID`, `MAC_NOTARY_ISSUER` | App Store Connect team key (role Developer) |

## First time (no Mac needed)

Run `scripts/mac-signing-setup.ps1` on a Windows PC with Git and a signed-in `gh`. It makes the certificate request and
says what to do at Apple. Run it again with Apple's two files in Downloads and it stores the secrets. Only the
**Account Holder** of the Apple account can make this certificate.

The private key stays in `%USERPROFILE%\.apple\dialpos-support`. Back it up; never commit it. The certificate
shows its own end date (the first one: January 20, 2028); make a new one before then. Apps signed and notarized before
it ends keep working.

## Build

Actions → QuickDesk macOS → Run workflow. It gives one DMG for Apple chips (`arm64`) and one for Intel Macs (`x64`), and a
picture of the app running. With the secrets set, the build fails if Apple does not accept the app.

## On the customer's Mac

- Controlling other devices needs no permission.
- To let someone see and control **this** Mac: System Settings → Privacy & Security, turn on DialPOS Support under
  **Screen & System Audio Recording** and **Accessibility**, then start the app again. macOS asks again from time to time
  for screen recording.
- Saved access codes, the sign-in and the business key are encrypted with a key in the user's Keychain.
