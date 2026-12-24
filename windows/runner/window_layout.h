#pragma once
#include <windows.h>
#include <flutter_windows.h>
#include <algorithm>
#include <cwchar>

namespace keep_window {
#ifdef KEEP_LAB
constexpr wchar_t kSettings[] = L"Software\\SandersTek\\Keep Lab";
#else
constexpr wchar_t kSettings[] = L"Software\\SandersTek\\Keep";
#endif
constexpr int kWhole = 10000;

// Coordinates and extents are ten-thousandths of the area Usable returns.
struct Layout {
  wchar_t device[CCHDEVICENAME];
  int x, y, width, height;
  DWORD maximized;
};

// A window's rectangle includes an invisible resize border on the left, right and
// bottom, so a window snapped to a screen edge reaches that far past the work area.
// Remember and Startup have to measure against the same area.
inline RECT Usable(RECT work, UINT dpi) {
  // One pixel of the border is the visible frame.
  const int edge = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) +
                   GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi) - 1;
  work.left -= edge;
  work.right += edge;
  work.bottom += edge;
  return work;
}

inline void Remember(HWND window) {
  MONITORINFOEXW monitor{};
  monitor.cbSize = sizeof(monitor);
  WINDOWPLACEMENT placement{sizeof(placement)};
  if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor) ||
      !GetWindowPlacement(window, &placement)) return;
  RECT rect = placement.rcNormalPosition;
  if (IsIconic(window) || IsZoomed(window)) {
    // WINDOWPLACEMENT uses workspace coordinates for an overlapped window.
    OffsetRect(&rect, monitor.rcWork.left - monitor.rcMonitor.left,
               monitor.rcWork.top - monitor.rcMonitor.top);
  } else if (!GetWindowRect(window, &rect)) {
    return;
  }
  if (IsRectEmpty(&rect) || IsRectEmpty(&monitor.rcWork)) return;
  const RECT work = Usable(monitor.rcWork, GetDpiForWindow(window));
  const LONG width = work.right - work.left, height = work.bottom - work.top;
  Layout saved{};
  wcscpy_s(saved.device, monitor.szDevice);
  saved.x = MulDiv(rect.left - work.left, kWhole, width);
  saved.y = MulDiv(rect.top - work.top, kWhole, height);
  saved.width = std::clamp(MulDiv(rect.right - rect.left, kWhole, width), 1, kWhole);
  saved.height = std::clamp(MulDiv(rect.bottom - rect.top, kWhole, height), 1, kWhole);
  saved.maximized = IsZoomed(window) || (IsIconic(window) && (placement.flags & WPF_RESTORETOMAXIMIZED));
  RegSetKeyValueW(HKEY_CURRENT_USER, kSettings, L"WindowLayout", REG_BINARY, &saved, sizeof(saved));
}

struct Target {
  Layout saved{};
  HMONITOR screen = MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY);
};

inline BOOL CALLBACK MatchMonitor(HMONITOR screen, HDC, LPRECT, LPARAM data) {
  auto& target = *reinterpret_cast<Target*>(data);
  MONITORINFOEXW monitor{};
  monitor.cbSize = sizeof(monitor);
  if (GetMonitorInfoW(screen, &monitor) &&
      wcsncmp(monitor.szDevice, target.saved.device, CCHDEVICENAME) == 0) {
    target.screen = screen;
    return FALSE;
  }
  return TRUE;
}

inline RECT FitToWorkArea(const Layout& saved, RECT bounds, UINT dpi) {
  auto fit = [dpi](LONG& start, LONG& end, int offset, int fraction, int initial) {
    const int span = end - start;
    const int size = std::clamp(fraction ? MulDiv(fraction, span, kWhole) : MulDiv(initial, dpi, 96), 1, span);
    const int position = fraction ? MulDiv(std::clamp(offset, 0, kWhole), span, kWhole) : MulDiv(10, dpi, 96);
    start += std::clamp(position, 0, span - size);
    end = start + size;
  };
  fit(bounds.left, bounds.right, saved.x, saved.width, 1280);
  fit(bounds.top, bounds.bottom, saved.y, saved.height, 720);
  return bounds;
}

// Keep saved normal geometry separate from the maximized state. Fractions of
// work area survive changed resolutions and taskbar positions; raw desktop
// pixels or the maximized rectangle do not. A missing monitor falls back to
// the primary and FitToWorkArea clamps the entire window to reachable bounds.
// The normal shortcut path must also honor the state (two earlier repairs established that);
// direct EXE launch alone did not establish this behavior.
inline RECT Startup(bool& maximized) {
  Target target;
  auto& saved = target.saved;
  DWORD bytes = sizeof(saved);
  if (RegGetValueW(HKEY_CURRENT_USER, kSettings, L"WindowLayout", RRF_RT_REG_BINARY,
      nullptr, &saved, &bytes) == ERROR_SUCCESS && bytes == sizeof(saved) &&
      saved.width > 0 && saved.width <= kWhole && saved.height > 0 && saved.height <= kWhole) {
    EnumDisplayMonitors(nullptr, nullptr, MatchMonitor, reinterpret_cast<LPARAM>(&target));
  } else {
    saved = {};
  }
  maximized = saved.maximized == 1;
  MONITORINFO monitor{sizeof(monitor)};
  if (!GetMonitorInfoW(target.screen, &monitor) || IsRectEmpty(&monitor.rcWork)) return {10, 10, 1290, 730};
  const UINT dpi = FlutterDesktopGetDpiForMonitor(target.screen);
  return FitToWorkArea(saved, Usable(monitor.rcWork, dpi), dpi);
}
}  // namespace keep_window
