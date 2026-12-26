#include "app.h"

#include <commdlg.h>
#include <shellapi.h>
#include <shlobj.h>

Updater updater;

// задачи для главного потока

static std::mutex jobsLock;
static std::deque<std::function<void()>> jobs;
static DWORD mainThread;
void post(std::function<void()> f) {
    { std::lock_guard<std::mutex> l(jobsLock); jobs.push_back(std::move(f)); }
    PostThreadMessageW(mainThread, WM_APP, 0, 0);
}
static void work() {
    for (;;) {
        std::function<void()> f;
        { std::lock_guard<std::mutex> l(jobsLock); if (jobs.empty()) return; f = std::move(jobs.front()); jobs.pop_front(); }
        f();
    }
}
void openPage(const string &url) {
    if (url.compare(0, 8, "https://") == 0 || url.compare(0, 7, "http://") == 0) ShellExecuteW(nullptr, L"open", wide(url).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

static HMENU build(const vector<MenuItem> &items, vector<const MenuItem *> &all) {
    HMENU m = CreatePopupMenu();
    for (auto &i : items) {
        if (i.text == L"-") { AppendMenuW(m, MF_SEPARATOR, 0, nullptr); continue; }
        if (!i.sub.empty()) { AppendMenuW(m, MF_POPUP, (UINT_PTR)build(i.sub, all), i.text.c_str()); continue; }
        all.push_back(&i);
        AppendMenuW(m, MF_STRING | (i.on ? MF_CHECKED : 0) | (i.enabled ? 0 : MF_GRAYED), all.size(), i.text.c_str());
    }
    return m;
}
void popup(HWND w, const vector<MenuItem> &items) {
    vector<const MenuItem *> all;
    HMENU m = build(items, all);
    POINT at;
    GetCursorPos(&at);
    SetForegroundWindow(w);
    int n = TrackPopupMenu(m, TPM_RETURNCMD | TPM_RIGHTBUTTON, at.x, at.y, 0, w, nullptr);
    DestroyMenu(m);
    if (n > 0 && n <= (int)all.size() && all[n - 1]->act) { auto f = all[n - 1]->act; f(); }
    mainWindow.repaint(), stage.repaint();
}

// открыть

vector<string> pickFiles(HWND owner, const wstring &name, const wstring &kinds) {
    vector<wchar_t> b(1 << 16);
    OPENFILENAMEW o = {sizeof o};
    wstring filter = name + wstring(1, 0) + kinds + wstring(1, 0) + L"*.*" + wstring(1, 0) + L"*.*" + wstring(2, 0);
    o.hwndOwner = owner, o.lpstrFile = b.data(), o.nMaxFile = (DWORD)b.size(), o.lpstrFilter = filter.c_str();
    o.Flags = OFN_ALLOWMULTISELECT | OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
    vector<string> out;
    if (!GetOpenFileNameW(&o)) return out;
    wstring folder = b.data();
    const wchar_t *p = b.data() + folder.size() + 1;
    if (!*p) out.push_back(utf8(folder));
    for (; *p; p += wcslen(p) + 1) out.push_back(utf8(folder + L"\\" + p));
    return out;
}
string pickFolder(HWND owner) {
    BROWSEINFOW i = {};
    i.hwndOwner = owner, i.lpszTitle = T(L"Выбрать папку").c_str(), i.ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE;
    LPITEMIDLIST l = SHBrowseForFolderW(&i);
    wchar_t p[MAX_PATH];
    string out;
    if (l && SHGetPathFromIDListW(l, p)) out = utf8(p);
    if (l) CoTaskMemFree(l);
    return out;
}
void chooseFiles(HWND owner) {
    vector<string> f = pickFiles(owner, T(L"Музыка, видео, папки или плейлисты"), L"*.mp3;*.m4a;*.m4b;*.aac;*.flac;*.wav;*.ogg;*.oga;*.opus;*.wma;*.aif;*.aiff;*.ape;*.wv;*.mka;*.ac3;*.dts;*.mp4;*.m4v;*.mkv;*.mov;*.avi;*.webm;*.wmv;*.flv;*.ts;*.m2ts;*.mpg;*.mpeg;*.vob;*.ogv;*.3gp;*.m3u;*.m3u8;*.pls");
    if (!f.empty()) player.add(f, !player.playing());
}
void chooseFolder(HWND owner) {
    string f = pickFolder(owner);
    if (!f.empty()) player.add({f}, !player.playing());
}
void pasteLink(HWND owner) {
    vector<string> out;
    if (OpenClipboard(owner)) {
        if (HANDLE d = GetClipboardData(CF_HDROP)) {
            for (UINT i = 0, n = DragQueryFileW((HDROP)d, ~0u, nullptr, 0); i < n; i++) { wchar_t f[4096]; if (DragQueryFileW((HDROP)d, i, f, 4096)) out.push_back(utf8(f)); }
        } else if (HANDLE t = GetClipboardData(CF_UNICODETEXT)) {
            const wchar_t *s = (const wchar_t *)GlobalLock(t);
            if (s) out = findLinks(utf8(s));
            GlobalUnlock(t);
        }
        CloseClipboard();
    }
    if (out.empty()) return player.say(T(L"В буфере нет ссылки") + L" (Ctrl+C)", 4);
    player.add(out, true);
}

bool handleKey(WPARAM vk) {
    bool ctrl = GetKeyState(VK_CONTROL) < 0, shift = GetKeyState(VK_SHIFT) < 0;
    auto zoom = [](int by) {
        static const float all[] = {0.8f, 0.9f, 1, 1.15f, 1.3f, 1.5f, 1.75f, 2};
        int k = 0;
        for (int i = 0; i < 8; i++) if (fabsf(all[i] - player.set.zoom) < fabsf(all[k] - player.set.zoom)) k = i;
        player.set.zoom = all[std::min(std::max(k + by, 0), 7)];
        mainWindow.fit(), player.save();
    };
    if (ctrl) switch (vk) {
        case 'O': if (shift) chooseFolder(mainWindow.h); else chooseFiles(mainWindow.h); return true;
        case 'V': pasteLink(mainWindow.h); return true;
        case 'Z': player.undo(); return true;
        case 'F': mainWindow.open(Panel::List); mainWindow.searching = true; SetFocus(mainWindow.h); return true;
        case 'S': stage.snapshot(); return true;
        case '1': mainWindow.toggle(Panel::List); return true;
        case '2': mainWindow.toggle(Panel::Eq); return true;
        case '3': if (player.hasPicture()) stage.toggle(player.web ? Stage::WebPage : Stage::Video); return true;
        case '4': stage.toggle(Stage::Visual); return true;
        case '5': mainWindow.toggle(Panel::Ambient); return true;
        case '6': mainWindow.toggle(Panel::Calm); return true;
        case VK_OEM_COMMA: mainWindow.toggle(Panel::Settings); return true;
        case VK_OEM_PLUS: case VK_ADD: zoom(1); return true;
        case VK_OEM_MINUS: case VK_SUBTRACT: zoom(-1); return true;
        default: return false;
    }
    if (stage.greeting && (vk == VK_RETURN || vk == VK_ESCAPE)) { stage.greet(false); return true; }
    double step = player.set.step * (shift ? 6 : 1);
    switch (vk) {
    case VK_SPACE: case 'K': player.toggle(); return true;
    case VK_LEFT: player.jump(-step); return true;
    case VK_RIGHT: player.jump(step); return true;
    case VK_UP: player.setVolume(player.volume + 0.05f); return true;
    case VK_DOWN: player.setVolume(player.volume - 0.05f); return true;
    case 'M': {
        bool m = !player.muted;
        player.setVolume(player.volume);
        player.muted = m;
        if (m) { if (player.deck) player.deck->setVolume(0); if (player.web) player.web->run("A.volume&&A.volume(0)"); }
        return true;
    }
    case 'N': player.next(true); return true;
    case 'P': player.previous(); return true;
    case VK_OEM_4: player.stepSpeed(false); return true;
    case VK_OEM_6: player.stepSpeed(true); return true;
    case 'S': if (!player.subs.empty()) { player.chooseSubtitle(player.subtitle < 0 ? 0 : -1); player.say(player.subtitle < 0 ? T(L"Субтитры выключены") : T(L"Субтитры включены")); } return true;
    case 'V': stage.toggle(Stage::Visual); return true;
    case 'F': case VK_F11: if (stage.shown) stage.setFull(!stage.full); return true;
    case VK_ESCAPE: if (stage.full) stage.setFull(false); return true;
    case VK_F1: mainWindow.toggle(Panel::Tips); return true;
    }
    return false;
}

static void tickAll() {
    static bool inside = false;
    if (inside) return;
    inside = true;
    work();
    player.tick();
    stage.tick();
    mainWindow.idle(), stage.idle();
    double t = now();
    if ((player.playing() || mainWindow.searching || player.busy()) && t - mainWindow.drawnAt > (player.playing() ? 1 / 31.0 : 0.25)) mainWindow.repaint();
    if (stage.shown && stage.stale) stage.draw();
    if (mainWindow.stale) mainWindow.draw();
    static bool stats = GetEnvironmentVariableW(L"SONORA_STATS", nullptr, 0) > 0;
    static double told = 0;
    if (stats && t - told > 1) {
        told = t;
        static string all;
        char b[400];
        Deck *d = player.deck.get();
        snprintf(b, 400, "%.1f c: показано %d, потеряно %d, видеокарта %d, полный экран %d, рисование %.1f и %.1f мс, сцена %d, сайт %d %.1f, %s\n", player.position(), d ? d->shown() : 0, d ? d->dropped() : 0, d && d->onChip(), (int)stage.full,
                 mainWindow.cost * 1000 / std::max(mainWindow.draws, 1), stage.cost * 1000 / std::max(stage.draws, 1), stage.scene ? stage.scene->shown() : 0, player.web != nullptr, player.web ? player.web->time : 0.0, utf8(player.message).c_str());
        mainWindow.cost = stage.cost = mainWindow.draws = stage.draws = 0;
        all += b;
        writeFile(dataFolder() + L"\\stats.txt", all);
    }
    static wstring shown;
    wstring title = player.current >= 0 ? player.list[player.current].name() + L" – Sonora Media Player" : L"Sonora Media Player";
    if (title != shown) { shown = title; SetWindowTextW(mainWindow.h, title.c_str()); if (stage.h) SetWindowTextW(stage.h, title.c_str()); }
    inside = false;
}

/// Сообщения, одинаковые для обоих окон.
bool common(HWND h, UINT m, WPARAM w, LPARAM l, LRESULT &out) {
    switch (m) {
    case WM_DROPFILES: {
        HDROP d = (HDROP)w;
        vector<string> files;
        for (UINT i = 0, n = DragQueryFileW(d, ~0u, nullptr, 0); i < n; i++) {
            vector<wchar_t> f(DragQueryFileW(d, i, nullptr, 0) + 1);
            if (DragQueryFileW(d, i, f.data(), (UINT)f.size())) files.push_back(utf8(f.data()));
        }
        DragFinish(d);
        // субтитры, брошенные на видео
        if (files.size() == 1 && player.deck && player.deck->video) {
            wstring f = wide(files[0]), e = ending(f);
            if (e == L"srt" || e == L"ass" || e == L"ssa" || e == L"vtt") { player.subs.push_back({fileName(f), f, -1}); player.chooseSubtitle((int)player.subs.size() - 1); return true; }
        }
        player.add(files, !player.playing() || h == stage.h);
        return true;
    }
    case WM_COPYDATA: {
        const COPYDATASTRUCT *d = (const COPYDATASTRUCT *)l;
        if (!d || d->dwData != 0x50A0 || d->cbData > (1u << 20)) return false;
        string all((const char *)d->lpData, d->cbData), one;
        vector<string> files;
        for (char c : all) if (c == '\n') { if (!one.empty()) files.push_back(one); one.clear(); } else one += c;
        post([files] { ShowWindow(mainWindow.h, SW_RESTORE); SetForegroundWindow(mainWindow.h); if (!files.empty()) player.add(files, true); });
        out = 1;
        return true;
    }
    case WM_HOTKEY: case WM_APPCOMMAND: {
        int c = m == WM_HOTKEY ? (int)w : GET_APPCOMMAND_LPARAM(l) == APPCOMMAND_MEDIA_PLAY_PAUSE ? 1 : GET_APPCOMMAND_LPARAM(l) == APPCOMMAND_MEDIA_NEXTTRACK ? 2 : GET_APPCOMMAND_LPARAM(l) == APPCOMMAND_MEDIA_PREVIOUSTRACK ? 3 : GET_APPCOMMAND_LPARAM(l) == APPCOMMAND_MEDIA_STOP ? 4 : 0;
        if (!c) return false;
        if (c == 1) player.toggle(); else if (c == 2) player.next(true); else if (c == 3) player.previous(); else player.stop();
        out = TRUE;
        return true;
    }
    // пока окно тащат или открыто меню, наш цикл стоит: время ведёт таймер
    case WM_ENTERSIZEMOVE: case WM_ENTERMENULOOP: SetTimer(h, 7, 10, nullptr); return false;
    case WM_EXITSIZEMOVE: case WM_EXITMENULOOP: KillTimer(h, 7); return false;
    case WM_TIMER: if (w == 7) { tickAll(); return true; } return false;
    }
    return false;
}

// обновления

void Updater::check(bool quiet) {
    if (state == Checking || state == Loading) return;
    state = Checking;
    mainWindow.repaint();
    std::thread([this, quiet] {
        char b[500];
        DWORD n = GetEnvironmentVariableA("SONORA_RELEASES", b, 500);
        string t;
        int code = httpGet(n > 0 && n < 500 ? b : home + "/releases/latest/download/latest-windows.json", [&](const char *d, size_t k) { t.append(d, k); return t.size() < (1u << 20); });
        Json j;
        bool ok = code == 200 && Json::parse(t, j);
        post([this, code, ok, j, quiet] {
            string v = j["version"].text();
            if (ok && !v.empty() && newer(v, VERSION) && j["sha256"].text().size() == 64) {
                version = v, url = j["url"].text(), sha = j["sha256"].text(), size = j["size"].number(), notes = j["notes"].text();
                state = Available;
            } else if (ok || code == 404) state = Latest; // 404: последний выпуск был только для Mac
            else state = quiet ? Unknown : Failed, error = code ? T(L"GitHub ответил ошибкой {1}, попробуйте позже", std::to_wstring(code)) : T(L"нет связи с GitHub, попробуйте позже");
            mainWindow.repaint();
        });
    }).detach();
}
void Updater::install() {
    if (state != Available) return;
    state = Loading, part = 0;
    string u = url, s = sha;
    double z = size;
    std::thread([this, u, s, z] {
        wchar_t temp[MAX_PATH + 2] = L"";
        GetTempPathW(MAX_PATH, temp);
        wstring to = wstring(temp) + L"Sonora-Setup.exe";
        wstring trouble = fetchFile(u, to, z, s, [this](double p) { post([this, p] { part = p; mainWindow.repaint(); }); }, nullptr);
        post([this, trouble, to] {
            if (!trouble.empty()) { state = Failed, error = trouble; mainWindow.repaint(); return; }
            player.quit();
            if ((INT_PTR)ShellExecuteW(nullptr, L"open", to.c_str(), L"/S /RUN", nullptr, SW_SHOWNORMAL) > 32) PostQuitMessage(0);
            else state = Failed, error = T(L"не удалось установить"), mainWindow.repaint();
        });
    }).detach();
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, LPWSTR, int) {
    // рядом с программой чужих библиотек не ищем
    SetDllDirectoryW(L"");
    SetErrorMode(SEM_FAILCRITICALERRORS);
    mainThread = GetCurrentThreadId();
    vector<string> files;
    int n = 0;
    LPWSTR *a = CommandLineToArgvW(GetCommandLineW(), &n);
    for (int i = 1; i < n; i++) {
        string s = utf8(a[i]);
        wchar_t whole[4096];
        if (isLink(s)) files.push_back(s);
        else if (GetFullPathNameW(a[i], 4096, whole, nullptr) && exists(whole)) files.push_back(utf8(whole));
    }
    LocalFree(a);
    // вторая копия передаёт файлы первой
    wstring name = L"SonoraMediaPlayer";
    if (GetEnvironmentVariableW(L"SONORA_HOME", nullptr, 0)) name += std::to_wstring(std::hash<wstring>()(dataFolder()));
    HANDLE only = CreateMutexW(nullptr, TRUE, name.c_str());
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        HWND w = FindWindowW(L"SonoraMain", nullptr);
        string all;
        for (auto &f : files) all += f + "\n";
        COPYDATASTRUCT d = {0x50A0, (DWORD)all.size(), (void *)all.data()};
        DWORD pid = 0;
        if (w) { GetWindowThreadProcessId(w, &pid); AllowSetForegroundWindow(pid); SendMessageTimeoutW(w, WM_COPYDATA, 0, (LPARAM)&d, SMTO_ABORTIFHUNG, 5000, nullptr); }
        return 0;
    }
    OleInitialize(nullptr);
    timeBeginPeriod(1);
    bool first = !exists(dataFolder() + L"\\state.json");
    player.load();
    loadWords(player.set.language);
    if (first && files.empty()) mainWindow.panel = Panel::Welcome, mainWindow.panelHeight = 400;
    mainWindow.create();
    if (!mainWindow.h) return 1;
    for (int i = 0; i < 4; i++) { const UINT keys[4] = {VK_MEDIA_PLAY_PAUSE, VK_MEDIA_NEXT_TRACK, VK_MEDIA_PREV_TRACK, VK_MEDIA_STOP}; RegisterHotKey(mainWindow.h, i + 1, 0, keys[i]); }
    if (mainWindow.panel == Panel::Ambient) scenes.refresh();
    player.begin(files);
    if (player.set.updates) updater.check(true);
    MSG m;
    bool run = true;
    while (run) {
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) {
            if (m.message == WM_QUIT) { run = false; break; }
            TranslateMessage(&m);
            DispatchMessageW(&m);
        }
        if (!run) break;
        tickAll();
        bool lively = player.playing() || player.busy() || (stage.shown && (stage.mode != Stage::Video || stage.greeting)) || !player.meter.still();
        MsgWaitForMultipleObjectsEx(0, nullptr, lively ? 4 : 60, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    }
    ShowWindow(mainWindow.h, SW_HIDE);
    if (stage.h) ShowWindow(stage.h, SW_HIDE);
    player.quit();
    timeEndPeriod(1);
    // потоки чтения не ждём: всё уже сохранено
    TerminateProcess(GetCurrentProcess(), 0);
    CloseHandle(only);
    return 0;
}
