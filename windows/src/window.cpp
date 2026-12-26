#include "app.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <windowsx.h>

MainWindow mainWindow;

float MainWindow::head() const { return player.set.kind == Kind::Classic ? 178 : player.set.kind == Kind::Future ? 214 : 98; }
static float least() { return player.set.kind == Kind::Minimal ? 380 : 440; }

void MainWindow::create() {
    WNDCLASSEXW c = {sizeof c};
    c.style = CS_DBLCLKS;
    c.lpfnWndProc = proc;
    c.hInstance = GetModuleHandleW(nullptr);
    c.hCursor = LoadCursor(nullptr, IDC_ARROW);
    c.hIcon = LoadIconW(c.hInstance, L"SONORA");
    c.lpszClassName = L"SonoraMain";
    RegisterClassExW(&c);
    h = CreateWindowExW(player.set.onTop ? WS_EX_TOPMOST : 0, c.lpszClassName, L"Sonora Media Player", WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX,
                        left, left == CW_USEDEFAULT ? 0 : top, 460, 440, nullptr, nullptr, c.hInstance, nullptr);
    // без рамки, но с тенью
    MARGINS m = {0, 0, 0, 1};
    DwmExtendFrameIntoClientArea(h, &m);
    int round = 2;
    DwmSetWindowAttribute(h, 33, &round, sizeof round); // Windows 11: скруглённые углы
    DragAcceptFiles(h, TRUE);
    fit();
    // окно могло остаться на отключённом мониторе
    RECT r;
    GetWindowRect(h, &r);
    RECT title = {r.left + 40, r.top, r.right - 40, r.top + 30};
    if (!MonitorFromRect(&title, MONITOR_DEFAULTTONULL)) {
        RECT a;
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &a, 0);
        SetWindowPos(h, nullptr, a.left + 80, a.top + 80, 0, 0, SWP_NOSIZE | SWP_NOZORDER);
    }
    ShowWindow(h, SW_SHOWDEFAULT);
}
static float screenScale(HWND h) {
    typedef UINT(WINAPI * F)(HWND);
    static F f = (F)(void *)GetProcAddress(GetModuleHandleW(L"user32"), "GetDpiForWindow"); // с Windows 10
    if (f && f(h)) return f(h) / 96.f;
    HDC d = GetDC(nullptr);
    float s = GetDeviceCaps(d, LOGPIXELSX) / 96.f;
    ReleaseDC(nullptr, d);
    return s;
}
void MainWindow::fit() {
    if (!h) return;
    scale = screenScale(h) * player.set.zoom;
    widthWanted = std::max(widthWanted, least());
    float high = head() + (panel == Panel::None ? 0 : panelHeight);
    RECT r;
    GetWindowRect(h, &r);
    MONITORINFO m = {sizeof m};
    GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m);
    int w = (int)lroundf(widthWanted * scale), k = std::min((int)lroundf(high * scale), (int)(m.rcWork.bottom - m.rcWork.top));
    int y = std::max(std::min((int)r.top, (int)m.rcWork.bottom - k), (int)m.rcWork.top);
    SetWindowPos(h, nullptr, r.left, y, w, k, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    repaint();
}
void MainWindow::open(Panel x) {
    panel = x;
    scroll = 0;
    searching = false;
    if (x == Panel::Ambient) {
        photoTab = player.set.scene == ownPhotos || (scenes.get(player.set.scene) && scenes.get(player.set.scene)->album());
        scenes.refresh();
        myPhotos(true), scenes.ownPreviews();
    }
    fit();
    player.save();
}
void MainWindow::reveal() {
    if (panel != Panel::List || player.current < 0) return;
    vector<int> v = visible();
    for (size_t i = 0; i < v.size(); i++)
        if (v[i] == player.current) {
            float y = i * 25.f;
            if (y < scroll) scroll = y;
            if (room > 0 && y + 25 > scroll + room) scroll = y + 25 - room;
        }
}

// верхняя часть

void MainWindow::title(Box r) {
    const Look &l = p.look;
    float y = 14;
    round({r.x1 - 16, y}, 10, Icon::Remove, T(L"Закрыть"), [this] { PostMessageW(h, WM_CLOSE, 0, 0); });
    round({r.x1 - 40, y}, 10, Icon::Minus, T(L"Свернуть"), [this] { ShowWindow(h, SW_MINIMIZE); });
    bool notice = !player.message.empty(), small = l.kind == Kind::Minimal;
    float room = r.w() - 130;
    if (small) { tools(r.x1 - 58, y, 25, 11); if (notice) p.text(player.message, {r.x0 + 12, y}, 11.5f, l.accent, Side::Left, r.w() - 230); }
    else if (notice) p.text(player.message, {r.cx(), y}, 11.5f, l.accent, Side::Center, room);
    else if (!player.loaded()) p.text(T(L"Перетащите сюда музыку или видео"), {r.cx(), y}, 11.5f, l.dim, Side::Center, room);
    else p.text(l.kind == Kind::Future ? L"S O N O R A" : L"Sonora Media Player", {r.cx(), y}, 11.5f, l.dim, Side::Center, room, true);
}
float MainWindow::tools(float right, float y, float step, float r) {
    float x = right - r;
    auto one = [&](Icon i, const wstring &hint, bool lit, std::function<void()> f) { round({x, y}, r, i, hint, f, lit); x -= step; };
    one(Icon::List, T(L"Плейлист") + L" (Ctrl+1)", panel == Panel::List, [this] { toggle(Panel::List); });
    if (player.hasPicture()) one(Icon::Film, T(L"Видео") + L" (Ctrl+3)", stage.shown && (stage.mode == Stage::Video || stage.mode == Stage::WebPage), [] { stage.toggle(player.web ? Stage::WebPage : Stage::Video); });
    one(Icon::Moon, L"Ambient mode (Ctrl+5). " + T(L"Фоновые звуки") + L" (Ctrl+6)", panel == Panel::Ambient || (stage.shown && stage.mode == Stage::Ambient), [this] { toggle(Panel::Ambient); });
    one(Icon::Spark, T(L"Визуализация") + L" (Ctrl+4)", stage.shown && stage.mode == Stage::Visual, [] { stage.toggle(Stage::Visual); });
    one(Icon::Sliders, T(L"Эквалайзер") + L" (Ctrl+2)", player.eqOn || panel == Panel::Eq, [this] { toggle(Panel::Eq); });
    float gear = x;
    bool fresh = updater.state == Updater::Available;
    one(Icon::Gear, fresh ? T(L"Настройки. Вышла новая версия") : T(L"Настройки") + L" (Ctrl+,)", panel == Panel::Settings, [this] { toggle(Panel::Settings); });
    if (fresh) p.dot({gear + 7, y - 7}, 3, p.look.accent);
    return x + step - r;
}
void MainWindow::art(Box r) {
    if (coverId != player.coverId || coverGen != p.generation) {
        if (cover) cover->Release();
        cover = player.cover.w ? p.bitmap(player.cover.w, player.cover.h, player.cover.d.data(), player.cover.w * 4) : nullptr;
        coverId = player.coverId, coverGen = p.generation;
    }
    if (cover) p.cover(cover, r);
    else p.disc(r, player.current >= 0 ? player.list[player.current].name() : L"", (float)fmod(player.position() * 1.6, 2 * M_PI));
}
float MainWindow::clock(Pt right, float size) {
    const Look &l = p.look;
    double d = player.duration(), at = player.seeking >= 0 ? player.seeking : player.position();
    bool left = player.remaining && d > 0;
    wstring t = left ? L"-" + clockText(d - at) : clockText(at);
    float w = p.text(t, right, t.size() > 5 ? size * 0.82f : size, !player.loaded() ? l.idle : l.kind == Kind::Future ? l.accent : l.text, Side::Right, 1000, false, true);
    area({"time", {right.x - w - 4, right.y - size * 0.6f, right.x + 4, right.y + size * 0.6f}, T(L"Щёлкните: прошло или осталось"), [] { player.remaining = !player.remaining; player.save(); }});
    if (player.loaded()) p.text(d > 0 ? T(L"из {1}", clockText(d)) : player.busy() ? T(L"жду…") : T(L"эфир"), {right.x, right.y + size * 0.95f}, 10.5f, l.dim, Side::Right);
    return right.x - w;
}
void MainWindow::titles(Pt at, float size, float width, bool withTools) {
    const Look &l = p.look;
    wstring name = T(L"Ничего не играет"), more;
    if (player.current >= 0) {
        const Item &i = player.list[player.current];
        name = i.name();
        wstring by = !i.artist.empty() ? i.artist : isLink(i.path) ? linkHost(i.path) : ending(wide(i.path));
        if (i.artist.empty() && !isLink(i.path)) CharUpperBuffW(&by[0], (DWORD)by.size());
        more = by + L", " + T(L"{1} из {2}", std::to_wstring(player.current + 1), std::to_wstring(player.list.size()));
    } else if (!withTools) more = T(L"Перетащите сюда музыку");
    p.text(name, at, size, l.text, Side::Left, width, true);
    Area a{"title", {at.x, at.y - size * 0.7f, at.x + std::max(width, 0.f), at.y + size * 0.7f}, name};
    a.menu = [this] { popup(h, player.moreMenu(true)); };
    a.drag = [this](int phase, Pt) { if (!phase) { pressed.clear(); ReleaseCapture(); SendMessageW(h, WM_NCLBUTTONDOWN, HTCAPTION, 0); } };
    area(a);
    float y = at.y + size * 1.25f + (withTools ? 1 : 0);
    float right = withTools ? tools(at.x + width + 3, y, 20, 10) - 4 : at.x + width;
    if (withTools && p.measure(more, 11) > right - at.x) { size_t c = more.rfind(L", "); if (c != wstring::npos) more = more.substr(c + 2); }
    p.text(more, {at.x, y}, 11, l.dim, Side::Left, right - at.x);
}
void MainWindow::controls(Box row, float play) {
    Pt c = row.mid();
    bool on = player.playing();
    if (play > 0) round(c, play, on ? Icon::Pause : Icon::Play, on ? T(L"Пауза ({toggle})", T(L"пробел")) : T(L"Играть ({toggle})", T(L"пробел")), [] { player.toggle(); }, false, true);
    float near1 = play > 0 ? 34 : 14, away = near1 + 26;
    round({c.x - near1, c.y}, 13, Icon::Previous, T(L"Предыдущий ({previous})", L"P"), [] { player.previous(); });
    round({c.x + near1, c.y}, 13, Icon::Next, T(L"Следующий ({next})", L"N"), [] { player.next(true); });
    round({c.x - away, c.y}, 11, Icon::Stop, T(L"Стоп"), [] { player.stop(); });
    const wstring hint[3] = {T(L"Повтор выключен. Щёлкните: повторять весь список"), T(L"Повторяется весь список. Щёлкните: только один трек"), T(L"Повторяется один трек. Щёлкните: выключить повтор")};
    round({c.x + away, c.y}, 11, player.repeat == Repeat::One ? Icon::RepeatOne : Icon::RepeatAll, hint[(int)player.repeat], [] { player.repeat = (Repeat)(((int)player.repeat + 1) % 3); player.save(); }, player.repeat != Repeat::Off);
    round({c.x - away - 24, c.y}, 11, Icon::Shuffle, player.shuffle ? T(L"Треки идут вперемешку. Щёлкните: по порядку") : T(L"Играть вперемешку, без повторов"), [] { player.shuffle = !player.shuffle; player.save(); }, player.shuffle);
    // «…» и рядом только то, что включено
    float x = chip("more", row.x0, c.y, L"…", T(L"Скорость, отрезок A-B, закладка, таймер сна и другое"), [this] { popup(h, player.moreMenu(false)); }, player.sleepAt > 0 || player.sleepAfter);
    if (player.abFrom >= 0) x = chip("ab", x, c.y, player.abTo < 0 ? L"A-…" : L"A-B", player.abTo < 0 ? T(L"Теперь нажмите в конце отрезка") : T(L"Убрать повтор отрезка"), [] { player.pressAB(); }, true);
    if (player.speed != 1 && x + 30 < c.x - away - 30) chip("speed", x, c.y, shortNumber(player.speed) + L"×", T(L"Скорость ({slower} медленнее, {faster} быстрее)", L"[", L"]"), [this] { popup(h, player.speedMenu()); });
    volumeBar({std::max(row.x1 - 140, c.x + away + 16), c.y - 10, row.x1 - 5, c.y + 10});
}
void MainWindow::classic(Box r) {
    const Look &l = p.look;
    Box card{r.x0, 28, r.x1, 132}, in = card.inset(10, 9);
    p.fill(card, 8, l.display);
    p.outline(card, 8, l.edge);
    Box disc{in.x0, in.y0, in.x0 + 38, in.y0 + 38};
    art(disc);
    float right = std::min(clock({in.x1, in.y0 + 11}, 22), in.x1 - 62) - 12, width = right - disc.x1 - 10;
    if (l.spectrum != Spectrum::Off) {
        Box bars{right - 74, in.y0, right, disc.y1};
        p.analyzer(bars, player.meter);
        Area a{"bars", bars, T(L"Спектр. Щелчок меняет форму, правый щелчок убирает"), [] { player.setSpectrum((Spectrum)(((int)player.set.spectrum + 1) % 3)); }};
        a.menu = [this] { popup(h, player.spectrumMenu()); };
        area(a);
        width -= 82;
    }
    titles({disc.x1 + 10, in.y0 + 11}, 14.5f, width, true);
    waveBar({in.x0, disc.y1 + 11, in.x1, in.y1}, false);
    controls({r.x0, card.y1, r.x1, 178}, 17);
}
void MainWindow::future(Box r) {
    Box s{r.x0, 28, r.x1, 168};
    Pt c{s.x0 + 68, s.cy()};
    double d = player.duration(), at = player.position();
    p.reactor(c, 39, player.meter, d > 0 ? (float)std::min(at / d, 1.0) : 0, (float)at);
    bool on = player.playing();
    round(c, 23, on ? Icon::Pause : Icon::Play, on ? T(L"Пауза ({toggle})", T(L"пробел")) : T(L"Играть ({toggle})", T(L"пробел")), [] { player.toggle(); }, false, true);
    float x = c.x + 80, left = clock({s.x1, s.y0 + 22}, 25);
    titles({x, s.y0 + 22}, 15, std::min(left, s.x1 - 74) - x - 10, true);
    waveBar({x, s.y0 + 66, s.x1, s.y1 - 12}, false);
    controls({r.x0, s.y1, r.x1, 214}, 0);
}
void MainWindow::minimal(Box r) {
    const Look &l = p.look;
    Box disc{r.x0, 28, r.x0 + 40, 68};
    art(disc);
    float y = disc.cy();
    round({r.x1 - 10, y}, 11, Icon::Sliders, T(L"Повтор, скорость, таймер сна и другое"), [this] { popup(h, player.moreMenu(true)); });
    Box sound{r.x1 - 104, y - 10, r.x1 - 28, y + 10};
    volumeBar(sound);
    float play = sound.x0 - 44;
    bool on = player.playing();
    round({play, y}, 15, on ? Icon::Pause : Icon::Play, on ? T(L"Пауза ({toggle})", T(L"пробел")) : T(L"Играть ({toggle})", T(L"пробел")), [] { player.toggle(); });
    round({play - 28, y}, 12, Icon::Previous, T(L"Предыдущий ({previous})", L"P"), [] { player.previous(); });
    round({play + 28, y}, 12, Icon::Next, T(L"Следующий ({next})", L"N"), [] { player.next(true); });
    titles({disc.x1 + 10, 40}, 13, play - 46 - disc.x1 - 10, false);
    double d = player.duration(), at = player.seeking >= 0 ? player.seeking : player.position();
    float a = p.text(clockText(at), {r.x0, 83}, 10, l.dim, Side::Left, 100, false, true);
    wstring t = player.remaining && d > 0 ? L"-" + clockText(d - at) : player.loaded() && d <= 0 && !player.busy() ? T(L"эфир") : clockText(d);
    float b = p.text(t, {r.x1, 83}, 10, l.dim, Side::Right, 100, false, true);
    area({"time", {r.x1 - b - 4, 75, r.x1 + 4, 91}, T(L"Щёлкните: длительность или осталось"), [] { player.remaining = !player.remaining; player.save(); }});
    waveBar({r.x0 + a + 9, 75, r.x1 - b - 9, 91}, true);
}

// плейлист

vector<int> MainWindow::visible() const {
    vector<int> v;
    wstring q = lower(search);
    for (size_t i = 0; i < player.list.size(); i++) {
        const Item &x = player.list[i];
        if (q.empty() || lower(x.name() + L" " + x.artist).find(q) != wstring::npos) v.push_back((int)i);
    }
    return v;
}
void MainWindow::scrollbar(Box r) {
    room = r.h();
    scroll = std::min(std::max(scroll, 0.f), std::max(content - room, 0.f));
    if (content <= room) return;
    float k = std::max(room * room / content, 24.f), y = r.y0 + (room - k) * scroll / (content - room);
    p.fill({r.x1 - 5, y, r.x1 - 1, y + k}, 2, hover("bar") || pressed == "bar" ? p.look.dim : p.look.idle);
    Area a{"bar", {r.x1 - 9, r.y0, r.x1, r.y1}};
    a.drag = [this, r, k](int, Pt q) { scroll = (q.y - r.y0 - k / 2) / (r.h() - k) * (content - r.h()); };
    area(a);
}
void MainWindow::rowMenu() {
    std::set<int> which = player.marked;
    if (which.empty()) return;
    int first = *which.begin();
    vector<MenuItem> m;
    m.push_back({T(L"Играть"), [first] { player.start(first); }});
    m.push_back({T(L"Играть следующим"), [which] { for (int i : which) player.queue.push_back(player.list[i].path); player.say(T(L"«Играть следующим» ставит трек в очередь")); }});
    bool link = isLink(player.list[first].path);
    m.push_back({link ? T(L"Открыть в браузере") : T(L"Показать в папке"), [first, link] {
        if (link) return openPage(player.list[first].path);
        wstring a = L"/select,\"" + wide(player.list[first].path) + L"\"";
        ShellExecuteW(nullptr, nullptr, L"explorer.exe", a.c_str(), nullptr, SW_SHOWNORMAL);
    }});
    m.push_back({L"-"});
    m.push_back({(which.size() > 1 ? T(L"Убрать выделенные: {1}", std::to_wstring(which.size())) : T(L"Убрать из плейлиста")) + L"\tDelete", [which] { player.remove(which); }});
    popup(h, m);
}
void MainWindow::listPanel(Box r) {
    const Look &l = p.look;
    double total = 0;
    for (auto &i : player.list) total += i.duration;
    wstring name = player.list.empty() ? T(L"Плейлист") : T(L"Треков: {1}", std::to_wstring(player.list.size())) + (total > 0 ? L", " + clockText(total) : L"");
    p.text(name, {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, r.w() - 40, true);
    float y = r.y0 + 38, x = r.x1 - 10;
    struct B { const char *id; wstring t, hint; std::function<void()> f; };
    vector<B> all = {
        {"list", T(L"Список"), T(L"Сортировка, сохранение и открытие плейлистов"), [this] {
            auto by = [](std::function<bool(const Item &, const Item &)> f) { return [f] { string now = player.path(); std::stable_sort(player.list.begin(), player.list.end(), f); player.marked.clear(); for (size_t i = 0; i < player.list.size(); i++) if (player.current >= 0 && player.list[i].path == now) player.current = (int)i; player.save(); mainWindow.repaint(); }; };
            bool any = !player.list.empty();
            popup(h, {{T(L"По названию"), by([](const Item &a, const Item &b) { return lower(a.name()) < lower(b.name()); }), false, any},
                      {T(L"По исполнителю"), by([](const Item &a, const Item &b) { return lower(a.artist) < lower(b.artist); }), false, any},
                      {T(L"По длительности"), by([](const Item &a, const Item &b) { return a.duration < b.duration; }), false, any},
                      {L"-"},
                      {T(L"Открыть плейлист…"), [this] { chooseFiles(h); }},
                      {T(L"Сохранить плейлист…"), [this] {
                          wchar_t f[2048] = {};
                          T(L"Плейлист.m3u8").copy(f, 2000);
                          OPENFILENAMEW o = {sizeof o};
                          o.hwndOwner = h, o.lpstrFile = f, o.nMaxFile = 2048, o.lpstrFilter = L"M3U\0*.m3u8\0", o.lpstrDefExt = L"m3u8", o.Flags = OFN_OVERWRITEPROMPT | OFN_NOCHANGEDIR;
                          if (GetSaveFileNameW(&o)) player.savePlaylist(f);
                      }, false, any},
                      {L"-"},
                      {T(L"Убрать пропавшие файлы"), [] { std::set<int> w; for (size_t i = 0; i < player.list.size(); i++) if (!isLink(player.list[i].path) && !exists(wide(player.list[i].path))) w.insert((int)i); if (w.empty()) player.say(T(L"Все файлы на месте")); else player.remove(w); }, false, any},
                      {T(L"Очистить список"), [] { std::set<int> w; for (size_t i = 0; i < player.list.size(); i++) w.insert((int)i); player.remove(w); }, false, any}});
        }},
        {"files", T(L"Файлы"), T(L"Открыть файлы…") + L" (Ctrl+O)", [this] { chooseFiles(h); }},
        {"folder", T(L"Папка"), T(L"Открыть папку…") + L" (Ctrl+Shift+O)", [this] { chooseFolder(h); }},
        {"link", T(L"Ссылка"), T(L"Открыть скопированную ссылку: YouTube, радио, видео") + L" (Ctrl+V)", [this] { pasteLink(h); }}};
    for (auto &b : all) {
        x -= p.measure(b.t, 11.5f) + 18;
        chip(b.id, x, y, b.t, b.hint, b.f, false, false, 23);
        x -= 5;
    }
    Box find{r.x0 + 10, y - 11.5f, x - 5, y + 11.5f};
    if (find.w() > 40) {
        p.fill(find, 6, l.display);
        if (searching) p.outline(find, 6, l.accent);
        wstring t = search.empty() && !searching ? T(L"Поиск") + L", Ctrl+F" : search + (searching && fmod(now(), 1) < 0.5 ? L"|" : L"");
        p.text(t, {find.x0 + 9, y}, 11.5f, search.empty() && !searching ? l.idle.mix(l.dim, 0.5f) : l.text, Side::Left, find.w() - 16);
        area({"find", find, L"", [this] { searching = true; }});
    }
    Box body{r.x0 + 6, r.y0 + 56, r.x1 - 6, r.y1 - 6};
    if (player.list.empty()) {
        p.text(T(L"Перетащите сюда музыку"), {body.cx(), body.cy() - 12}, 14, l.text, Side::Center, body.w(), true);
        p.text(T(L"Музыка, видео, папки или плейлисты"), {body.cx(), body.cy() + 12}, 11.5f, l.dim, Side::Center, body.w());
        return;
    }
    vector<int> v = visible();
    const float R = 25;
    content = v.size() * R;
    room = body.h();
    scroll = std::min(std::max(scroll, 0.f), std::max(content - room, 0.f));
    if (v.empty()) p.text(T(L"Ничего не найдено"), body.mid(), 12, l.dim, Side::Center);
    p.clip(body);
    dropAt = -1;
    for (int k = (int)(scroll / R); k < (int)v.size() && k * R - scroll < room; k++) {
        int i = v[k];
        const Item &it = player.list[i];
        Box row{body.x0 + 4, body.y0 + k * R - scroll, body.x1 - 10, body.y0 + (k + 1) * R - scroll};
        string id = "row" + std::to_string(i);
        bool mine = i == player.current, sel = player.marked.count(i) > 0;
        if (sel) p.fill(row.inset(0, 0.5f), 5, l.raised); else if (hover(id)) p.fill(row.inset(0, 0.5f), 5, l.raised.fade(0.5f));
        Pt n{row.x0 + 16, row.cy()};
        if (mine && player.playing()) {
            for (int j = 0; j < 3; j++) { float q = 3 + 6.75f * fabsf(sinf((float)now() * (5 + j * 1.7f) + j * 2)); p.fill({n.x + (j - 1) * 4 - 1, n.y + 5 - q, n.x + (j - 1) * 4 + 1, n.y + 5}, 1, l.accent); }
        } else p.text(mine ? L"…" : std::to_wstring(i + 1), n, 10.5f, mine ? l.accent : l.dim, Side::Center);
        Color c = it.missing ? l.idle.mix(l.dim, 0.4f) : mine ? l.accent : l.text;
        wstring len = it.missing ? T(L"нет файла") : it.duration > 0 ? clockText(it.duration) : isLink(it.path) ? T(L"ссылка") : L"–";
        float w = p.text(len, {row.x1 - 10, row.cy()}, 11, mine ? l.accent : l.dim, Side::Right, 200, false, it.duration > 0 && !it.missing);
        float left = row.x0 + 34, space = row.x1 - 20 - w - left;
        float t = p.text(it.name(), {left, row.cy()}, 12.5f, c, Side::Left, space);
        if (!it.artist.empty()) p.text(it.artist, {left + t + 8, row.cy()}, 11, l.dim, Side::Left, space - t - 8);
        Area a{id, {row.x0, std::max(row.y0, body.y0), row.x1, std::min(row.y1, body.y1)}};
        a.twice = [i] { player.start(i); };
        a.menu = [this, i] { if (!player.marked.count(i)) player.marked = {i}, player.cursor = i; draw(); rowMenu(); };
        a.drag = [this, i, body, v](int phase, Pt q) {
            bool ctrl = GetKeyState(VK_CONTROL) < 0, shift = GetKeyState(VK_SHIFT) < 0;
            if (phase == 0) {
                grabbed = q, dragging = false;
                if (shift && player.cursor >= 0) { if (anchor < 0) anchor = player.cursor; player.marked.clear(); for (int j = std::min(anchor, i); j <= std::max(anchor, i); j++) player.marked.insert(j); }
                else if (ctrl) { if (!player.marked.erase(i)) player.marked.insert(i); anchor = i; }
                else { anchor = i; if (!player.marked.count(i)) player.marked = {i}; }
                player.cursor = i;
            } else if (phase == 1) { if (fabsf(q.y - grabbed.y) > 5 && search.empty()) dragging = true; if (q.y < body.y0 + 8) scroll -= 6; if (q.y > body.y1 - 8) scroll += 6; }
            else {
                int to = (int)floorf((q.y - body.y0 + scroll) / 25 + 0.5f);
                if (dragging) player.move(player.marked, std::min(std::max(to, 0), (int)player.list.size()));
                else if (!ctrl && !shift) player.marked = {i};
                dragging = false;
            }
        };
        area(a);
    }
    if (dragging && !pressed.empty()) {
        float y2 = body.y0 + floorf((mouse.y - body.y0 + scroll) / R + 0.5f) * R - scroll;
        p.fill({body.x0 + 6, y2 - 1.2f, body.x1 - 12, y2 + 1.2f}, 1, l.accent);
    }
    p.unclip();
    scrollbar(body);
}

// эквалайзер

void MainWindow::eqPanel(Box r) {
    const Look &l = p.look;
    p.text(T(L"Эквалайзер"), {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, 200, true);
    auto changed = [] { player.applyTone(); player.save(); };
    float x = chip("eqon", r.x0 + 12, r.y0 + 38, player.eqOn ? T(L"Включён") : T(L"Выключен"), T(L"Включить или выключить"), [=] { player.eqOn = !player.eqOn; changed(); }, player.eqOn, false, 23);
    wstring name = T(L"Свои настройки");
    for (auto &q : presets) if (!memcmp(q.bands, player.eq, sizeof q.bands)) name = T(q.name);
    x = chip("preset", x, r.y0 + 38, name, T(L"Готовые настройки"), [this, changed] {
        vector<MenuItem> m;
        for (auto &q : presets) m.push_back({T(q.name), [&q, changed] { memcpy(player.eq, q.bands, sizeof q.bands); player.eqOn = true; changed(); mainWindow.repaint(); }, !memcmp(q.bands, player.eq, sizeof q.bands)});
        popup(h, m);
    }, false, false, 23);
    chip("flat", x, r.y0 + 38, T(L"Сбросить"), T(L"Все ползунки в ноль"), [=] { memset(player.eq, 0, sizeof player.eq); player.eqPre = 0; changed(); }, false, false, 23);
    const wstring names[11] = {T(L"Общий"), L"31", L"62", L"125", L"250", L"500", L"1K", L"2K", L"4K", L"8K", L"16K"};
    Box g{r.x0 + 14, r.y0 + 66, r.x1 - 14, r.y1 - 28};
    float step = g.w() / 11;
    for (int i = 0; i < 11; i++) {
        float *v = i ? &player.eq[i - 1] : &player.eqPre;
        float cx = g.x0 + (i + 0.5f) * step, y = g.cy() - *v / 12 * g.h() / 2;
        string id = "band" + std::to_string(i);
        bool on = hover(id) || pressed == id;
        p.fill({cx - 2, g.y0, cx + 2, g.y1}, 2, l.idle.fade(0.7f));
        p.fill({cx - 2, std::min(y, g.cy()), cx + 2, std::max(y, g.cy())}, 2, player.eqOn ? l.accent : l.dim);
        p.dot({cx, y}, on ? 7 : 5.5f, l.text);
        p.text(names[i], {cx, g.y1 + 14}, 10.5f, l.dim, Side::Center);
        if (on) { wchar_t b[20]; swprintf(b, 20, L"%+.0f", (double)*v); p.text(b, {cx, g.y0 - 7}, 10.5f, l.text, Side::Center); }
        Area a{id, {cx - step / 2, g.y0 - 4, cx + step / 2, g.y1 + 4}};
        a.drag = [=](int, Pt q) { *v = std::min(std::max(roundf((g.cy() - q.y) / (g.h() / 2) * 12), -12.f), 12.f); player.eqOn = true; changed(); };
        a.twice = [=] { *v = 0; changed(); };
        area(a);
    }
}

// Ambient mode

void MainWindow::ambientPanel(Box r) {
    const Look &l = p.look;
    p.text(L"Ambient mode", {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, r.w() - 20, true);
    if (cardsVersion != scenes.version || cardsGen != p.generation) {
        for (auto &c : cards) if (c.second) c.second->Release();
        cards.clear();
        for (auto &c : scenes.previews) cards[c.first] = p.bitmap(c.second.w, c.second.h, c.second.d.data(), c.second.w * 4);
        cardsVersion = scenes.version, cardsGen = p.generation;
    }
    Settings &set = player.set;
    float y = r.y0 + 40, x = r.x0 + 12;
    x = chip("tabv", x, y, T(L"Видео"), T(L"Настоящая съёмка, по кругу и без стыков"), [this] { photoTab = false, scroll = 0; }, !photoTab, false, 24);
    x = chip("tabp", x, y, T(L"Фотографии"), T(L"Альбомы снимков, которые медленно сменяют друг друга"), [this] { photoTab = true, scroll = 0; }, photoTab, false, 24);
    chip("calm", x, y, T(L"Фоновые звуки"), L"Ctrl+6", [this] { open(Panel::Calm); }, nature.on, false, 24);
    y += 29, x = r.x0 + 12;
    auto next = [&](const string &id, const wstring &t, const wstring &hint, std::function<void()> f) {
        if (x > r.x0 + 12 && x + p.measure(t, 11.5f) + 18 > r.x1 - 12) x = r.x0 + 12, y += 28;
        x = chip(id, x, y, t, hint, f, false, false, 23);
    };
    if (!photoTab) next("addv", T(L"+ Своё видео…"), T(L"Любое видео с диска, тоже по кругу"), [this, &set] {
        vector<string> f = pickFiles(h, T(L"Видео"), L"*.mp4;*.m4v;*.mkv;*.mov;*.avi;*.webm;*.wmv;*.ts;*.m2ts;*.mpg;*.mpeg");
        for (auto &q : f) if (std::find(set.videos.begin(), set.videos.end(), q) == set.videos.end()) set.videos.push_back(q);
        if (f.empty()) return;
        scenes.ownPreviews();
        set.scene = ownMark + f[0];
        player.save(), stage.show(Stage::Ambient), stage.playScene();
    });
    else {
        auto add = [this, &set](const vector<string> &f) {
            if (f.empty()) return;
            for (auto &q : f) if (std::find(set.photos.begin(), set.photos.end(), q) == set.photos.end()) set.photos.push_back(q);
            if (myPhotos(true).empty()) return player.save();
            scenes.ownPreviews();
            set.scene = ownPhotos;
            player.save(), stage.show(Stage::Ambient), stage.playScene();
        };
        next("addp", T(L"+ Фото…"), T(L"Отдельные снимки, можно несколько сразу"), [this, add] { add(pickFiles(h, T(L"Фотографии"), L"*.jpg;*.jpeg;*.png;*.bmp;*.tif;*.tiff;*.gif;*.webp;*.heic")); });
        next("addf", T(L"+ Папка с фото…"), T(L"Все снимки из папки по кругу. Новые в ней появятся сами"), [this, add] { string f = pickFolder(h); if (!f.empty()) add({f}); });
        next("pace", paceName((int)set.photoPace), T(L"Как часто меняются снимки"), [this, &set] {
            vector<MenuItem> m;
            for (int q : paces) m.push_back({paceName(q), [&set, q] { set.photoPace = q; player.save(); }, (int)set.photoPace == q});
            popup(h, m);
        });
    }
    float dark = p.measure(T(L"Темнее"), 11) + 104;
    if (x + dark > r.x1 - 12) x = r.x0 + 12, y += 28;
    p.text(T(L"Темнее"), {r.x1 - 108, y}, 11, l.dim, Side::Right);
    slider("dim", {r.x1 - 100, y - 8, r.x1 - 18, y + 8}, set.dim / 0.8f, T(L"Приглушить картинку, чтобы отдыхали глаза"), [](float v) { player.set.dim = v * 0.8f; player.save(); stage.repaint(); });

    // полки
    struct Card { string id; wstring title, credit, state; bool here, own; };
    vector<std::pair<wstring, vector<Card>>> all;
    auto card = [](const Scene &s) {
        double mb = 0;
        bool have = scenes.have(s.id);
        if (!have) for (auto &f : s.missing()) mb += f.size;
        return Card{s.id, s.name(), s.credit, have ? L"" : T(L"Скачать, {1} МБ", std::to_wstring(std::max(1, (int)lround(mb / 1e6)))), have, false};
    };
    if (photoTab) {
        size_t n = myPhotos().size();
        if (n) all.push_back({T(L"Свои"), {Card{ownPhotos, T(L"Мои фотографии: {1}", std::to_wstring(n)), L"", L"", true, true}}});
        vector<Card> c;
        for (auto &s : scenes.list) if (s.album()) c.push_back(card(s));
        all.push_back({T(L"Готовые альбомы"), c});
    } else {
        vector<Card> c;
        auto mine = myVideos();
        if (mine.size() > 1) c.push_back({ownVideos, T(L"Мои видео по очереди"), L"", L"", true, true});
        for (auto &f : mine) { wstring n = fileName(f); c.push_back({ownMark + utf8(f), n.substr(0, n.rfind(L'.')), L"", L"", true, true}); }
        all.push_back({T(L"Своё видео"), c});
        for (auto &g : shelves) {
            c.clear();
            for (auto &s : scenes.list) {
                if (s.album()) continue;
                bool known = false;
                for (auto &q : shelves) known = known || (*q.first && s.group == q.first);
                if (*g.first ? s.group == g.first : !known) c.push_back(card(s));
            }
            all.push_back({T(g.second), c});
        }
    }
    Box body{r.x0 + 6, y + 17, r.x1 - 6, r.y1 - 6};
    int cols = std::max(2, (int)(body.w() / 190));
    float w = (body.w() - 12) / cols, k = w * 9 / 16 + 6;
    float top = body.y0 - scroll, start = top;
    size_t before = areas.size();
    p.clip(body);
    if (!scenes.error.empty()) p.text(scenes.error, {body.x0 + 8, top + 10}, 11, l.accent, Side::Left, body.w() - 20), top += 22;
    if (scenes.list.empty()) {
        p.text(scenes.asking ? T(L"Загружаю список сцен…") : T(L"Сцен пока нет"), {body.x0 + 8, top + 12}, 12, l.dim, Side::Left, body.w() - 20);
        if (!scenes.asking) chip("again", body.x0 + 8, top + 38, T(L"Попробовать снова"), L"", [] { scenes.refresh(true); }, false, false, 23);
        top += 54;
    }
    for (auto &shelf : all) {
        if (shelf.second.empty()) continue;
        p.text(shelf.first, {body.x0 + 4, top + 11}, 12, l.text, Side::Left, body.w() - 20, true);
        top += 24;
        for (size_t i = 0; i < shelf.second.size(); i++) {
            const Card &s = shelf.second[i];
            Box c{body.x0 + 2 + (i % cols) * w, top + (i / cols) * k, body.x0 + 2 + (i % cols + 1) * w - 6, top + (i / cols + 1) * k - 6};
            if (c.y1 < body.y0 || c.y0 > body.y1) continue;
            string id = "scene" + s.id;
            p.fill(c, 0, l.display);
            string pic = s.id;
            if (pic == ownVideos && shelf.second.size() > 1) pic = shelf.second[1].id;
            if (cards.count(pic)) p.image(cards[pic], c, hover(id) ? 1 : 0.85f);
            p.gradient({c.x0, c.y1 - 44, c.x1, c.y1}, Color(0, 0), Color(0, 0.85f), false);
            p.text(s.title, {c.x0 + 9, c.y1 - 24}, 12, Color(0xffffff), Side::Left, c.w() - 16, true);
            bool now = stage.shown && stage.mode == Stage::Ambient && set.scene == s.id, load = scenes.loading == s.id;
            wstring st = load ? T(L"Скачиваю, {1}%", std::to_wstring((int)(scenes.part * 100))) : now ? T(L"Выбрана") : s.here ? T(L"Включить") : s.state;
            p.text(st, {c.x0 + 9, c.y1 - 9}, 10.5f, now || load ? l.accent.mix(Color(0xffffff), 0.4f) : Color(0xc8c8d0), Side::Left, c.w() - 16);
            if (load) p.fill({c.x0, c.y1 - 3, c.x0 + c.w() * (float)scenes.part, c.y1}, 0, l.accent);
            if (now) p.outline(c, 0, l.accent, 2);
            Area a{id, c, load ? T(L"Скачивается. Щелчок отменит") : s.credit};
            string sid = s.id;
            bool have = s.here, own = s.own;
            a.click = [sid, have, load, &set] {
                if (load) return scenes.cancel();
                if (have) { set.scene = sid; player.save(); stage.show(Stage::Ambient); stage.playScene(); }
                else scenes.download(sid);
            };
            a.menu = [this, sid, have, own, &set] {
                popup(h, {{own ? T(L"Убрать") : T(L"Удалить с диска"), [sid, own, &set] {
                    if (set.scene == sid && stage.mode == Stage::Ambient) stage.hide();
                    if (!own) return scenes.remove(sid);
                    if (sid == ownPhotos) set.photos.clear(), myPhotos(true); // сами файлы остаются
                    else if (sid == ownVideos) set.videos.clear();
                    else set.videos.erase(std::remove(set.videos.begin(), set.videos.end(), sid.substr(ownMark.size())), set.videos.end());
                    player.save();
                }, false, have}});
            };
            area(a);
        }
        top += ceilf((float)shelf.second.size() / cols) * k + 8;
    }
    content = top - start;
    p.unclip();
    trim(before, body);
    scrollbar(body);
}
/// То, что уехало за край, не нажимается.
void MainWindow::trim(size_t from, Box body) {
    for (size_t i = from; i < areas.size(); i++) areas[i].r.y0 = std::max(areas[i].r.y0, body.y0), areas[i].r.y1 = std::min(areas[i].r.y1, body.y1);
}

// фоновые звуки

void MainWindow::calmPanel(Box r) {
    const Look &l = p.look;
    p.text(T(L"Фоновые звуки"), {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, r.w() - 60, true);
    Mix &m = nature.mix;
    auto change = [] { nature.set(true); player.save(); }; // тронули ползунок, значит хотят слышать
    float y = r.y0 + 40, x = r.x0 + 12;
    auto next = [&](const string &id, const wstring &t, const wstring &hint, bool lit, std::function<void()> f) {
        if (x > r.x0 + 12 && x + p.measure(t, 11.5f) + 18 > r.x1 - 12) x = r.x0 + 12, y += 28;
        x = chip(id, x, y, t, hint, f, lit, false, 23);
    };
    next("cpower", nature.on ? T(L"Выключить звуки") : T(L"Включить звуки"), L"", nature.on, [] { nature.set(!nature.on); });
    int at = nature.chosen(), ready = (int)natureSets.size();
    auto ownName = [](int i) { return T(L"Свои настройки") + L" " + std::to_wstring(i + 1); };
    next("cset", T(L"Набор") + L": " + (at < 0 ? L"…" : at < ready ? T(natureSets[at].name) : ownName(at - ready)), L"", false, [this, &m, at, ready, change, ownName] {
        vector<MenuItem> k;
        for (int i = 0; i < ready; i++) k.push_back({T(natureSets[i].name), [&m, i, change] { m.volumes = natureSets[i].mix.volumes, m.beat = natureSets[i].mix.beat; change(); }, at == i});
        if (!nature.own.empty()) k.push_back({L"-"});
        for (int i = 0; i < (int)nature.own.size(); i++) k.push_back({ownName(i), [&m, i, change] { double v = m.volume; m = nature.own[i]; m.volume = v; change(); }, at == ready + i});
        popup(h, k);
    });
    next("csur", T(L"Удивить меня"), T(L"Новое сочетание звуков"), false, [] { nature.surprise(); player.save(); });
    if (at >= ready) next("cdel", T(L"Удалить"), L"", false, [at, ready] { nature.own.erase(nature.own.begin() + (at - ready)); player.save(); });
    else if (at < 0 && nature.own.size() < 50) next("ckeep", T(L"Сохранить"), L"", false, [&m] { nature.own.push_back(m); player.save(); });
    next("czero", T(L"Всё в ноль"), L"", false, [&m, change] { std::fill(m.volumes.begin(), m.volumes.end(), 0); change(); });

    Box body{r.x0 + 6, y + 18, r.x1 - 6, r.y1 - 6};
    size_t before = areas.size();
    p.clip(body);
    float start = body.y0 - scroll, left = body.x0 + std::min(body.w() * 0.46f, 220.f);
    y = start + 12;
    auto row = [&](const string &id, const wstring &t, double &v, const wstring &hint, bool sound) {
        p.text(t, {left - 12, y}, 11.5f, sound && v <= 0 ? l.dim : l.text, Side::Right, left - body.x0 - 20);
        double *q = &v;
        slider(id, {left, y - 9, body.x1 - 26, y + 9}, (float)v, hint, [q, change](float k) { *q = k < 0.015f ? 0 : k; change(); });
        y += 24;
    };
    row("cvol", T(L"Общая громкость"), m.volume, L"", false);
    for (auto &g : natureGroups) {
        y += 8;
        p.text(T(g.first), {body.x0 + 8, y}, 12, l.text, Side::Left, body.w() - 20, true);
        y += 24;
        for (int i : g.second) row("cs" + std::to_string(i), T(natureNames[i]), m.volumes[i], L"", true);
    }
    y += 8;
    p.text(T(L"Характер звука"), {body.x0 + 8, y}, 12, l.text, Side::Left, body.w() - 20, true);
    y += 24;
    row("ch0", T(L"Звонкость"), m.shape[0], T(L"Влево глуше, вправо звонче"), false);
    row("ch1", T(L"Простор"), m.shape[1], T(L"Влево рядом с вами, вправо огромный зал"), false);
    row("ch2", T(L"Темп"), m.shape[2], T(L"Как часто падают капли, гремит гром и звенят колокольчики"), false);
    row("ch3", T(L"Дыхание"), m.shape[3], T(L"Звуки сами становятся то тише, то громче"), false);
    y += 6;
    const std::pair<double, const wchar_t *> beats[4] = {{2.5, L"Сон, 2,5 Гц"}, {6, L"Медитация, 6 Гц"}, {10, L"Отдых, 10 Гц"}, {16, L"Фокус, 16 Гц"}};
    wstring beat = T(L"{1} Гц", shortNumber(m.beat));
    for (auto &b : beats) if (b.first == m.beat) beat = T(b.second);
    p.text(T(L"Ритм"), {left - 12, y}, 11.5f, l.text, Side::Right, left - body.x0 - 20);
    chip("cbeat", left, y, beat, L"", [this, &m, change, beats] { vector<MenuItem> k; for (auto &b : beats) { double v = b.first; k.push_back({T(b.second), [&m, v, change] { m.beat = v; change(); }, m.beat == v}); } popup(h, k); }, false, false, 22);
    y += 27;
    p.text(T(L"Тон музыки и ритма"), {left - 12, y}, 11.5f, l.text, Side::Right, left - body.x0 - 20);
    chip("ctone", left, y, T(L"{1} Гц", shortNumber(m.tone)), L"", [this, &m, change] { vector<MenuItem> k; for (double v : {396., 417., 432., 440., 528., 639., 741., 852.}) k.push_back({T(L"{1} Гц", shortNumber(v)), [&m, v, change] { m.tone = v; change(); }, m.tone == v}); popup(h, k); }, false, false, 22);
    y += 27;
    chip("cback", left, y, T(L"Вернуть обычный характер"), L"", [&m, change] { Mix d; std::copy(d.shape, d.shape + 4, m.shape); change(); }, false, false, 22);
    y += 22;
    y += p.para(T(L"Ритм слышен только в наушниках: левому и правому уху достаются чуть разные тоны. Таймер сна в меню «…» выключает и эти звуки."), {body.x0 + 8, y}, 11, body.w() - 30, &l.dim) + 8;
    y += p.para(T(L"Для сна лучше негромко и с таймером: шум на всю ночь не нужен."), {body.x0 + 8, y}, 11, body.w() - 30, &l.dim) + 10;
    content = y - start;
    p.unclip();
    trim(before, body);
    scrollbar(body);
}

// знакомство, один раз после установки

void MainWindow::welcomePanel(Box r) {
    const Look &l = p.look;
    Box body{r.x0 + 6, r.y0 + 26, r.x1 - 6, r.y1 - 6};
    size_t before = areas.size();
    p.clip(body);
    float start = body.y0 - scroll, y = start + 4, x = body.x0 + 14, w = body.w() - 40;
    y += p.para(T(L"Добро пожаловать в Sonora"), {x, y}, 20, w, &l.text, Side::Left, true) + 4;
    y += p.para(T(L"Это обычный плеер, в котором есть ещё и тихое место."), {x, y}, 12.5f, w, &l.dim) + 14;
    auto section = [&](const wstring &name, const vector<wstring> &lines) {
        y += p.para(name, {x, y}, 13.5f, w, &l.accent, Side::Left, true) + 5;
        for (auto &t : lines) y += p.para(t, {x, y}, 12.5f, w, &l.text) + 5;
        y += 10;
    };
    section(T(L"Всё, что умеют другие плееры"), {T(L"Музыка и видео почти любых форматов: файлы, папки, плейлисты."), T(L"Интернет: YouTube, радио и прямые ссылки."), T(L"Эквалайзер, субтитры, скорость, закладки, визуализация.")});
    section(T(L"И особый Ambient mode"), {T(L"На экране остаётся одна спокойная картина: Земля с орбиты, туманности, ночное небо, вода, огонь."),
        T(L"Слушайте под неё свои альбомы или фоновые звуки: дождь, прибой, глубокий космос, хор, мягкий шум. Их двадцать шесть, и каждый настраивается."),
        T(L"Дождь, море и огонь записаны на природе, а музыка рождается прямо на вашем компьютере. Так проще сосредоточиться, отдохнуть или уснуть.")});
    float cx = x;
    y += 12;
    auto next = [&](const string &id, const wstring &t, bool lit, std::function<void()> f) {
        if (cx > x && cx + p.measure(t, 11.5f) + 18 > x + w) cx = x, y += 30;
        cx = chip(id, cx, y, t, L"", f, lit, false, 25);
    };
    next("w0", T(L"Начать"), true, [this] { panelHeight = 260; open(Panel::List); });
    next("w1", T(L"Открыть Ambient mode"), false, [this] { open(Panel::Ambient); });
    next("w2", T(L"Подсказки и клавиши"), false, [this] { open(Panel::Tips); });
    y += 24;
    content = y - start;
    p.unclip();
    trim(before, body);
    scrollbar(body);
}

// настройки

void MainWindow::settingsPanel(Box r) {
    const Look &l = p.look;
    p.text(T(L"Настройки"), {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, 200, true);
    Box body{r.x0 + 6, r.y0 + 28, r.x1 - 6, r.y1 - 6};
    p.clip(body);
    Settings &s = player.set;
    float y = body.y0 - scroll + 14, right = 118;
    float x = body.x0 + right;
    auto changed = [] { player.save(); mainWindow.fit(); stage.repaint(); };
    size_t before = areas.size();
    auto name = [&](const wstring &t) { p.text(t, {body.x0 + right - 10, y}, 11.5f, l.dim, Side::Right, right - 12); x = body.x0 + right; };
    auto pick = [&](const string &id, const wstring &t, bool on, std::function<void()> f, const wstring &hint = L"") {
        float w = p.measure(t, 11.5f) + 18;
        if (x + w > body.x1 - 14) x = body.x0 + right, y += 26;
        x = chip(id, x, y, t, hint, [=] { f(); changed(); }, on, false, 22);
    };
    auto check = [&](const string &id, const wstring &t, bool on, std::function<void()> f) {
        Box b{body.x0 + right, y - 8, body.x0 + right + 16, y + 8};
        p.fill(b, 4, on ? l.accent : l.raised);
        if (!on) p.outline(b, 4, hover(id) ? l.dim : l.edge);
        if (on) p.line({{b.x0 + 4, y}, {b.x0 + 7, y + 3.5f}, {b.x0 + 12, y - 3.5f}}, 1.8f, l.onAccent);
        p.text(t, {b.x1 + 8, y}, 12, l.text, Side::Left, body.x1 - b.x1 - 22);
        area({id, {b.x0, y - 11, body.x1 - 12, y + 11}, L"", [=] { f(); changed(); }});
        y += 25;
    };
    name(T(L"Вид"));
    pick("k0", T(L"Классический"), s.kind == Kind::Classic, [&s] { s.kind = Kind::Classic; });
    pick("k1", T(L"Футуристический"), s.kind == Kind::Future, [&s] { s.kind = Kind::Future; });
    pick("k2", T(L"Минималистический"), s.kind == Kind::Minimal, [&s] { s.kind = Kind::Minimal; });
    y += 30;
    name(T(L"Фон"));
    pick("m0", T(L"Тёмный"), s.mode == 0, [&s] { s.mode = 0; });
    pick("m1", T(L"Светлый"), s.mode == 1, [&s] { s.mode = 1; });
    pick("m2", T(L"Автоматически"), s.mode == 2, [&s] { s.mode = 2; });
    y += 30;
    name(T(L"Цвет"));
    const int own[] = {-1, 0xff8a3d, 0xe85d5d, 0xf25f9c, 0xb07cff, 0x5a9cff, 0x35c4d6, 0x4fc27a, 0xe9c46a};
    for (int c : own) {
        Pt at{x + 9, y};
        string id = "c" + std::to_string(c);
        p.dot(at, 8, c < 0 ? makeLook(s.kind, l.light, -1).accent : Color(c));
        if (s.accent == c) p.ring(at, 10.5f, 1.5f, l.text);
        area({id, Box::at(at, 22, 22), c < 0 ? T(L"Как в виде") : L"", [=, &s] { s.accent = c; changed(); }});
        x += 25;
    }
    chip("own", x + 2, y, L"…", T(L"Любой свой цвет"), [this, &s, changed] {
        static COLORREF saved[16];
        CHOOSECOLORW c = {sizeof c};
        int k = p.look.accent.hex();
        c.hwndOwner = h, c.lpCustColors = saved, c.rgbResult = RGB(k >> 16 & 255, k >> 8 & 255, k & 255), c.Flags = CC_FULLOPEN | CC_RGBINIT;
        if (ChooseColorW(&c)) { s.accent = GetRValue(c.rgbResult) << 16 | GetGValue(c.rgbResult) << 8 | GetBValue(c.rgbResult); changed(); }
    }, false, false, 22);
    y += 30;
    name(T(L"Размер"));
    for (float z : {0.8f, 1.f, 1.15f, 1.3f, 1.5f, 2.f}) pick("z" + std::to_string((int)(z * 100)), std::to_wstring((int)lroundf(z * 100)) + L" %", fabsf(s.zoom - z) < 0.01f, [&s, z] { s.zoom = z; });
    y += 30;
    name(T(L"Спектр"));
    const wstring forms[4] = {T(L"Кубики"), T(L"Столбики"), T(L"Линия"), T(L"Выключен")};
    for (int i = 0; i < 4; i++) pick("s" + std::to_string(i), forms[i], (int)s.spectrum == i, [&s, i] { s.spectrum = (Spectrum)i; });
    y += 28;
    check("rainbow", T(L"Спектр от зелёного к красному"), s.rainbow, [&s] { s.rainbow = !s.rainbow; });
    y += 5;
    name(T(L"Язык"));
    chip("lang", x, y, [&] { for (auto &q : languages) if (s.language == q.code) return wstring(q.name); return T(L"Автоматически"); }(), L"", [this, &s] {
        vector<MenuItem> m;
        auto set = [&s](string c) { return [&s, c] { s.language = c; player.say(T(L"Язык сменится после перезапуска"), 6); player.save(); }; };
        m.push_back({T(L"Автоматически"), set(""), s.language.empty()});
        for (auto &q : languages) m.push_back({q.name, set(q.code), s.language == q.code});
        popup(h, m);
    }, false, false, 22);
    y += 30;
    name(L"Ambient mode");
    chip("pace", x, y, T(L"Снимки меняются") + L": " + paceName((int)s.photoPace), T(L"Как часто меняются снимки"), [this, &s] {
        vector<MenuItem> m;
        for (int q : paces) m.push_back({paceName(q), [&s, q] { s.photoPace = q; player.save(); }, (int)s.photoPace == q});
        popup(h, m);
    }, false, false, 22);
    y += 28;
    check("greet", T(L"Приветствие при входе"), s.greeting, [&s] { s.greeting = !s.greeting; });
    check("greetv", T(L"Приветствие голосом, на английском"), s.greetingVoice, [&s] { s.greetingVoice = !s.greetingVoice; });
    y += 5;
    name(T(L"Перемотка"));
    for (int i : {5, 10, 15, 30}) pick("st" + std::to_string(i), T(L"{1} с", std::to_wstring(i)), (int)s.step == i, [&s, i] { s.step = i; }, T(L"Шаг перемотки"));
    y += 28;
    check("resume", T(L"Открывать последний трек при запуске"), s.resume, [&s] { s.resume = !s.resume; });
    check("places", T(L"Помнить место в длинных записях"), s.places, [&s] { s.places = !s.places; });
    check("auto", T(L"Сам переходить к следующему"), s.autoNext, [&s] { s.autoNext = !s.autoNext; });
    check("level", T(L"Одинаковая громкость треков"), s.leveling, [&s] { s.leveling = !s.leveling; player.applyTone(); });
    check("chip", T(L"Декодировать на видеочипе"), s.hardware, [&s] { s.hardware = !s.hardware; });
    check("full", T(L"Открывать видео сразу на весь экран"), s.autoFull, [&s] { s.autoFull = !s.autoFull; });
    check("top", T(L"Держать поверх других окон"), s.onTop, [this, &s] { s.onTop = !s.onTop; SetWindowPos(h, s.onTop ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); });
    check("hints", T(L"Подсказки при наведении мыши"), s.hints, [&s] { s.hints = !s.hints; });
    check("upd", T(L"Проверять обновления при запуске"), s.updates, [&s] { s.updates = !s.updates; });
    y += 6;
    name(T(L"О программе"));
    wstring v = L"Sonora Media Player " + wide(VERSION);
    p.text(v, {x, y}, 12, l.text, Side::Left, body.x1 - x - 10, true);
    y += 26;
    wstring st = updater.state == Updater::Checking ? T(L"Проверяю…") : updater.state == Updater::Latest ? T(L"У вас последняя версия") : updater.state == Updater::Loading ? T(L"Скачиваю, {1}%", std::to_wstring((int)(updater.part * 100))) : updater.state == Updater::Failed ? updater.error : L"";
    if (updater.state == Updater::Available) chip("install", x, y, T(L"Обновить до {1}", wide(updater.version)), L"", [] { updater.install(); }, true, false, 23);
    else if (st.empty() || updater.state == Updater::Failed || updater.state == Updater::Latest) { float q = chip("check", x, y, T(L"Проверить обновления"), L"", [] { updater.check(false); }, false, false, 23); p.text(st, {q + 4, y}, 11, l.dim, Side::Left, body.x1 - q - 14); }
    else p.text(st, {x, y}, 12, l.dim);
    y += 28;
    float q = chip("site", x, y, T(L"Исходный код на GitHub"), home.empty() ? L"" : wide(home), [] { openPage(home); }, false, false, 23);
    chip("lic", q, y, T(L"Лицензии"), L"FFmpeg, dav1d, WebView2", [] {
        wchar_t f[1024];
        GetModuleFileNameW(nullptr, f, 1024);
        wstring w = f;
        ShellExecuteW(nullptr, L"open", (w.substr(0, w.rfind(L'\\')) + L"\\Licenses.txt").c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    }, false, false, 23);
    y += 24;
    content = y - body.y0 + scroll;
    p.unclip();
    trim(before, body);
    scrollbar(body);
}

void MainWindow::tipsPanel(Box r) {
    const Look &l = p.look;
    const wstring rows[][2] = {
        {T(L"пробел"), T(L"Играть или пауза")}, {L"← →", T(L"Назад и вперёд, с Shift в шесть раз дальше")}, {L"↑ ↓", T(L"Громкость. {mute} выключает звук", L"M")},
        {L"N, P", T(L"Следующий и предыдущий")}, {L"[ ]", T(L"Медленнее и быстрее, голос не искажается")}, {L"F, Esc", T(L"Видео на весь экран")},
        {L"S", T(L"Показать или скрыть субтитры")}, {L"V", T(L"Визуализация")}, {L"Ctrl+O", T(L"Открыть файлы…")}, {L"Ctrl+Shift+O", T(L"Открыть папку…")},
        {L"Ctrl+V", T(L"Открыть скопированную ссылку: YouTube, радио, видео")},
        {L"Ctrl+1 … Ctrl+4", T(L"Плейлист, эквалайзер, видео") + L", " + T(L"Визуализация")}, {L"Ctrl+5", L"Ambient mode"}, {L"Ctrl+6", T(L"Фоновые звуки")},
        {L"Ctrl+F", T(L"Найти в плейлисте")}, {L"Delete, Ctrl+Z", T(L"Убрать из плейлиста") + L", " + T(L"Отменить")},
        {L"Ctrl+S", T(L"Снимок кадра")}, {L"Ctrl +, −", T(L"Весь плеер крупнее или мельче")}, {T(L"Правый щелчок"), T(L"Скорость, отрезок A-B, закладка, таймер сна и другое")},
        {T(L"Время"), T(L"Щёлкните: прошло или осталось")}, {T(L"Кнопка «…»"), T(L"Скорость, отрезок, закладка, спектр, таймер сна, громкость")},
        {T(L"Спектр"), T(L"Щелчок меняет форму, правый щелчок убирает. Вернуть: кнопка «…»")}};
    p.text(T(L"Подсказки и клавиши"), {r.cx(), r.y0 + 13}, 11.5f, l.dim, Side::Center, 300, true);
    Box body{r.x0 + 6, r.y0 + 28, r.x1 - 6, r.y1 - 6};
    p.clip(body);
    float y = body.y0 - scroll + 12;
    for (auto &t : rows) {
        p.text(t[0], {body.x0 + 130, y}, 12, l.accent, Side::Right, 125, true);
        p.text(t[1], {body.x0 + 142, y}, 12, l.text, Side::Left, body.w() - 160);
        y += 23;
    }
    content = y - body.y0 + scroll;
    p.unclip();
    scrollbar(body);
}

void MainWindow::paint() {
    Box all{0, 0, p.width, p.height}, top{0, 0, p.width, std::min(head(), p.height)};
    p.fill(all, 0, p.look.body);
    p.backdrop(top, (float)fmod(player.position(), 1000), player.meter.energy());
    title(top);
    Box in = top.inset(12, 0);
    if (player.set.kind == Kind::Classic) classic(in); else if (player.set.kind == Kind::Future) future(in); else minimal(in);
    if (panel != Panel::None && p.height > head() + 40) {
        Box r{0, head(), p.width, p.height};
        p.fill({10, r.y0, r.x1 - 10, r.y0 + 1}, 0, p.look.edge);
        round({14 + 4, r.y0 + 14}, 9, Icon::Remove, T(L"Закрыть"), [this] { open(Panel::None); });
        content = 0;
        if (panel == Panel::List) listPanel(r); else if (panel == Panel::Calm) calmPanel(r); else if (panel == Panel::Welcome) welcomePanel(r); else if (panel == Panel::Eq) eqPanel(r); else if (panel == Panel::Ambient) ambientPanel(r);
        else if (panel == Panel::Settings) settingsPanel(r); else tipsPanel(r);
    }
    p.outline(all, 0, p.look.edge.fade(0.8f));
}
void MainWindow::wheel(float t, Pt at) {
    if (at.y > head() && panel != Panel::None && panel != Panel::Eq) scroll -= t * 60;
    else player.setVolume(player.volume + t * 0.05f);
}
bool MainWindow::key(WPARAM vk, bool ctrl, bool shift) {
    if (panel != Panel::List || player.list.empty()) return false;
    vector<int> v = visible();
    if (vk == VK_RETURN) { if (player.cursor >= 0) player.start(player.cursor); return true; }
    if (vk == VK_DELETE) { player.remove(player.marked); return true; }
    if (ctrl && vk == 'A') { player.marked = std::set<int>(v.begin(), v.end()); return true; }
    if (vk != VK_HOME && vk != VK_END && vk != VK_PRIOR && vk != VK_NEXT && !(ctrl && (vk == VK_UP || vk == VK_DOWN))) return false;
    if (v.empty()) return true;
    int k = (int)(std::find(v.begin(), v.end(), player.cursor) - v.begin()), page = std::max(1, (int)(room / 25) - 1), n = (int)v.size();
    if (k >= n) k = 0;
    k = vk == VK_HOME ? 0 : vk == VK_END ? n - 1 : k + (vk == VK_PRIOR ? -page : vk == VK_NEXT ? page : vk == VK_UP ? -1 : 1);
    k = std::min(std::max(k, 0), n - 1);
    player.cursor = v[k];
    player.marked = {v[k]};
    float y = k * 25.f;
    if (y < scroll) scroll = y;
    if (y + 25 > scroll + room) scroll = y + 25 - room;
    return true;
}

LRESULT CALLBACK MainWindow::proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_NCCREATE) mainWindow.h = h;
    return mainWindow.handle(m, w, l);
}
LRESULT MainWindow::handle(UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_NCCALCSIZE: if (w) return 0; break; // рамки нет, рисуем сами
    case WM_NCACTIVATE: return DefWindowProcW(h, m, w, -1);
    case WM_NCHITTEST: {
        RECT r;
        GetWindowRect(h, &r);
        int x = GET_X_LPARAM(l), y = GET_Y_LPARAM(l), e = (int)(6 * scale);
        bool a = x < r.left + e, b = x >= r.right - e, c = y < r.top + (int)(4 * scale), d = y >= r.bottom - e && panel != Panel::None;
        if (d) return a ? HTBOTTOMLEFT : b ? HTBOTTOMRIGHT : HTBOTTOM;
        if (c) return HTCAPTION;
        if (a) return HTLEFT;
        if (b) return HTRIGHT;
        Pt q{(x - r.left) / scale, (y - r.top) / scale};
        return find(q) || q.y > head() + 28 ? HTCLIENT : HTCAPTION;
    }
    case WM_NCRBUTTONUP: if (w == HTCAPTION) { popup(h, player.moreMenu(true)); return 0; } break;
    case WM_GETMINMAXINFO: {
        MINMAXINFO *i = (MINMAXINFO *)l;
        i->ptMinTrackSize = {(LONG)(least() * scale), (LONG)((head() + (panel == Panel::None ? 0 : 160)) * scale)};
        if (panel == Panel::None) i->ptMaxTrackSize.y = i->ptMinTrackSize.y;
        return 0;
    }
    case WM_SIZING: case WM_SIZE:
        if (m == WM_SIZE && w != SIZE_MINIMIZED) {
            RECT r;
            GetClientRect(h, &r);
            if (r.right > 0 && GetKeyState(VK_LBUTTON) < 0) { // меняет человек, а не мы сами
                widthWanted = r.right / scale;
                if (panel != Panel::None) panelHeight = std::max(160.f, r.bottom / scale - head());
            }
            draw();
        }
        break;
    case WM_MOVE: {
        RECT r;
        GetWindowRect(h, &r);
        if (!IsIconic(h)) left = r.left, top = r.top, player.save();
        break;
    }
    case 0x02E0: { // WM_DPICHANGED: переехали на экран с другой плотностью
        RECT *r = (RECT *)l;
        SetWindowPos(h, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
        fit();
        return 0;
    }
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: { PAINTSTRUCT s; BeginPaint(h, &s); EndPaint(h, &s); draw(); return 0; }
    case WM_CHAR:
        if (searching) {
            if (w == 8) { if (!search.empty()) search.pop_back(); }
            else if (w == 22) { if (OpenClipboard(h)) { HANDLE d = GetClipboardData(CF_UNICODETEXT); if (d) { search += (const wchar_t *)GlobalLock(d); GlobalUnlock(d); if (search.size() > 200) search.resize(200); } CloseClipboard(); } }
            else if (w >= 32) search += (wchar_t)w;
            scroll = 0;
            repaint();
            return 0;
        }
        break;
    case WM_KEYDOWN: case WM_SYSKEYDOWN:
        if (searching) {
            if (w == VK_ESCAPE) { search.clear(); searching = false; repaint(); return 0; }
            if (w == VK_RETURN) { searching = false; vector<int> v = visible(); if (!v.empty()) player.start(v[0]); return 0; }
            if (!(GetKeyState(VK_CONTROL) < 0) || w == 'V') return 0;
        }
        if (m == WM_KEYDOWN && (key(w, GetKeyState(VK_CONTROL) < 0, GetKeyState(VK_SHIFT) < 0) || handleKey(w))) { repaint(); return 0; }
        break;
    case WM_SETTINGCHANGE: repaint(); break;
    case WM_CLOSE: PostQuitMessage(0); return 0;
    case WM_ENDSESSION: if (w) player.quit(); return 0;
    }
    if (mouseMessage(m, w, l)) return 0;
    extern bool common(HWND, UINT, WPARAM, LPARAM, LRESULT &);
    LRESULT out = 0;
    if (common(h, m, w, l, out)) return out;
    return DefWindowProcW(h, m, w, l);
}
