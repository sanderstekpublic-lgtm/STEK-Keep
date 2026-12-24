cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "main.cpp"
  "startup.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# The launcher that the Start, Startup and taskbar shortcuts open. It carries
# the same icon and version fields as the application, and has the C++ runtime
# linked in, so it needs no runtime DLL beside it in the install root.
add_executable(KeepLauncher WIN32 launcher.cpp Runner.rc runner.exe.manifest)
set_property(TARGET KeepLauncher PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
target_compile_definitions(KeepLauncher PRIVATE KEEP_LAUNCHER)
# Apply the standard set of build settings to both programs.
foreach(target IN ITEMS ${BINARY_NAME} KeepLauncher)
  apply_standard_settings(${target})
  target_compile_definitions(${target} PRIVATE
    "FLUTTER_VERSION=\"${FLUTTER_VERSION}\""
    "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}"
    "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}"
    "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}"
    "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")
  target_link_libraries(${target} PRIVATE propsys shell32)
endforeach()

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# A debug or profile build is a lab. It keeps its own vault, Startup shortcut, taskbar
# identity and window geometry, so running one never changes the installed Keep's.
target_compile_definitions(${BINARY_NAME} PRIVATE "$<$<NOT:$<CONFIG:Release>>:KEEP_LAB>")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
