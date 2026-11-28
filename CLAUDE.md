# HA-iOSConfigEditor

iOS app that connects to a Home Assistant host over SSH/SFTP and edits text files (YAML etc.) with
[Runestone](https://github.com/simonbs/Runestone). Works with any SSH server that has SFTP enabled
(on Home Assistant: e.g. the "Advanced SSH & Web Terminal" add-on with SFTP on).

Remote: `git@github.com:caraar12345/ha-iosconfigeditor.git` (public). Issues are tracked in Forgejo
`aaroncarson/linear-part-two`; branches are named `lp2-<issue>`.

## Platform & settings

- iPhone/iPad only (`SUPPORTED_PLATFORMS = iphoneos iphonesimulator`); Runestone is UIKit-only, so
  don't re-add macOS/visionOS. Macs can run it as "Designed for iPad".
- Deployment target iOS 27.2, Xcode 27.2, Swift 5 language mode with
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and approachable concurrency. Types used off the main
  actor must be marked `nonisolated` (see `SFTPConnection`, `Keychain`, `SSHWire`, `LanguageCatalog`).
- Info.plist is generated from `INFOPLIST_KEY_*` build settings. `NSFaceIDUsageDescription` is
  required: without it iOS silently skips Face ID and only offers the passcode for Secure Enclave keys.

## Layout (`HA-iOSConfigEditor/`, a synchronized folder: new files are picked up automatically)

| Path | Role |
|------|------|
| `SSH/SFTPConnection.swift` | SSH + SFTP session on SwiftSFTP **Layer 0** (libssh2 wrappers). Blocking calls run on one private serial queue. Connect + TOFU host-key check, list, read, atomic save. |
| `SSH/SSHIdentity.swift` | `SSHCredential`, `SSHIdentity`, `IdentityStore` (Secure Enclave P-256, generated Ed25519, pasted keys). |
| `SSH/SSHWire.swift` | SSH wire encoding for the Secure Enclave key: public key blob, `mpint`, ECDSA signature blob. |
| `Support/Keychain.swift` | Generic-password Keychain helper (`WhenUnlockedThisDeviceOnly`). |
| `Model/ServerProfile.swift` | Server profiles + `ServerStore` (JSON in Application Support; passwords in Keychain). |
| `Model/RemoteSession.swift` | Per-server connection state for the UI, host-key trust flow, silent reconnect-once on dropped sessions. |
| `Editor/` | `RunestoneEditor` (UIViewRepresentable + keyboard accessory), `EditorDocument` (builds the `TextViewState` off the main thread), `LanguageCatalog` (all 51 grammars, extension/JSON sniffing, injection provider). |
| `Views/` | Server list/form, keys, directory browser, file editor. |

## Key design decisions (don't undo without reason)

- **Why Layer 0, not `SFTPClient`:** SwiftSFTP's high-level client only takes passwords and key
  files, and its session is internal. `UserAuthPublicKey(session:username:publicKeyData:signHandler:)`
  lets the Secure Enclave key sign without exporting it.
- **Signature format:** for `ecdsa-sha2-nistp256`, libssh2 wraps the sign callback's output itself,
  so the callback returns only the RFC 5656 blob `mpint r || mpint s` (not the outer
  `string(alg) || string(blob)`). CryptoKit's `signature(for:)` already hashes with SHA-256.
- **Saves:** write `.<name>.haedit-<id>` next to the file, then `posix-rename` over it (falls back to
  `SFTPRename` with overwrite/atomic/native). Before the rename, `SFTPFSetStat` copies the original's
  permission bits onto the temp file (the mode sent at creation is cut by the server's umask) and
  tries to copy owner/group (only root may, so that failure is ignored). Symlinks are written in place
  so the link survives. A `RemoteFileStamp` (size + mtime) taken at open detects edits made on the
  server since; the user can overwrite, reload or cancel. A forced overwrite recreates a file deleted
  on the server. The stamp a save returns is read from the written file's own handle before the
  rename, never by stat-ing the path afterwards, which could pick up another writer's version. Each
  save also deletes `.<name>.haedit-*` files left by earlier interrupted saves.
- **Lost connection vs SFTP error:** SwiftSFTP reports SFTP status failures from path calls (`SFTPStat`,
  `SFTPRename`, …) as `LibSSH2Error.sftpProtocol`, and `SFTPOpen` always wraps a failure as
  `.sftp(status:)`, even when the socket died. `SFTPConnection.open` checks `SessionLastErrno` so a
  dead socket surfaces as a transport error. `RemoteSession.isConnectionLost` treats only socket,
  timeout and channel errors as lost. Only those trigger `withReconnect`'s single silent reconnect,
  which doesn't touch `state` (screens stay put) and is shared between concurrent callers (one Face
  ID prompt). Saves pass a `retry:` step that first checks whether the interrupted attempt already
  landed.
- **Persistence is transactional:** `ServerStore` and `IdentityStore` write the new collection to disk
  first and only then update memory, and they throw on failure. Creating an identity stores its
  Keychain secrets first and deletes them again if anything fails. `Keychain.set` updates in place
  (`SecItemUpdate`, falling back to `SecItemAdd`), so a failed write never loses the old secret. The
  UI shows these errors rather than dismissing. The server form only writes the password if the field
  changed (a failed Keychain read never becomes an empty password), and restores the old one if the
  profile then fails to save. A key a server still uses can't be deleted.
- **Large files:** `EditorDocument.prepare` builds the `TextViewState`, including the full Tree-sitter
  parse, in a detached task. Never build it in `makeUIView`.
- **Host keys:** trust-on-first-use, `SHA256:` fingerprint (same format as `ssh-keygen -lf`), stored on
  the `ServerProfile`; a mismatch refuses to connect.
- **Secrets** (passwords, private keys, Secure Enclave key handles) only in the Keychain, never in
  the JSON files.

## Swift packages & the project file

The project uses Xcode 27's JSON-like `HA-iOSConfigEditor.xcodeproj/project.xcproj` (not
`project.pbxproj`). Package syntax, verified by building:

- `"packages": [ { "kind": "remote", "repository": "<url>", "version": { … } } ]`, where version is
  `{ "up-to-next-major-version": "x.y.z" }`, `{ "branch": "main" }` or
  `{ "version-range-min": …, "version-range-max": … }`. A top-level `"branch"` key is silently ignored.
- Products are linked through the target's `"package-product-members"`:
  `{ "package": "<package identity, e.g. runestone>", "product-name": "X", "build-phase": { "build-phase": "frameworks" } }`.
  Target `"dependencies"` entries of kind `package` only build the package; they don't link it.
- This links but does **not** embed. Dynamic products crash at launch on a device with dyld
  "Library not loaded: @rpath/X.framework", even when the simulator looks fine. Use static products:
  we link **`SwiftSFTPStatic`**, not `SwiftSFTP`.
- Quick checks: `xcodebuild -list -project HA-iOSConfigEditor.xcodeproj` reports parse errors with a
  JSON path. Don't run `xcodebuild -resolvePackageDependencies` against Xcode's own Derived Data while
  Xcode is resolving: the two collide and fail with "Unable to read current working directory".

Dependencies:
- **Runestone** and **TreeSitterLanguages** track `main`, because 13 grammars aren't in a release yet
  and TreeSitterLanguages' `main` depends on Runestone by branch. `Package.resolved` (committed) pins
  the tested commits. Every `TreeSitter*Runestone` product is linked; each pulls in its grammar and
  queries.
- **SwiftSFTP** ≥ 3.24.0 (3.x API: `PrivateKeyString`, `AsymmetricCryptography`, Layer 0).

## Build, run, verify

- Use the Xcode MCP tools (`BuildProject`, `RunProject`, `XcodeRefreshCodeIssuesInFile`) rather than
  raw `xcodebuild`. Before claiming something ran on the device, check the platform: lldb
  `platform status` shows `remote-ios` for a physical device.
- The Simulator has no Secure Enclave (`SecureEnclave.isAvailable == false`), so that option is
  disabled there. Test Secure Enclave sign-in on a real device.
- After an SPM product change, a device build can fail with "Cycle inside a single target". Delete this
  project's Derived Data folder, then let Xcode re-resolve packages before building.
- End-to-end SFTP check without Home Assistant: run a user-mode `sshd` on 127.0.0.1 (own host key,
  `AuthorizedKeysFile` and `PidFile` in a temp dir, `StrictModes no`, `UsePAM no`,
  `Subsystem sftp /usr/libexec/sftp-server`). Then drive `SFTPConnection` with a software
  `P256.Signing.PrivateKey` via `.externalSigner` (same code path as the Secure Enclave) using the
  `RunCodeSnippet` tool. Start sshd with an **absolute** `-f` path, stop it with
  `pkill -f <absolute config path>`, and confirm with `lsof -iTCP:<port> -sTCP:LISTEN` that the port
  is free. A relative `-f` path won't match the pattern, and the server keeps running. Snippets can't
  launch processes (`Process` isn't available on iOS), and tool calls run one after another. To drop the
  connection mid-test, start a background `nohup sh -c …` watcher before the snippet and coordinate
  through marker files in the test directory.
- No test target yet (tracked as a follow-up). Use Swift Testing when adding one.
