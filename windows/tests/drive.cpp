// Нажимает кнопки в настоящем окне и снимает экран: drive команда аргументы ...
// click x y, twice x y, right x y, stage-twice x y (точки от угла окна), key код [ctrl], move x y, drag x1 y1 x2 y2, wheel x y n, shot файл, size, wait мс, close
#include "../src/paint.h"
#include <cstdio>

static HWND target(const wchar_t *name) { for (int i = 0; i < 100; i++) { HWND h = FindWindowW(name, nullptr); if (h && IsWindowVisible(h)) return h; Sleep(100); } return nullptr; }
static float scaleOf(HWND) { HDC d = GetDC(nullptr); float s = GetDeviceCaps(d, LOGPIXELSX) / 96.f; ReleaseDC(nullptr, d); return s; }
static void mouse(DWORD f, int data = 0) { INPUT i = {}; i.type = INPUT_MOUSE; i.mi.dwFlags = f; i.mi.mouseData = data; SendInput(1, &i, sizeof i); Sleep(40); }
static void to(HWND h, float x, float y) { POINT p = {(LONG)(x * scaleOf(h)), (LONG)(y * scaleOf(h))}; ClientToScreen(h, &p); SetCursorPos(p.x, p.y); mouse(MOUSEEVENTF_MOVE); }

int wmain(int n, wchar_t **a) {
    SetProcessDPIAware();
    SetConsoleOutputCP(CP_UTF8);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    auto num = [&](int i) { return i < n ? (float)_wtof(a[i]) : 0; };
    for (int i = 1; i < n;) {
        wstring c = a[i++];
        bool st = c.compare(0, 6, L"stage-") == 0;
        if (c == L"wait") { Sleep((DWORD)num(i++)); continue; }
        if (c == L"shot") {
            int w = GetSystemMetrics(SM_CXSCREEN), h = GetSystemMetrics(SM_CYSCREEN);
            HDC s = GetDC(nullptr), m = CreateCompatibleDC(s);
            BITMAPINFO b = {};
            b.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -h, 1, 32, BI_RGB};
            void *px = nullptr;
            HBITMAP k = CreateDIBSection(s, &b, DIB_RGB_COLORS, &px, nullptr, 0);
            SelectObject(m, k);
            BitBlt(m, 0, 0, w, h, s, 0, 0, SRCCOPY | CAPTUREBLT);
            for (int j = 3; j < w * h * 4; j += 4) ((uint8_t *)px)[j] = 255;
            printf("снимок %s %d\n", utf8(a[i]).c_str(), (int)savePng(a[i], w, h, (uint8_t *)px, w * 4));
            i++;
            continue;
        }
 if (c == L"dismiss") { HWND q = FindWindowW(nullptr, a[i++]); if (q) PostMessageW(q, WM_CLOSE, 0, 0); continue; }
        HWND h = target(st ? L"SonoraStage" : L"SonoraMain");
        if (!h) { printf("нет окна для %s\n", utf8(c).c_str()); return 2; }
        if (st) c = c.substr(6);
        // чужое окно могло всплыть поверх: щелчок должен попасть в Sonora
        if (!(GetWindowLongW(h, GWL_EXSTYLE) & WS_EX_TOPMOST)) {
            const UINT f = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
            SetWindowPos(h, HWND_TOPMOST, 0, 0, 0, 0, f);
            SetWindowPos(h, HWND_NOTOPMOST, 0, 0, 0, 0, f);
        }
        if (c == L"size") { RECT r; GetWindowRect(h, &r); wchar_t t[300]; GetWindowTextW(h, t, 300); printf("%s %ld,%ld %ldx%ld\n", utf8(t).c_str(), r.left, r.top, r.right - r.left, r.bottom - r.top); }
        else if (c == L"close") PostMessageW(h, WM_CLOSE, 0, 0);
        else if (c == L"key") {
            int vk = (int)wcstol(a[i++], nullptr, 0);
            bool ctrl = i < n && wstring(a[i]) == L"ctrl";
            if (ctrl) i++;
            SetForegroundWindow(h);
            Sleep(50);
            INPUT k[4] = {};
            for (auto &q : k) q.type = INPUT_KEYBOARD;
            k[0].ki.wVk = VK_CONTROL, k[1].ki.wVk = (WORD)vk, k[2].ki.wVk = (WORD)vk, k[3].ki.wVk = VK_CONTROL;
            k[2].ki.dwFlags = k[3].ki.dwFlags = KEYEVENTF_KEYUP;
            if (ctrl) SendInput(4, k, sizeof(INPUT)); else SendInput(2, k + 1, sizeof(INPUT));
        } else {
            float x = num(i), y = num(i + 1);
            i += 2;
            to(h, x, y);
            Sleep(60);
            if (c == L"click" || c == L"twice") mouse(MOUSEEVENTF_LEFTDOWN), mouse(MOUSEEVENTF_LEFTUP);
            if (c == L"twice") mouse(MOUSEEVENTF_LEFTDOWN), mouse(MOUSEEVENTF_LEFTUP);
            if (c == L"right") mouse(MOUSEEVENTF_RIGHTDOWN), mouse(MOUSEEVENTF_RIGHTUP);
            if (c == L"wheel") mouse(MOUSEEVENTF_WHEEL, (int)num(i++) * 120);
            if (c == L"drag") {
                float x2 = num(i), y2 = num(i + 1);
                i += 2;
                mouse(MOUSEEVENTF_LEFTDOWN);
                for (int k = 1; k <= 12; k++) to(h, x + (x2 - x) * k / 12, y + (y2 - y) * k / 12);
                mouse(MOUSEEVENTF_LEFTUP);
            }
        }
        Sleep(120);
    }
    return 0;
}
