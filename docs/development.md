# Build Keep K1.1.2

Start in the folder containing [pubspec.yaml](../pubspec.yaml). A clean checkout or an extracted source archive works. No device, service account, private repository, signing certificate or Git tag is required to compile the app. The first build needs network access to download dependencies unless they are cached.

## Toolchain

Use Flutter stable 3.50.4 with its Dart SDK and Git. For Linux follow the [Ubuntu 24.04 amd64 instructions](ubuntu-wayland.md#install-the-toolchain).

For the following commands use Windows x64 with PowerShell 7, CMake and Ninja. Keep the source path short and outside profile folders. Build tools can embed absolute paths in binaries.

- Windows requires Visual Studio with Desktop development with C++, the Windows SDK and MinGW-w64 x64 GCC. If the compiler is not named x86_64-w64-mingw32-gcc, pass its full path with -MingwGcc.
- Android requires JDK 21, Android SDK and NDK 28.2.13676358. Set ANDROID_HOME to the SDK directory.

Run this once from the project root for each clean build tree.

```powershell
flutter pub get --enforce-lockfile
```

The [native build](../migration/Build-Native.ps1) uses CMake and Ninja. CMake checks the pinned SHA-256 for libsodium 1.0.22. Set KEEP_SODIUM_ARCHIVE to a local copy of that archive for offline use and add --offline to the pub get command when the package cache is complete.

## Windows x64

```powershell
./migration/Build-Native.ps1 -Platform Windows
flutter build windows --release --no-pub
```

Keep the entire build/windows/x64/runner/Release directory together. Keep.exe needs the data directory and DLLs beside it. For local development use --debug in place of --release to use the separate debug profile.

## Android ARM64

```powershell
./migration/Build-Native.ps1 -Platform Android
$env:KEEP_UNSIGNED_RELEASE = '1'
try {
    flutter build apk --release --split-per-abi --target-platform android-arm64 --no-pub
} finally {
    Remove-Item Env:KEEP_UNSIGNED_RELEASE -ErrorAction SilentlyContinue
}
```

The result is build/app/outputs/flutter-apk/app-arm64-v8a-release.apk. This unsigned APK is for inspection. To run an independent copy on a device, build the debug app with its separate .lab application ID.

```powershell
flutter build apk --debug --split-per-abi --target-platform android-arm64 --no-pub
```

## Check the source

For the optional speech tests, place sherpa-onnx-c-api.dll and onnxruntime.dll from the Windows release beside flutter_tester.exe in the disposable SDK. Set KEEP_POCKET_SUPPORT to a disposable app-support folder containing the downloaded Pocket TTS pack.

Use a disposable Flutter SDK for the full Windows suite. The sync tests load the device-key library beside flutter_tester.exe. After the Windows native build, place build/migration/keep-sodium.dll in bin/cache/artifacts/engine/windows-x64/ inside that SDK. Without it, the sync tests are skipped. Leave KEEP_LEDGER_DATABASE and KEEP_LEDGER_WEB_KEY unset so the simulated devices use the in-memory project.

```powershell
flutter analyze --no-pub
flutter test --no-pub
```

The tests cover local storage, migrations, Figure editing, prompt assembly, sync and other app behavior. They do not measure the writing quality of a live model. See [format compatibility](../MIGRATION.md) before opening a vault in a new build.
