#include <windows.h>
#include <dwmapi.h>
#include <shlobj.h>
#include <wrl/client.h>
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cstdio>
#include <string_view>
#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "shell_identity.h"
#include "startup.h"
#include "window_layout.h"

namespace {
using View = flutter::FlutterViewController;
constexpr wchar_t kClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
#ifdef KEEP_LAB
constexpr wchar_t kWindowAppId[] = L"SandersTek.Keep.Lab";
#else
constexpr auto& kWindowAppId = kKeepAppId;
#endif

// Taskbar grouping and relaunch share the installer's stable application ID.
// The permanent launcher and active.lnk survive an update. A pin that targeted
// this versioned runner would break when its package is removed. Keep window
// identity and shortcut identity aligned, and keep the lab's separate.
void WindowIdentity(HWND window, bool clear = false) {
  Microsoft::WRL::ComPtr<IPropertyStore> store;
  HRESULT hr = SHGetPropertyStoreForWindow(window, IID_PPV_ARGS(&store));
  if (FAILED(hr)) return;
  if (clear) {
    PROPVARIANT empty{};
    for (auto key : {&PKEY_AppUserModel_ID, &PKEY_AppUserModel_RelaunchCommand,
                     &PKEY_AppUserModel_RelaunchDisplayNameResource, &PKEY_AppUserModel_RelaunchIconResource}) {
      store->SetValue(*key, empty);
    }
    return;
  }
#ifndef KEEP_LAB
  PWSTR local = nullptr;
  hr = SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT, nullptr, &local);
  if (SUCCEEDED(hr)) {
    const std::wstring launcher = std::wstring(local) + L"\\Programs\\SandersTek\\Keep\\Keep.exe";
    CoTaskMemFree(local);
    hr = SetShellText(store.Get(), PKEY_AppUserModel_RelaunchCommand, (L"\"" + launcher + L"\"").c_str());
    if (SUCCEEDED(hr)) hr = SetShellText(store.Get(), PKEY_AppUserModel_RelaunchDisplayNameResource,
        (L"@" + launcher + L",-" + std::to_wstring(IDS_KEEP_DISPLAY_NAME)).c_str());
    if (SUCCEEDED(hr)) hr = SetShellText(store.Get(), PKEY_AppUserModel_RelaunchIconResource,
        (launcher + L",-" + std::to_wstring(IDI_APP_ICON)).c_str());
  }
#endif
  if (SUCCEEDED(hr)) hr = SetShellText(store.Get(), PKEY_AppUserModel_ID, kWindowAppId);
  if (FAILED(hr)) OutputDebugStringW(L"Keep could not set the taskbar window identity.\n");
}

void UpdateTheme(HWND window) {
  DWORD light, size = sizeof(light);
  if (RegGetValueW(HKEY_CURRENT_USER,
                   L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                   L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &size) == ERROR_SUCCESS) {
    BOOL dark = light == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
  }
}

void FitView(HWND window, HWND child) {
  RECT client{};
  GetClientRect(window, &client);
  MoveWindow(child, 0, 0, client.right, client.bottom, TRUE);
}

bool AllowedRequest(std::string_view request) {
  if (request == "where" || request == "list" || request == "back") return true;
#ifdef _DEBUG
  if (request.substr(0, 4) == "lab " && request.size() > 4) {
    return std::all_of(request.begin() + 4, request.end(),
                       [](char c) { return c >= ' ' && c <= '~'; });
  }
#endif
  return request.size() > 5 && request.size() <= 69 && request.substr(0, 5) == "open " &&
         request.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789.-", 5) ==
             std::string_view::npos;
}

// WM_COPYDATA transfers StringCodec bytes. The request window's unique class
// also identifies its reply if Windows recycles the HWND after a client timeout.
LRESULT Navigate(View& view, HWND window, HWND client, const COPYDATASTRUCT* data) {
  constexpr ULONG_PTR request_tag = 0x4B4E5131, reply_tag = 0x4B4E5231;
  if (!data || data->dwData != request_tag || !data->lpData ||
      data->cbData == 0 || data->cbData > 32768) return FALSE;
  const std::string_view request(static_cast<const char*>(data->lpData), data->cbData);
  if (!AllowedRequest(request)) return FALSE;

  wchar_t name[80]{};
  if (!GetClassNameW(client, name, 80)) return FALSE;
  const std::wstring reply_class(name);
  if (reply_class.rfind(L"Keep.Navigation.Reply.", 0) != 0) return FALSE;
  view.engine()->messenger()->Send(
      "keep/navigation", reinterpret_cast<const uint8_t*>(request.data()), request.size(),
      [window, client, reply_class](const uint8_t* bytes, size_t size) {
        wchar_t current[80]{};
        if (!GetClassNameW(client, current, 80) || reply_class != current) return;
        COPYDATASTRUCT reply{reply_tag, 0, nullptr};
        if (bytes && size <= 65536) {
          reply.cbData = static_cast<DWORD>(size);
          reply.lpData = const_cast<uint8_t*>(bytes);
        }
        SendMessageTimeoutW(client, WM_COPYDATA, reinterpret_cast<WPARAM>(window),
                            reinterpret_cast<LPARAM>(&reply),
                            SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT, 250, nullptr);
      });
  return TRUE;
}

LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  auto* view = reinterpret_cast<View*>(GetWindowLongPtrW(window, GWLP_USERDATA));
  if (view) {
    if (message == WM_EXITSIZEMOVE || message == WM_CLOSE || (message == WM_ENDSESSION && wparam)) {
      keep_window::Remember(window);
    }
    // Flutter's last-window check counts hidden plugin windows. Keep has one
    // main window, so always ask the framework before closing it.
    if (message == WM_CLOSE) {
      static bool closing = false;
      if (!closing) {
        closing = true;
        view->engine()->messenger()->Send("keep/close", nullptr, 0,
            [window](const uint8_t* bytes, size_t size) {
              closing = false;
              if (bytes && std::string_view(reinterpret_cast<const char*>(bytes), size) == "exit") {
                DestroyWindow(window);
              }
            });
      }
      return 0;
    }
    // Flutter plugins handle their own top-level window messages first.
    if (auto result = view->HandleTopLevelWindowProc(window, message, wparam, lparam)) {
      return *result;
    }
  }
  switch (message) {
    case WM_COPYDATA:
      return view && Navigate(*view, window, reinterpret_cast<HWND>(wparam),
                              reinterpret_cast<const COPYDATASTRUCT*>(lparam));
    case WM_DESTROY:
      WindowIdentity(window, true);
      RemovePropW(window, kWindowAppId);
      SetWindowLongPtrW(window, GWLP_USERDATA, 0);
      PostQuitMessage(0);
      return 0;
    case WM_DPICHANGED: {
      auto* bounds = reinterpret_cast<RECT*>(lparam);
      SetWindowPos(window, nullptr, bounds->left, bounds->top, bounds->right - bounds->left,
                   bounds->bottom - bounds->top, SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_SIZE:
      if (view) FitView(window, view->view()->GetNativeWindow());
      return 0;
    case WM_ACTIVATE:
      if (view && LOWORD(wparam) != WA_INACTIVE) SetFocus(view->view()->GetNativeWindow());
      return 0;
    case WM_FONTCHANGE:
      if (view) view->engine()->ReloadSystemFonts();
      break;
    case WM_DWMCOLORIZATIONCOLORCHANGED:
    case WM_SETTINGCHANGE:
      UpdateTheme(window);
      break;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

int Run(HINSTANCE instance, bool background, int show_command) {
#ifndef KEEP_LAB
  // One window holds the vault. A second one could only report that it is locked,
  // so opening Keep again brings the open window forward.
  for (HWND running = nullptr;
       (running = FindWindowExW(nullptr, running, kClassName, nullptr)) != nullptr;) {
    // Other Flutter apps use the same class name. Only Keep sets this property.
    if (!GetPropW(running, kWindowAppId)) continue;
    if (IsIconic(running)) ShowWindowAsync(running, SW_RESTORE);
    SetForegroundWindow(running);
    return EXIT_SUCCESS;
  }
#endif
  WNDCLASSW cls{};
  cls.hInstance = instance;
  cls.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
  cls.hCursor = LoadCursor(nullptr, IDC_ARROW);
  cls.lpszClassName = kClassName;
  cls.lpfnWndProc = WindowProc;
  cls.style = CS_HREDRAW | CS_VREDRAW;
  cls.hbrBackground = CreateSolidBrush(RGB(13, 13, 14));  // appearance.dart: ink
  if (!RegisterClassW(&cls)) return EXIT_FAILURE;

  bool maximized;
  const RECT bounds = keep_window::Startup(maximized);
  HWND window = CreateWindowW(kClassName, L"Keep", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN |
                              (maximized ? WS_MAXIMIZE : 0),
                              bounds.left, bounds.top, bounds.right - bounds.left,
                              bounds.bottom - bounds.top, nullptr, nullptr, instance, nullptr);
  if (!window) return EXIT_FAILURE;
  SetPropW(window, kWindowAppId, window);
  WindowIdentity(window);
  UpdateTheme(window);

  flutter::DartProject project(L"data");
  // Leave the platform message pump free while Dart lays out a streamed reply.
  project.set_ui_thread_policy(flutter::UIThreadPolicy::RunOnSeparateThread);
  RECT client{};
  GetClientRect(window, &client);
  View view(client.right, client.bottom, project);
  if (!view.engine() || !view.view()) {
    // Before DestroyWindow, whose WM_QUIT would close the message at once.
    MessageBoxW(nullptr,
                L"Keep could not start its display engine. A program file may be missing or damaged. "
                L"Run the Keep installer again to repair it. Your vault was not opened or changed.",
                L"Keep", MB_OK | MB_ICONERROR);
    DestroyWindow(window);
    return EXIT_FAILURE;
  }
  RegisterPlugins(view.engine());
  RegisterKeepStartup(view.engine()->messenger());
  // The taskbar and accessibility tools identify the open Figure through the
  // native caption. Decode Dart's UTF-8 bytes with their explicit length.
  view.engine()->messenger()->SetMessageHandler(
      "keep/window-title",
      [window](const uint8_t* bytes, size_t size, flutter::BinaryReply reply) {
        const auto* utf8 = reinterpret_cast<const char*>(bytes);
        const int length = static_cast<int>(size);
        const int count = MultiByteToWideChar(CP_UTF8, 0, utf8, length, nullptr, 0);
        if (count > 0) {
          std::wstring title(count, L'\0');
          MultiByteToWideChar(CP_UTF8, 0, utf8, length, title.data(), count);
          SetWindowTextW(window, title.c_str());
        }
        reply(nullptr, 0);
      });
  HWND child = view.view()->GetNativeWindow();
  SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(&view));
  SetParent(child, window);
  FitView(window, child);
  // Showing the HWND creates its compositor surface. A frame rendered while
  // hidden can still leave that new surface white. Show it cloaked so Flutter
  // paints at the final client size before DWM can expose it.
  const BOOL cloak = TRUE;
  const bool cloaked = SUCCEEDED(DwmSetWindowAttribute(
      window, DWMWA_CLOAK, &cloak, sizeof(cloak)));
  const bool normal_launch = show_command == SW_SHOWNORMAL || show_command == SW_SHOW ||
                             show_command == SW_SHOWDEFAULT;
  auto show = [window, background, maximized, normal_launch] {
    // A shortcut's default SW_SHOWNORMAL overrides the first ShowWindow call.
    // Reveal the already-maximized frame directly to preserve its restore bounds.
    if (background || (maximized && normal_launch)) {
      SetWindowPos(window, background ? HWND_BOTTOM : HWND_TOP, 0, 0, 0, 0,
                   SWP_SHOWWINDOW | SWP_NOMOVE | SWP_NOSIZE | (background ? SWP_NOACTIVATE : 0));
    } else {
      ShowWindow(window, SW_SHOW);
    }
  };
  if (cloaked) show();
  view.engine()->SetNextFrameCallback([window, cloaked, show] {
    if (!cloaked) {
      show();
      return;
    }
    DwmFlush();
    const BOOL reveal = FALSE;
    if (FAILED(DwmSetWindowAttribute(window, DWMWA_CLOAK, &reveal, sizeof(reveal)))) {
      MessageBoxW(nullptr, L"Windows could not reveal the Keep window.", L"Keep", MB_ICONERROR);
      PostMessageW(window, WM_CLOSE, 0, 0);
    }
  });
  view.ForceRedraw();

  MSG msg{};
  int result;
  while ((result = GetMessageW(&msg, nullptr, 0, 0)) > 0) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
  if (result < 0) DestroyWindow(window);
  return result < 0 ? EXIT_FAILURE : EXIT_SUCCESS;
}
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent() && ::AllocConsole()) {
    FILE* stream;
    freopen_s(&stream, "CONOUT$", "w", stdout);
    freopen_s(&stream, "CONOUT$", "w", stderr);
    FlutterDesktopResyncOutputStreams();
  }

  const auto com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(com)) return EXIT_FAILURE;
  SetCurrentProcessExplicitAppUserModelID(kWindowAppId);
  bool background = false;
#ifdef _DEBUG
  background = std::wstring_view(command_line) == L"--lab-background";
#endif
  const int result = Run(instance, background, show_command);
  CoUninitialize();
  return result;
}
