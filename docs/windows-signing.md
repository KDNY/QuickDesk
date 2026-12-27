# Signing the Windows installer

**Release blocker:** there is no Windows certificate yet. Windows shows "Unknown publisher" and SmartScreen warns. No text in
the installer changes that: Windows takes the name only from a certificate that an authority has issued after checking the
company. The build is ready to sign, but the real signing has never run.

## Which name Windows will show

The certificate carries the **registered legal name** of the company. The rules for all public certificates ask for that, and
Azure does not offer another name. Windows shows exactly this name.

- If the company is registered as "KDNY SYSTEMS INC", Windows shows "KDNY SYSTEMS INC", not "KDNY".
- A trade name (DBA) alone is not documented as enough. Ask the authority before ordering if only "KDNY" is acceptable.
- The app, the file properties and "Installed apps" say KDNY. That is allowed: it is the brand, the certificate is the proof.

## What the company has to do

Only the owner can do this, because the company's identity is checked.

| | Azure Artifact Signing | Certificate from an authority |
|---|---|---|
| Price | $9.99 a month | Varies. Usually a few hundred dollars a year |
| Key | Kept by Microsoft, nothing to lose | USB token or a cloud service |
| Works in GitHub Actions | Yes | Only with a cloud service |
| Who | Organizations and individuals in the United States, among others | Anyone who passes the check |

Recommended: Azure Artifact Signing. More expensive "EV" certificates no longer skip the SmartScreen warning.

1. Have ready: the registered legal name and address, the tax number or D-U-N-S number, and an email address of the company's
   own domain.
2. Create an Azure account with a paid subscription, and an Artifact Signing account in it. Pass the identity check.
3. Create a certificate profile of the type Public Trust.
4. Create an app registration with a federated credential for this repository (branch `master` and tags). Give it the role
   "Artifact Signing Certificate Profile Signer".
5. In GitHub, repository settings, Actions:
   - secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
   - variables `ARTIFACT_SIGNING_ENDPOINT` (for example `https://eus.codesigning.azure.net/`), `ARTIFACT_SIGNING_ACCOUNT`,
     `ARTIFACT_SIGNING_PROFILE`

A signature shows the company name at once. The SmartScreen warning fades only after enough people have downloaded signed
versions. Never ask customers to turn SmartScreen, UAC or antivirus off.

## What the build then does

As soon as `ARTIFACT_SIGNING_ACCOUNT` exists, builds of `master` and of tags (not of pull requests) sign with SHA-256 and a
time stamp, so the signature stays valid after the certificate ends:

1. The programs, the host service and the libraries. Files that already have a valid signature, such as Microsoft's, keep it.
   Libraries of others without one (Qt, FFmpeg) get ours: it says who ships them, their copyright notices stay.
2. The uninstaller. Inno Setup writes it in a first run, and the second run puts the signed one into the installer.
3. The installer.
4. The build stops if one signature is not valid, has no time stamp, or if our files have different signers. The name is in
   the summary of the build.

Every build tries the order of these steps for the uninstaller with a test certificate that nobody trusts, on a copy that is
thrown away.

After the first signed build: install it on a clean Windows and check that the question "Do you want to allow this app to make
changes" names the company.
