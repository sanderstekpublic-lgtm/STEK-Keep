# Third-party notices

The AGPL license and additional permissions cover SandersTek-owned Keep code. Third-party components retain their own licenses and notices.

The [package lockfile](pubspec.lock) records resolved Dart and Flutter package versions. The [dependency guide](docs/dependencies.md) explains their runtime and build roles. Native dependencies are fetched from pinned upstream sources or resolved through the Flutter and Android toolchains.

Bundled asset notices live in [assets/licenses](assets/licenses/), including:

- Geist, JetBrains Mono, Plus Jakarta Sans and Space Grotesk under their respective SIL Open Font License notices.
- libsodium under its included license.
- Pocket TTS model notices and applicable model terms, including attribution for CC BY 4.0 material.

The Windows build ships Microsoft’s Visual C++ runtime libraries unmodified beside Keep.exe, under the Visual Studio redistribution terms.

Optional model weights are obtained from their publishers during use. Consult the corresponding model terms before redistribution. Provider APIs and commercial runtime components have independent terms.

Redistributors must preserve applicable third-party notices and provide source and license materials as required by each bundled component.
