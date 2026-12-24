# Security

[Report a vulnerability privately](https://github.com/sanderstekpublic-lgtm/STEK-Keep/security/advisories/new) while signed in to GitHub. You can also open **Security** in this repository and select **Report a vulnerability**. Keep the details out of public issues and discussions.

Include the Keep version, affected platform, consequence and enough redacted information to help identify the issue. Use fictional data and an isolated test vault. Never include real API keys, passwords, recovery codes, vault exports or private conversation transcripts.

## What is supported

The current release gets fixes. Earlier releases don’t. Paired devices should run the same version.

## What counts

[Data protection](PROTECTION-AUDIT.md) describes what Keep means to protect and where that ends. A way across one of those lines is what we want to hear about. For example:

- vault content or a key readable without unlocking the device or the app,
- conversation text or a credential sent anywhere you didn’t choose,
- a device that reads or changes a synced vault without being approved,
- something deleted that comes back, or that stays in the Firebase project after the next sync,
- an installer or update that accepts a file SandersTek didn’t sign.

Somebody at your unlocked PC can read your chats. That one is on the lock screen.

## Checking a download

The [code signing policy](README.md#code-signing-policy) lists the keys and what checks them.
