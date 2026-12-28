# Disko Vault

A free, open-source menu bar app for the Mac, made by [DISKO](https://disko.media). It does three things, all on your own computer:

- **Encrypts folders.** A folder becomes an AES-256 vault that can't be read without its password, on any Mac.
- **Puts a password on apps.** A locked app asks each time it opens.
- **Watches folders and drives.** It tells you which apps open the files in them, and can pause an app you haven't allowed until you decide.

No account, no network connection, no tracking.

![The page of a watched drive: new apps, what each app may do, and what happened recently](docs/watch.jpg)

## Install

1. Download the DMG from the [latest release](https://github.com/domdino/disko-vault/releases/latest).
2. Drag Disko Vault to Applications and open it.

It needs macOS 14 or later on a Mac with Apple silicon. It asks for no Full Disk Access and no administrator password.

## Watching a folder or a drive

Open **Watch** and choose a folder or a whole drive. When an app opens something in it for the first time, you get a notification. For each app you choose:

| Rule | It may read | It may change things |
| --- | --- | --- |
| Read and write | yes | yes |
| Read only | yes | no |
| Write only | no | yes |
| Not allowed | no | no |

An app that breaks its rule is reported. Turn on **Pause it and ask me** and it is frozen at once, and stays frozen until you allow it or quit it.

Apps are recognized by their code signature, so a program that borrows another's name doesn't get its permission. A command-line tool counts as the app that started it: `cp` typed in Terminal is "Terminal (using cp)".

### What it can miss

Please read this before you rely on it.

- **Quick visits.** Disko Vault looks at the list of open files twice a second, and ten times a second once an app does something you haven't allowed. An app that spends a second or more in the folder is caught: syncing, uploading, copying, indexing. The hardest kind races through thousands of small files, with none open at most moments: over 48 tries each, it was caught 48 times when it ran for three seconds, 47 when it ran for one, 32 when it ran for a third of a second, and never when it was done in a twentieth.
- **The first read.** An app is noticed after it has opened a file. Pausing it stops the rest, not that one.
- **System services and other users' apps.** macOS doesn't show their open files to an ordinary app. If one of them changes a file, you see the change with no name beside it. If it only reads, you see nothing.

Stopping an app *before* it reads takes Apple's Endpoint Security entitlement, which Apple grants to developers one at a time. If you need that, look at [Santa](https://github.com/northpolesec/santa) or [ClearanceKit](https://github.com/craigjbass/clearancekit).

What it costs, measured on an M5 Max with 1,300 processes running: about 2.5% of one processor core, also while an app you've allowed works in the folder all day. It goes up to about 11% for a few seconds after an app does something you haven't allowed, because it then looks more often. Memory stays around 20 MB: it didn't grow over 4,000 looks, and macOS's `leaks` tool found none. With nothing to watch it does nothing.

## How safe is it?

| | Encrypted folders | App locks | Watch |
| --- | --- | --- | --- |
| How | An encrypted APFS disk image, made by macOS's own `hdiutil` | The app is frozen as it opens, until the password | It reads the kernel's list of open files |
| Good against | Anyone without the password | Somebody borrowing your Mac | Apps doing more than you thought |
| Gets past it | Nothing we know of | Quitting Disko Vault | See above |
| If you lose the password | **The files are gone for good** | Remove the lock | |

Before a folder is removed, its copy in the vault is compared with it byte for byte, and the vault is opened once more with your password. On an SSD, removing the original doesn't scrub the disk: somebody with special tools might still recover parts of it. Turn on FileVault as well.

If you choose Touch ID for a vault, its password is kept in your login Keychain.

More in [SECURITY.md](SECURITY.md).

## Build it

You need Xcode 26 or later. There are no dependencies.

```bash
swift test              # real encrypted images and real processes, no windows
./build-vault.sh        # dist/Disko Vault.app and a DMG
```

Without a Developer ID it is signed for your own Mac only.

| Where | What |
| --- | --- |
| `Sources/VaultCore` | Everything without a window: vaults, rules, the watch |
| `Sources/DiskoVault` | The app |
| `Tests` | Tests for both |

## License

[MIT](LICENSE)
