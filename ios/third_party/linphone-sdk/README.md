# linphone-sdk with MundoSMS patches

The app is built against a linphone-sdk **compiled from source with MundoSMS patches**, not against Belledonne's
prebuilt Swift package. Xcode reads it as a local package in `third_party/linphone-sdk-swift-ios` (not in git), which
`obtener-sdk.sh` prepares. Its version (`<base>-mundosms.<n>`) does not exist in Belledonne's repositories, so the two can
never be mixed up.

| File | What it is |
|---|---|
| `parches/000N-*.patch` + `parches/README.md` | The patches, each one with its reason and how to check it (the same files as the Android app) |
| `linphone-sdk-5.5.48.submodulos.txt` | Exact commit of every submodule of the base (`linphone-sdk` 5.5.48, `26bd5f4fc`) |
| `SHA256SUMS` | Checksum of the package the app uses (`linphone-sdk-swift-ios-<version>.zip`); its name gives the version |
| `obtener-sdk.sh` | Gets the package, checks its checksum and unpacks it in `third_party/linphone-sdk-swift-ios` |
| `prepara-mac.sh` | Build tools for the Mac, all pinned, without sudo or Homebrew |
| `comprueba-ios-minimo.sh` | Fails if any binary requires a newer iOS than the app supports; run by the build and by `obtener-sdk.sh` |
| `compila-sdk-ios.sh` | The build (preset `ios-sdk`, Ninja, RelWithDebInfo, arm64 device + arm64 simulator) and the zip |

## How the app uses it

- Before opening or building the project: `third_party/linphone-sdk/obtener-sdk.sh`. It looks for the zip in
  `~/.cache/mundophone-sdk-ios` (or `SDK_CACHE`, or the folder given as argument); if it is not there, it downloads it
  from the `sdk-<version>` release of `mundosms/MundoPhone-app` (no token needed; set `GITHUB_REPOSITORY=<owner>/<repo>`
  to use another repository, and `GH_TOKEN` if it is private).
- If the checksum does not match or the download fails, it exits with an error and leaves no package, so the app is
  never built by mistake against the official SDK without the patches.
- Which patches act on iOS: 0001, 0002, 0008 and 0014 (belle-sip), 0011 (liblinphone) and 0012 (Opus). The rest are for
  Android's audio and push, and 0006 only compiles on Linux. The checks are the log lines listed in `parches/README.md`.

## Building the SDK

1. Get Belledonne's sources at the release tag, with submodules:
   `git clone --branch 5.5.48 --recurse-submodules https://gitlab.linphone.org/BC/public/linphone-sdk.git`
   (the tags are also on the mirror `https://github.com/BelledonneCommunications/linphone-sdk.git`). Check the
   submodules against `linphone-sdk-5.5.48.submodulos.txt` with `git submodule status --recursive`.
2. Apply the patches from the root of the monorepo: `git apply third_party/linphone-sdk/parches/000N-*.patch`. Patch
   0012 (libopus 1.5.2) needs a few extra steps, described in `parches/README.md`.
3. Install the tools: `third_party/linphone-sdk/prepara-mac.sh` (into `~/sdk-tools`).
4. Build: `SDK_VERSION=<base>-mundosms.<n> third_party/linphone-sdk/compila-sdk-ios.sh <sources>` (about 6 minutes on
   an M-series Mac). The build folder must be inside the sources: the Swift wrapper generator runs `git describe` there.
   The minimum iOS is passed explicitly: without it CMake takes the version of macOS on the Mac, and the app then closes
   on launch on older iPhones without leaving any crash report (that is what happened with `5.5.48-mundosms.1`).
5. Check that the patches are in the binaries: `strings -a` on `belle-sip.framework/belle-sip`,
   `mediastreamer2.framework/mediastreamer2` and `linphone.framework/linphone` shows their «(MundoSMS patch)» lines.
6. Publish `<build>/linphone-sdk-swift-ios-<version>.zip` as the `sdk-<version>` release and put its checksum in
   `SHA256SUMS` (one line only).
