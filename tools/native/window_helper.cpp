// MIT. Window presentation only. No file operations or media codecs.
#include "window_style.h"
#include <cstdio>
#include <limits>

static bool positiveDecimal(const wchar_t* text, unsigned long long limit) {
    if (!text || !*text) return false;
    unsigned long long value = 0;
    for (const wchar_t* p = text; *p; ++p) {
        if (*p < L'0' || *p > L'9') return false;
        const unsigned digit = *p - L'0';
        if (value > (limit - digit) / 10) return false;
        value = value * 10 + digit;
    }
    return value != 0;
}

int wmain(int argc, wchar_t** argv) {
    if (argc != 4 || wcscmp(argv[1], L"window-style") != 0 ||
        !positiveDecimal(argv[2], (std::numeric_limits<UINT_PTR>::max)()) ||
        !positiveDecimal(argv[3], (std::numeric_limits<DWORD>::max)())) {
        std::fputs("Expected: window-style <HWND> <owner PID>\n", stderr);
        return 2;
    }
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(init)) return 1;
    // The shared routine validates IsWindow and the actual owner PID before
    // changing styles. The caller must keep pumping its UI message loop.
    const HRESULT result = hideWindowFromTaskbar(argv[2], argv[3]);
    CoUninitialize();
    std::printf("0x%08lX\n", static_cast<unsigned long>(result));
    return SUCCEEDED(result) ? 0 : 1;
}
