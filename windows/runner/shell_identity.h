#pragma once

#include <windows.h>
#include <propkey.h>
#include <propvarutil.h>
#include <propsys.h>

inline constexpr wchar_t kKeepAppId[] = L"SandersTek.Keep";

inline HRESULT SetShellText(IPropertyStore* store, REFPROPERTYKEY key,
                            const wchar_t* text) {
  PROPVARIANT value{};
  HRESULT result = InitPropVariantFromString(text, &value);
  if (SUCCEEDED(result)) result = store->SetValue(key, value);
  PropVariantClear(&value);
  return result;
}
