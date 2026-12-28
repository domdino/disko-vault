# Security

## Reporting a problem

Please use [GitHub's private report form](https://github.com/domdino/disko-vault/security/advisories/new), not a public issue. Say what you did, what happened, and which version of macOS and Disko Vault you have.

## What is where

| | |
| --- | --- |
| Settings, rules and the list of recent visits | `~/Library/Application Support/Disko Vault`, readable only by you |
| App lock passwords | Your login Keychain, as a salted PBKDF2-HMAC-SHA256 hash (600,000 rounds) |
| A vault's password | Nowhere, unless you choose Touch ID. Then in your login Keychain |
| Vaults | `<name>.sparsebundle`, beside where the folder was |

A vault's password goes to `hdiutil` over standard input, never on a command line. Disko Vault makes no network connection.

## Known limits

- **Touch ID** is a check Disko Vault makes before it reads the Keychain. Another program running as you, that you allow into your Keychain, could read the password without it.
- **An open vault is an ordinary disk.** Every app you run can read it until you lock it.
- **App locks and Watch stop when Disko Vault quits.** Neither is a wall against software that knows about them.
- **A force quit leaves a paused app frozen** until Disko Vault is opened again, which lets it go. An ordinary quit lets it go at once.
- **Watch samples.** The README lists what it can miss.
- **The original of an encrypted folder** is removed in the ordinary way, which doesn't scrub an SSD.
