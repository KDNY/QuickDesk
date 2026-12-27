# Signing the Windows installer

**Release blocker:** there is no Windows certificate yet, so Windows shows "Unknown publisher" and SmartScreen warns. The
build is ready to sign, but these steps have never run with a real account.

## What the company has to do

A certificate is issued to a checked legal identity, so only the owner can order it.

| | Azure Artifact Signing | Certificate from an authority |
|---|---|---|
| Price | $9.99 a month | Varies. Usually a few hundred dollars a year |
| Key | Kept by Microsoft, nothing to lose | USB token or a cloud service |
| Works in GitHub Actions | Yes | Only with a cloud service |
| Who | Organizations and individuals in the United States, among others | Anyone who passes the check |

Recommended: Azure Artifact Signing. More expensive "EV" certificates no longer skip the SmartScreen warning.

A signature shows the company name at once. The SmartScreen warning fades only after enough people have downloaded signed
versions. Never ask customers to turn SmartScreen, UAC or antivirus off.

1. Create an Azure account and an Artifact Signing account in it. Pass the identity check with the exact legal company name.
2. Create a certificate profile of the type Public Trust.
3. Create an app registration with a federated credential for this repository (branch `master` and tags). Give it the role
   "Artifact Signing Certificate Profile Signer".
4. In GitHub, repository settings, Actions:
   - secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
   - variables `ARTIFACT_SIGNING_ENDPOINT` (for example `https://eus.codesigning.azure.net/`), `ARTIFACT_SIGNING_ACCOUNT`,
     `ARTIFACT_SIGNING_PROFILE`
5. `MyAppPublisher` in `scripts/installer/quickdesk.iss` and `CompanyName` in `QuickDesk/res/QuickDesk.rc` and
   `scripts/brand_win_exe.py` say "KDNY SYSTEMS". Make them the same as the name on the certificate.

## What the build then does

As soon as `ARTIFACT_SIGNING_ACCOUNT` exists, builds of `master` and of tags (not of pull requests):

1. sign all `.exe` and `.dll` files, with a time stamp, so the signature stays valid after the certificate ends
2. build the installer from them and sign it too
3. stop if one signature is not valid or has no time stamp

Still open then: `unins000.exe`, which Inno Setup makes itself, needs `SignedUninstaller`.
