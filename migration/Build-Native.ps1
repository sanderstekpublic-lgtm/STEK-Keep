# Build the libsodium X-Wing library that device keys load. Windows gets
# build/migration/keep-sodium.dll and Android the ARM64 libkeep_sodium.so the APK packages.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('Windows', 'Android')] [string] $Platform,
    [string] $AndroidSdk = $env:ANDROID_HOME,
    [string] $MingwGcc = ($env:KEEP_MINGW_GCC ?? 'x86_64-w64-mingw32-gcc')
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$build = Join-Path $root "build/native/$($Platform.ToLowerInvariant())"
if ($Platform -eq 'Android') {
    if (!$AndroidSdk) { throw 'Set ANDROID_HOME or supply -AndroidSdk.' }
    # This library builds outside Gradle. Target the APK's minimum supported
    # Android API so the linker also checks the device-key code at that floor.
    $inputs = @("-DCMAKE_TOOLCHAIN_FILE=$AndroidSdk/ndk/28.2.13676358/build/cmake/android.toolchain.cmake",
        '-DANDROID_ABI=arm64-v8a', '-DANDROID_PLATFORM=android-24', '-DANDROID_STL=none',
        "-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=$root/build/device-keys/android/arm64-v8a")
} else {
    $inputs = @("-DCMAKE_C_COMPILER=$((Get-Command $MingwGcc -CommandType Application).Source)",
        "-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=$root/build/migration")
}

cmake -G Ninja -S "$PSScriptRoot/sodium" -B "$build/sodium" -DCMAKE_BUILD_TYPE=Release @inputs
cmake --build "$build/sodium" --parallel 1
