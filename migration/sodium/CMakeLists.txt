cmake_minimum_required(VERSION 3.22)
project(keep_sodium LANGUAGES C)

include(FetchContent)
if(POLICY CMP0135)
    cmake_policy(SET CMP0135 NEW)
endif()
set(sodium_archive "https://codeload.github.com/jedisct1/libsodium/tar.gz/refs/tags/1.0.22-RELEASE")
if(DEFINED ENV{KEEP_SODIUM_ARCHIVE})
    set(sodium_archive "$ENV{KEEP_SODIUM_ARCHIVE}")
elseif("$ENV{KEEP_OFFLINE}" STREQUAL "1")
    message(FATAL_ERROR "Offline builds require KEEP_SODIUM_ARCHIVE")
endif()
FetchContent_Declare(sodium
    URL "${sodium_archive}"
    URL_HASH SHA256=5838bb0c3da6148c24ebe531d1ed1297de9a87aea77d426bcd99f289e681631c)
FetchContent_MakeAvailable(sodium)

set(sodium_source "${sodium_SOURCE_DIR}/src/libsodium")
set(VERSION "1.0.22")
set(SODIUM_LIBRARY_VERSION_MAJOR 26)
set(SODIUM_LIBRARY_VERSION_MINOR 4)
configure_file("${sodium_source}/include/sodium/version.h.in"
    "${CMAKE_CURRENT_BINARY_DIR}/include/sodium/version.h" @ONLY)
# The hash pins this tree. Its production C sources exclude upstream tests and tools.
file(GLOB_RECURSE sodium_sources "${sodium_source}/*.c")

add_library(sodium_objects OBJECT ${sodium_sources})
target_compile_features(sodium_objects PRIVATE c_std_11)
set_target_properties(sodium_objects PROPERTIES C_VISIBILITY_PRESET hidden POSITION_INDEPENDENT_CODE ON)
target_include_directories(sodium_objects PUBLIC
    "${sodium_source}/include"
    "${sodium_source}/include/sodium"
    "${CMAKE_CURRENT_BINARY_DIR}/include"
    "${CMAKE_CURRENT_BINARY_DIR}/include/sodium"
    PRIVATE "${sodium_source}")
target_compile_definitions(sodium_objects PRIVATE CONFIGURED=1 NATIVE_LITTLE_ENDIAN=1 HAVE_TI_MODE=1)
target_compile_options(sodium_objects PRIVATE -fno-strict-aliasing -fno-strict-overflow
    -fstack-protector-strong -ffunction-sections -fdata-sections -ffp-contract=off)

if(ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
    if(ANDROID AND NOT ANDROID_ABI STREQUAL "arm64-v8a")
        message(FATAL_ERROR "The Keep Android release targets arm64-v8a.")
    endif()
    target_compile_definitions(sodium_objects PRIVATE HAVE_PTHREAD=1 HAVE_UNISTD_H=1 HAVE_SYS_MMAN_H=1
        HAVE_SYS_PARAM_H=1 HAVE_SYS_AUXV_H=1 HAVE_ALLOCA_H=1 HAVE_ALLOCA=1 HAVE_MMAP=1 HAVE_MLOCK=1
        HAVE_MADVISE=1 HAVE_MPROTECT=1 HAVE_RAISE=1 HAVE_SYSCONF=1 HAVE_GETPID=1 HAVE_GETAUXVAL=1
        HAVE_POSIX_MEMALIGN=1 HAVE_NANOSLEEP=1 HAVE_CLOCK_GETTIME=1 HAVE_INLINE_ASM=1 HAVE_WEAK_SYMBOLS=1
        HAVE_ATOMIC_OPS=1 HAVE_C11_MEMORY_FENCES=1 HAVE_GCC_MEMORY_FENCES=1 TLS=_Thread_local _GNU_SOURCE=1)
    target_compile_options(sodium_objects PRIVATE -pthread)
    if(ANDROID)
        target_compile_definitions(sodium_objects PRIVATE HAVE_ARM_NEON_H=1 HAVE_ARMCRYPTO=1)
        set_source_files_properties(
            "${sodium_source}/crypto_aead/aegis128l/aegis128l_armcrypto.c"
            "${sodium_source}/crypto_aead/aegis256/aegis256_armcrypto.c"
            "${sodium_source}/crypto_aead/aes256gcm/armcrypto/aead_aes256gcm_armcrypto.c"
            "${sodium_source}/crypto_ipcrypt/ipcrypt_armcrypto.c"
            PROPERTIES COMPILE_OPTIONS -march=armv8-a+crypto)
        set_source_files_properties("${sodium_source}/crypto_core/keccak1600/armsha3/keccak1600_armsha3.c"
            PROPERTIES COMPILE_OPTIONS -march=armv8.2-a+sha3)
    endif()
    # Export only the four device-key functions used by Dart FFI.
    file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/../barghest.def" exports REGEX "^(sodium_|crypto_)")
    list(JOIN exports "; " symbols)
    file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/barghest.map" CONTENT "{ global: ${symbols}; local: *; };\n")
    add_library(keep_sodium SHARED)
    target_link_libraries(keep_sodium PRIVATE sodium_objects)
    target_link_options(keep_sodium PRIVATE "-Wl,--version-script=${CMAKE_CURRENT_BINARY_DIR}/barghest.map"
        -Wl,-z,defs,-z,max-page-size=0x4000,-z,separate-code
        -Wl,-z,relro,-z,now,-z,noexecstack,--gc-sections)
elseif(MINGW)
    target_compile_definitions(sodium_objects PRIVATE SODIUM_STATIC=1 HAVE_INLINE_ASM=1
        HAVE_ATOMIC_OPS=1 HAVE_GCC_MEMORY_FENCES=1 HAVE_C11_MEMORY_FENCES=1 HAVE_RAISE=1 TLS=_Thread_local)
    add_library(sodium STATIC)
    target_link_libraries(sodium PRIVATE sodium_objects)
    add_library(keep-sodium SHARED ../barghest.def)
    target_link_libraries(keep-sodium PRIVATE sodium advapi32 bcrypt)
    target_link_options(keep-sodium PRIVATE -static-libgcc -Wl,--gc-sections)
    set_target_properties(keep-sodium PROPERTIES PREFIX "" LINKER_LANGUAGE C)
else()
    message(FATAL_ERROR "Build for Linux, Android ARM64, or Windows x64 with MinGW-w64.")
endif()
