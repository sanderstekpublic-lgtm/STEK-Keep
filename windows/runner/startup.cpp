#include "startup.h"

#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <filesystem>
#include <string>
#include <string_view>

namespace {
using std::filesystem::path;
using Microsoft::WRL::ComPtr;

#ifdef KEEP_LAB
constexpr wchar_t kName[] = L"Keep Lab.lnk";
#else
constexpr wchar_t kName[] = L"Keep.lnk";
#endif

path Folder(REFKNOWNFOLDERID id) {
  PWSTR raw = nullptr;
  if (FAILED(SHGetKnownFolderPath(id, 0, nullptr, &raw))) return {};
  path result(raw);
  CoTaskMemFree(raw);
  return result;
}

bool SamePath(const path& a, const path& b) {
  return !a.empty() && !b.empty() &&
         _wcsicmp(a.lexically_normal().c_str(), b.lexically_normal().c_str()) == 0;
}

// Startup state is read from the actual Windows registration, not a second
// vault preference that can disagree with Explorer or the installer. Only
// recognized Keep links belong to this toggle; unrelated user files and lab
// registrations must remain independent.
path Target(const path& shortcut) {
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  if (FAILED(CoCreateInstance(__uuidof(ShellLink), nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&link))) ||
      FAILED(link.As(&file)) || FAILED(file->Load(shortcut.c_str(), STGM_READ))) return {};
  std::wstring target(32768, L'\0');
  wchar_t arguments[2]{};
  if (FAILED(link->GetPath(target.data(), static_cast<int>(target.size()), nullptr, SLGP_RAWPATH)) ||
      FAILED(link->GetArguments(arguments, 2)) || arguments[0]) return {};
  return path(target.c_str());
}

#ifdef KEEP_LAB
path LabExecutable() {
  std::wstring name(32768, L'\0');
  const auto count = GetModuleFileNameW(nullptr, name.data(), static_cast<DWORD>(name.size()));
  return count && count < name.size() ? path(name.c_str()) : path{};
}

bool Owned(const path& target) { return SamePath(target, LabExecutable()); }

bool CreateEntry(const path& entry) {
  const auto exe = LabExecutable();
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  if (exe.empty() || FAILED(CoCreateInstance(__uuidof(ShellLink), nullptr, CLSCTX_INPROC_SERVER,
                                             IID_PPV_ARGS(&link))) ||
      FAILED(link->SetPath(exe.c_str())) || FAILED(link->SetWorkingDirectory(exe.parent_path().c_str())) ||
      FAILED(link.As(&file))) return false;
  wchar_t folder[MAX_PATH]{}, temporary[MAX_PATH]{};
  if (GetTempPathW(MAX_PATH, folder) >= MAX_PATH || !folder[0] ||
      !GetTempFileNameW(folder, L"klb", 0, temporary)) return false;
  const bool created = SUCCEEDED(file->Save(temporary, FALSE)) &&
                       CopyFileW(temporary, entry.c_str(), TRUE);
  DeleteFileW(temporary);
  return created;
}
#else
path InstallDirectory() {
  const auto local = Folder(FOLDERID_LocalAppData);
  return local.empty() ? path{} : local / L"Programs" / L"SandersTek" / L"Keep";
}

bool Owned(const path& target) {
  const auto root = InstallDirectory();
  return !root.empty() && SamePath(target.filename(), L"Keep.exe") &&
         (SamePath(target.parent_path(), root) ||
          SamePath(target.parent_path().parent_path(), root / L"packages"));
}

bool CreateEntry(const path& entry) {
  const auto programs = Folder(FOLDERID_Programs);
  if (programs.empty()) return false;
  const auto start = programs / kName;
  const auto target = Target(start);
  if (!Owned(target)) return false;
  if (CreateHardLinkW(entry.c_str(), start.c_str(), nullptr)) return true;
  // A copied shortcut also follows upgrades when the installed launcher is its target.
  return SamePath(target.parent_path(), InstallDirectory()) && CopyFileW(start.c_str(), entry.c_str(), TRUE);
}
#endif

const char* Approval() {
  // Explorer owns the approval record. Only Windows Startup Apps changes it.
  DWORD record[3]{}, size = sizeof(record);
  const auto status = RegGetValueW(HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\StartupFolder",
      kName, RRF_RT_REG_BINARY, nullptr, record, &size);
  if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return "on";
  if (status == ERROR_SUCCESS && size == sizeof(record)) {
    if (record[0] == 2 || record[0] == 6) return "on";
    if (record[0] == 3 || record[0] == 7) return "blocked";
  }
  return "unknown";
}

std::string_view Startup(std::string_view command) {
  if (command == "manage") {
    if (reinterpret_cast<INT_PTR>(ShellExecuteW(nullptr, L"open", L"ms-settings:startupapps",
                                                nullptr, nullptr, SW_SHOWNORMAL)) <= 32)
      return "Could not open Windows Startup Apps.";
    command = "read";
  }
  if (command != "read" && command != "on" && command != "off") return "Unknown startup action.";
  const auto folder = Folder(FOLDERID_Startup);
  if (folder.empty()) return "Could not locate your Windows Startup folder.";
  const auto entry = folder / kName;
  const auto attributes = GetFileAttributesW(entry.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES) {
    if (GetLastError() != ERROR_FILE_NOT_FOUND) return "Could not read your Windows Startup folder.";
    if (command != "on") return "off";
#ifndef KEEP_LAB
    // CreateEntry copies the Start menu shortcut.
    if (!Owned(Target(Folder(FOLDERID_Programs) / kName)))
      return "Keep's Start menu shortcut is missing or was changed. Run the Keep installer again, then turn this on.";
#endif
    if (!CreateEntry(entry)) return "Could not create Keep's Startup shortcut.";
  } else {
    if ((attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) || !Owned(Target(entry)))
      return "Another item uses Keep's Startup shortcut name.";
    if (command == "off")
      return DeleteFileW(entry.c_str()) ? "off" : "Could not remove Keep's Startup shortcut.";
  }
  return Approval();
}
}  // namespace

void RegisterKeepStartup(flutter::BinaryMessenger* messenger) {
  messenger->SetMessageHandler("keep/startup",
      [](const uint8_t* bytes, size_t size, flutter::BinaryReply reply) {
        const auto state = Startup({reinterpret_cast<const char*>(bytes), size});
        reply(reinterpret_cast<const uint8_t*>(state.data()), state.size());
      });
}
