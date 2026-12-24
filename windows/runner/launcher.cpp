#include <windows.h>
#include <shlobj.h>
#include <shellapi.h>
#include <wrl/client.h>

#include <cstdio>
#include <filesystem>
#include <string>

#include "shell_identity.h"

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;

namespace {
HRESULT RegisterLink(const fs::path& file, const fs::path& target) {
  if (!file.is_absolute() || !target.is_absolute() ||
      _wcsicmp(file.extension().c_str(), L".lnk") ||
      _wcsicmp(target.extension().c_str(), L".exe")) return E_INVALIDARG;
  DWORD attributes = GetFileAttributesW(target.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES) return HRESULT_FROM_WIN32(GetLastError());
  if (attributes & FILE_ATTRIBUTE_DIRECTORY) return E_INVALIDARG;

  ComPtr<IShellLinkW> link;
  HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&link));
  ComPtr<IPersistFile> persist;
  if (SUCCEEDED(hr)) hr = link.As(&persist);
  if (FAILED(hr)) return hr;

  attributes = GetFileAttributesW(file.c_str());
  if (attributes != INVALID_FILE_ATTRIBUTES) {
    hr = persist->Load(file.c_str(), STGM_READWRITE);
    if (FAILED(hr)) return hr;
    // Retain descriptions, arguments and other user settings. A normal shortcut
    // must never dispatch the launcher's installer-only command.
    std::wstring args(32768, L'\0');
    hr = link->GetArguments(args.data(), static_cast<int>(args.size()));
    if (FAILED(hr)) return hr;
    int count = 0;
    auto argv = CommandLineToArgvW((L"Keep.exe " + std::wstring(args.c_str())).c_str(), &count);
    if (!argv) return HRESULT_FROM_WIN32(GetLastError());
    const bool registration = count > 1 && !wcscmp(argv[1], L"--register-link");
    LocalFree(argv);
    if (registration) return E_INVALIDARG;
  } else {
    const DWORD error = GetLastError();
    if (error != ERROR_FILE_NOT_FOUND) return HRESULT_FROM_WIN32(error);
  }
  hr = link->SetPath(target.c_str());
  if (SUCCEEDED(hr)) hr = link->SetWorkingDirectory(target.parent_path().c_str());
  if (SUCCEEDED(hr)) hr = link->SetIconLocation(target.c_str(), 0);
  ComPtr<IPropertyStore> properties;
  if (SUCCEEDED(hr)) hr = link.As(&properties);
  if (SUCCEEDED(hr)) hr = SetShellText(properties.Get(), PKEY_AppUserModel_ID, kKeepAppId);
  // Update the property store before persisting the shortcut file. The taskbar
  // reads the AppUserModelID from that file when grouping an existing pin with
  // the running window.
  if (SUCCEEDED(hr)) hr = properties->Commit();
  if (SUCCEEDED(hr)) hr = persist->Save(file.c_str(), TRUE);
  if (SUCCEEDED(hr)) SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, file.c_str(), nullptr);
  return hr;
}

// A stable shortcut target delegates to the currently selected installation.
// It isn't the Flutter runner itself. Resolve active.lnk on each launch so
// existing Start, Taskbar and Startup links continue working across updates.
// A direct launch of an individual version is not proof of shortcut behavior.
HRESULT OpenActive(const wchar_t* arguments, int show) {
  std::wstring own_path(32768, L'\0');
  DWORD length = GetModuleFileNameW(nullptr, own_path.data(), static_cast<DWORD>(own_path.size()));
  if (!length) return HRESULT_FROM_WIN32(GetLastError());
  if (length >= own_path.size()) return HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
  own_path.resize(length);
  const auto active = fs::path(own_path).parent_path() / L"active.lnk";
  SHELLEXECUTEINFOW open{sizeof(open)};
  open.fMask = SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
  open.lpVerb = L"open";
  open.lpFile = active.c_str();
  open.lpParameters = *arguments ? arguments : nullptr;
  open.nShow = show;
  return ShellExecuteExW(&open) ? S_OK : HRESULT_FROM_WIN32(GetLastError());
}
}  // namespace

int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t* arguments, int show) {
  int count = 0;
  auto argv = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!argv) return HRESULT_FROM_WIN32(GetLastError());
  const bool registration = count > 1 && !wcscmp(argv[1], L"--register-link");
  HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  if (SUCCEEDED(hr)) {
    hr = registration ? (count == 4 ? RegisterLink(argv[2], argv[3]) : E_INVALIDARG)
                      : OpenActive(arguments, show);
    CoUninitialize();
  }
  LocalFree(argv);
  if (FAILED(hr)) {
    wchar_t reason[512]{}, message[768]{};
    FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr,
                   hr, 0, reason, ARRAYSIZE(reason), nullptr);
    swprintf_s(message, L"%s (0x%08lX). %s",
               registration ? L"Could not register the Keep shortcut"
                            : L"Could not open the active Keep installation",
               static_cast<unsigned long>(hr), reason);
    if (registration) fwprintf(stderr, L"%s\n", message);
    else MessageBoxW(nullptr, message, L"Keep", MB_OK | MB_ICONERROR);
  }
  return hr;
}
