#include "app.h"

#include <dwmapi.h>
#include <shlobj.h>
#include <windowsx.h>

Stage stage;

void Stage::create() {
    if (h) return;
    WNDCLASSEXW c = {sizeof c};
    c.style = CS_DBLCLKS;
    c.lpfnWndProc = proc;
    c.hInstance = GetModuleHandleW(nullptr);
    c.hCursor = LoadCursor(nullptr, IDC_ARROW);
    c.hIcon = LoadIconW(c.hInstance, L"SONORA");
    c.lpszClassName = L"SonoraStage";
    c.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    RegisterClassExW(&c);
    RECT r;
    GetWindowRect(mainWindow.h, &r);
    MONITORINFO m = {sizeof m};
    GetMonitorInfoW(MonitorFromWindow(mainWindow.h, MONITOR_DEFAULTTONEAREST), &m);
    int w = (m.rcWork.right - m.rcWork.left) / 2, k = w * 9 / 16 + 40;
    int x = r.right + w < m.rcWork.right ? r.right + 8 : std::max((int)m.rcWork.left, (int)r.left - w - 8);
    CreateWindowExW(0, c.lpszClassName, L"Sonora Media Player", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, x, std::max(r.top, m.rcWork.top), w, k, nullptr, nullptr, c.hInstance, nullptr);
    int dark = 1;
    if (DwmSetWindowAttribute(h, 20, &dark, sizeof dark) != S_OK) DwmSetWindowAttribute(h, 19, &dark, sizeof dark);
    DragAcceptFiles(h, TRUE);
    wchar_t t[500];
    GetWindowTextW(mainWindow.h, t, 500);
    SetWindowTextW(h, t);
}
void Stage::show(Mode x) {
    create();
    if (x == WebPage && !player.web && mode != WebPage) picture.reset();
    mode = x;
    if (mode != Ambient) scene.reset();
    else {
        if (!scene && slides.empty()) playScene();
        if (!greeted && player.set.greeting) greet(true);
        if (!scene && slides.empty() && !greeting) { mainWindow.open(Panel::Ambient); return; } // сначала выбрать сцену
    }
    if (mode != Ambient) slides.clear(), slide.reset(), slideOld.reset(), greet(false);
    scale = mainWindow.scale / player.set.zoom;
    awake = now();
    if (!shown) { shown = true; ShowWindow(h, SW_SHOWNOACTIVATE); SetWindowPos(h, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); }
    if (player.web) player.web->resize();
    repaint(), mainWindow.repaint();
}
void Stage::hide() {
    if (full) setFull(false);
    shown = false;
    if (h) ShowWindow(h, SW_HIDE);
    scene.reset(), picture.reset();
    slides.clear(), slide.reset(), slideOld.reset(), slideTicket++;
    greet(false);
    frameOf = nullptr;
    mainWindow.repaint();
}
void Stage::setFull(bool on) {
    if (!h || on == full) return;
    full = on;
    DWORD style = GetWindowLongW(h, GWL_STYLE);
    if (on) {
        MONITORINFO m = {sizeof m};
        GetWindowPlacement(h, &before);
        GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m);
        SetWindowLongW(h, GWL_STYLE, (style & ~WS_OVERLAPPEDWINDOW) | WS_POPUP);
        SetWindowPos(h, HWND_TOPMOST, m.rcMonitor.left, m.rcMonitor.top, m.rcMonitor.right - m.rcMonitor.left, m.rcMonitor.bottom - m.rcMonitor.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW);
        SetForegroundWindow(h);
    } else {
        SetWindowLongW(h, GWL_STYLE, (style & ~WS_POPUP) | WS_OVERLAPPEDWINDOW);
        SetWindowPlacement(h, &before);
        SetWindowPos(h, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
    }
    awake = now();
    repaint();
}
void Stage::fitVideo() {
    if (!h || full || IsZoomed(h) || !player.deck) return;
    double w = player.deck->width, k = player.deck->height;
    if (player.deck->rotation % 180) std::swap(w, k);
    if (w < 2 || k < 2) return;
    MONITORINFO m = {sizeof m};
    GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m);
    double mw = (m.rcWork.right - m.rcWork.left) * 0.62, mh = (m.rcWork.bottom - m.rcWork.top) * 0.72;
    double z = std::min({mw / w, mh / k, (double)scale * 1.5});
    RECT r = {0, 0, (LONG)std::max(w * z, 360.0 * scale), (LONG)std::max(k * z, 200.0 * scale)}, at;
    AdjustWindowRectEx(&r, WS_OVERLAPPEDWINDOW, FALSE, 0);
    GetWindowRect(h, &at);
    int cw = r.right - r.left, ch = r.bottom - r.top;
    int x = std::max(std::min((int)at.left, (int)m.rcWork.right - cw), (int)m.rcWork.left), y = std::max(std::min((int)at.top, (int)m.rcWork.bottom - ch), (int)m.rcWork.top);
    SetWindowPos(h, nullptr, x, y, cw, ch, SWP_NOZORDER | SWP_NOACTIVATE);
}
void Stage::playScene() {
    scene.reset(), picture.reset();
    slides.clear(), slide.reset(), slideOld.reset(), slideTicket++;
    const string &id = player.set.scene;
    const Scene *s = scenes.get(id);
    wstring f = s ? s->file() : L"";
    if (id == ownPhotos) slides = myPhotos(true);
    else if (s && s->album()) slides = s->pictures();
    else if (id == ownVideos) { auto v = myVideos(); if (!v.empty()) f = v[videoAt % v.size()]; }
    else if (id.compare(0, ownMark.size(), ownMark) == 0) { f = wide(id.substr(ownMark.size())); if (!exists(f)) f.clear(); }
    if (!slides.empty()) { slideAt = 0; loadSlide(false); }
    repaint();
    if (f.empty()) return;
    DeckOptions o;
    o.silent = true, o.hardware = player.set.hardware;
    o.maxWidth = GetSystemMetrics(SM_CXSCREEN), o.maxHeight = GetSystemMetrics(SM_CYSCREEN);
    scene.reset(new Deck(utf8(f), o));
}
// фотографии

Stage::Slide::~Slide() { if (b) b->Release(); if (back) back->Release(); }
int Stage::slideWant() const {
    RECT r = {};
    GetClientRect(h, &r);
    return std::max(640, (int)(std::max(r.right, r.bottom) * 1.13));
}
/// Маленький размытый и тёмный снимок: фон для вертикальных.
static Pixels haze(const Pixels &p) {
    Pixels o;
    o.w = o.h = 24, o.d.resize(24 * 24 * 4);
    for (int y = 0; y < 24; y++) for (int x = 0; x < 24; x++) {
        int x0 = x * p.w / 24, x1 = std::max(x0 + 1, (x + 1) * p.w / 24), y0 = y * p.h / 24, y1 = std::max(y0 + 1, (y + 1) * p.h / 24);
        double s[3] = {};
        for (int j = y0; j < y1 && j < p.h; j++) for (int i = x0; i < x1 && i < p.w; i++) for (int c = 0; c < 3; c++) s[c] += p.d[((size_t)j * p.w + i) * 4 + c];
        for (int c = 0; c < 3; c++) o.d[(y * 24 + x) * 4 + c] = (uint8_t)(s[c] / ((x1 - x0) * (double)(y1 - y0)) * 0.4);
        o.d[(y * 24 + x) * 4 + 3] = 255;
    }
    return o;
}
/// `again`: тот же снимок в новом размере окна.
void Stage::loadSlide(bool again) {
    if (slides.empty()) return;
    int mine = ++slideTicket, side = slideWant(), n = slideAt;
    wstring file = slides[n % slides.size()];
    slideSide = side;
    slideNext = now() + (again ? std::max(slideNext - now(), 1.0) : 60);
    std::thread([this, mine, side, n, file, again] {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        auto s = std::make_shared<Pixels>(), z = std::make_shared<Pixels>();
        bool ok = loadImage(file, "", *s, side);
        if (ok && s->w < s->h * 1.2) *z = haze(*s);
        CoUninitialize();
        post([this, mine, n, s, z, ok, again] {
            if (mine != slideTicket) return;
            if (!again) slideNext = now() + (ok ? player.set.photoPace : 0.5); // битый снимок не задерживает
            if (!ok) return;
            std::unique_ptr<Slide> x(new Slide);
            std::swap(x->px, *s), std::swap(x->haze, *z);
            x->n = n, x->since = again && slide ? slide->since : now();
            if (!again) slideOld = std::move(slide);
            slide = std::move(x);
            repaint();
        });
    }).detach();
}
void Stage::stepPhoto(int by) {
    if (slides.size() < 2) return;
    slideAt = (slideAt + by + (int)slides.size()) % (int)slides.size();
    loadSlide(false);
}
void Stage::drawSlide(Slide &s, Box r, float opacity) {
    if (s.gen != p.generation) {
        if (s.b) s.b->Release();
        if (s.back) s.back->Release();
        s.b = p.bitmap(s.px.w, s.px.h, s.px.d.data(), s.px.w * 4);
        s.back = s.haze.w ? p.bitmap(s.haze.w, s.haze.h, s.haze.d.data(), s.haze.w * 4) : nullptr;
        s.gen = p.generation;
    }
    // каждый следующий плывёт в другую сторону
    float t = std::min((float)((now() - s.since) / (player.set.photoPace + 4)), 1.f);
    if (s.n % 3 == 1) t = 1 - t;
    float k = 1.05f + 0.07f * t, dx = (s.n % 2 ? -0.018f : 0.018f) * (2 * t - 1) * r.w(), dy = (s.n % 4 < 2 ? 0.012f : -0.012f) * (2 * t - 1) * r.h();
    Pt c{r.cx() + dx, r.cy() + dy};
    float z = s.back ? std::min(r.w() / s.px.w, r.h() / s.px.h) : std::max(r.w() / s.px.w, r.h() / s.px.h);
    if (s.back) p.image(s.back, Box::at(c, r.w() * k, r.h() * k), opacity), k = k - 0.09f;
    p.image(s.b, Box::at(c, s.px.w * z * k, s.px.h * z * k), opacity);
}

// приветствие

void Stage::greet(bool on) {
    if (on == greeting) return;
    greeting = on, greeted = greeted || on;
    greetSince = now();
    if (!on) greetHush();
    else if (player.set.greetingVoice && !player.muted && player.volume > 0) {
        SYSTEMTIME t;
        GetLocalTime(&t);
        greetVoice(t.wHour, player.volume * player.volume);
    }
    if (!on && shown && mode == Ambient && !scene && slides.empty()) { mainWindow.open(Panel::Ambient); hide(); }
    repaint();
}
void Stage::greetCard(Box r) {
    float come = std::min((float)((now() - greetSince) / 1.6), 1.f), rise = (1 - come) * (1 - come) * 46;
    float w = std::min(r.w() - 48, 560.f), x = r.cx() - w / 2;
    Color white = Color(0xf2f2f2, come), soft = Color(0xffffff, 0.68f * come);
    SYSTEMTIME t;
    GetLocalTime(&t);
    int q = t.wHour;
    struct Line { wstring s; float size, gap; Color c; bool bold; };
    vector<Line> all = {
        {q >= 5 && q < 12 ? T(L"Доброе утро") : q >= 12 && q < 18 ? T(L"Добрый день") : q >= 18 && q < 23 ? T(L"Добрый вечер") : T(L"Доброй ночи"), 32, 8, white, false},
        {T(L"Это Ambient mode"), 15, 12, white, true},
        {T(L"Место, где можно расслабиться или целиком уйти в свою задачу. Для работы, медитации, отдыха и сна."), 13.5f, 16, soft, false},
        {T(L"1. Выберите картину: видео или фотографии\n2. Включите свою музыку или фоновые звуки, их можно смешивать\n3. Разверните на весь экран и ни о чём не думайте"), 13, 22, white, false}};
    struct B { const char *id; wstring s; std::function<void()> f; };
    vector<B> buttons = {
        {"g0", T(L"Начать"), [this] { greet(false); }},
        {"g1", T(L"Выбрать картину"), [this] { greet(false); mainWindow.open(Panel::Ambient); }},
        {"g2", T(L"Фоновые звуки"), [this] { greet(false); mainWindow.open(Panel::Calm); }},
        {"g3", T(L"Больше не показывать"), [this] { player.set.greeting = false; player.save(); greet(false); }}};
    // кнопки переносятся, если не влезли в строку
    vector<vector<int>> rows(1);
    float line = 0;
    vector<float> size;
    for (size_t i = 0; i < buttons.size(); i++) {
        size.push_back(p.measure(buttons[i].s, 11.5f) + 18);
        if (line + size[i] > w && !rows.back().empty()) rows.emplace_back(), line = 0;
        rows.back().push_back((int)i), line += size[i] + 8;
    }
    float high = rows.size() * 32.f;
    for (auto &l : all) high += p.para(l.s, {0, 0}, l.size, w, nullptr, Side::Center, l.bold) + l.gap;
    float y = std::max(r.cy() - high / 2, 26.f) + rise;
    p.fill(r, 0, Color(0, 0.35f * come));
    Box card{x - 30, y - 24, x + w + 30, y + high + 20};
    p.fill(card, 20, Color(0x0d0f17, 0.9f * come));
    p.outline(card, 20, Color(0xffffff, 0.14f * come));
    area({"card", card});
    for (auto &l : all) y += p.para(l.s, {x, y}, l.size, w, &l.c, Side::Center, l.bold) + l.gap;
    Look keep = p.look;
    p.look = makeLook(Kind::Classic, false, player.set.accent);
    for (auto &row : rows) {
        float wide = -8;
        for (int i : row) wide += size[i] + 8;
        float bx = r.cx() - wide / 2;
        for (int i : row) chip(buttons[i].id, bx, y + 13, buttons[i].s, L"", buttons[i].f, i == 0, false, 26), bx += size[i] + 8;
        y += 32;
    }
    p.look = keep;
}

void Stage::tick() {
    if (!shown || !h || IsIconic(h)) return;
    if (scene && scene->state == Deck::Ready && scene->ended()) {
        if (player.set.scene == ownVideos && myVideos().size() > 1) videoAt++, playScene();
        else scene->seek(0);
    }
    if (scene && scene->state == Deck::Failed && player.set.scene == ownVideos && now() - drawnAt > 0.5) videoAt++, playScene(); // испорченный файл пропускаем
    if (!slides.empty()) {
        if (now() > slideNext) {
            if (player.set.scene == ownPhotos) { // в папке могли появиться новые снимки
                wstring at = slides[slideAt % slides.size()];
                auto &fresh = myPhotos();
                if (!fresh.empty() && fresh != slides) { slides = fresh; auto k = std::find(slides.begin(), slides.end(), at); slideAt = k == slides.end() ? 0 : (int)(k - slides.begin()); }
            }
            if (slides.size() > 1) stepPhoto(1); else slideNext = now() + player.set.photoPace;
        } else if (slide && abs(slideWant() - slideSide) > slideSide / 5 && slideNext - now() > 1) loadSlide(true);
        if (now() - drawnAt > 1 / 31.0) stale = true;
    }
    if (greeting && now() - greetSince < 1.8 && now() - drawnAt > 1 / 62.0) stale = true;
    std::shared_ptr<Picture> fresh;
    if (mode == Video && player.deck) fresh = player.deck->picture();
    if (mode == Ambient && scene) fresh = scene->picture();
    if (fresh && fresh != picture) picture = fresh, stale = true;
    if (mode == Visual && now() - drawnAt > 1 / 62.0) stale = true;
    bool idle = now() - awake > 2.2;
    static bool was = false;
    if (idle != was) was = idle, stale = true;
    if (!idle && now() - drawnAt > 0.1) stale = true;
    POINT q;
    if (full && idle && mode != WebPage && GetCursorPos(&q) && WindowFromPoint(q) == h) SetCursor(nullptr);
}
void Stage::snapshot() {
    std::shared_ptr<Picture> f = picture;
    if (!shown || !f) return player.say(T(L"Сейчас нет видео"));
    wchar_t p2[MAX_PATH] = L"";
    SHGetFolderPathW(nullptr, CSIDL_MYPICTURES, nullptr, 0, p2);
    SYSTEMTIME t;
    GetLocalTime(&t);
    wchar_t n[80];
    swprintf(n, 80, L"\\Sonora %04d-%02d-%02d %02d-%02d-%02d.png", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
    player.say(savePng(wstring(p2) + n, f->w, f->h, f->px, f->stride) ? T(L"Снимок сохранён") : T(L"Снимок не сохранился"));
}
void Stage::put(const std::shared_ptr<Picture> &f, const void *owner) {
    if (!f) return;
    if (!frame || frameGen != p.generation || frameW != f->w || frameH != f->h) {
        if (frame) frame->Release();
        frame = p.bitmap(f->w, f->h, f->px, f->stride);
        frameW = f->w, frameH = f->h, frameGen = p.generation;
    } else if (frameId != f->id || frameOf != owner) frame->CopyFromMemory(nullptr, f->px, f->stride);
    frameId = f->id, frameOf = owner;
}

static wstring visualName(int i) { const wchar_t *n[] = {L"Спектр", L"Волна", L"Кольцо", L"Тоннель", L"Звёзды", L"Сияние"}; return T(n[i]); }
void Stage::visual(Box r) {
    Look l = makeLook(Kind::Future, false, player.set.accent);
    const Meter &m = player.meter;
    float e = m.energy(), W = r.w(), H = r.h(), t = (float)fmod(now(), 10000), dt = (float)std::min(now() - last, 0.1);
    const float pi = (float)M_PI;
    last = now();
    float bass = (m.bars[0] + m.bars[1] + m.bars[2]) / 3;
    travel += dt * (0.15f + bass * 0.9f);
    p.fill(r, 0, Color(0x05060f));
    Pt c = r.mid();
    auto band = [&](float q) { q = std::min(std::max(q, 0.f), 1.f) * (kBands - 1); int i = std::min((int)q, kBands - 2); return m.bars[i] + (m.bars[i + 1] - m.bars[i]) * (q - i); };
    auto hot = [&](float q) { bool keep = p.look.rainbow; p.look.rainbow = true; Color k = p.heat(q); p.look.rainbow = keep; return k; };
    switch (player.set.visual) {
    case 0: {
        int n = 48;
        float w = W * 0.9f / n, base = H * 0.72f;
        p.glow({c.x, base}, W * 0.5f, l.accent, 0.05f + e * 0.2f);
        for (int i = 0; i < n; i++) {
            float v = band((float)i / (n - 1)), x = W * 0.05f + i * w, k = std::max(v * H * 0.6f, 2.f);
            for (int s = 0; s < 24; s++) { // снизу зелёный, сверху красный
                float y0 = H * 0.6f / 24 * s;
                if (y0 > k) break;
                p.fill({x, base - y0 - H * 0.6f / 24 + 2, x + w * 0.72f, base - y0}, 1, hot(s / 23.f));
            }
            p.gradient({x, base + 4, x + w * 0.72f, base + 4 + k * 0.35f}, hot(0).fade(0.25f), hot(0).fade(0), false);
        }
        break;
    }
    case 1: {
        float s[2048] = {};
        if (player.deck) player.deck->samples(s, 2048);
        int from = 0;
        for (int i = 1; i < 700; i++) if (s[i - 1] <= 0 && s[i] > 0) { from = i; break; }
        for (int layer = 2; layer >= 0; layer--) {
            vector<Pt> v;
            int n = 260;
            for (int i = 0; i <= n; i++) {
                float q = (float)i / n, edge = sinf(q * pi);
                v.push_back({W * q, c.y + s[from + i * 5] * H * 0.42f * edge * (1 + layer * 0.25f) * (layer == 1 ? -1 : 1)});
            }
            p.line(v, layer ? 1.5f : 3, layer ? l.second.fade(0.35f) : l.accent);
            if (!layer) p.line(v, 9, l.accent.fade(0.14f));
        }
        break;
    }
    case 2: {
        float R = std::min(W, H) * (0.2f + bass * 0.05f);
        p.glow(c, R * 2.4f, l.accent, 0.06f + e * 0.3f);
        int n = 96;
        for (int i = 0; i < n; i++) {
            float a = 2 * pi * i / n + t * 0.1f, q = fabsf(2.f * i / n - 1), k = 3 + band(q) * R * 1.25f;
            p.line({{c.x + cosf(a) * R, c.y + sinf(a) * R}, {c.x + cosf(a) * (R + k), c.y + sinf(a) * (R + k)}}, std::max(2.f, R * 0.035f), l.second.mix(l.accent, q));
        }
        p.ring(c, R - 5, 1.5f, l.accent.fade(0.6f));
        break;
    }
    case 3: {
        int n = 22;
        for (int i = 0; i < n; i++) {
            float z = fmodf((float)i / n + travel * 0.35f, 1), k = z * z, R = k * hypotf(W, H) * 0.62f, turn = t * 0.15f + z * 2.4f;
            vector<Pt> v;
            float sway = (1 - z) * std::min(W, H) * 0.08f;
            Pt o{c.x + sinf(t * 0.4f) * sway, c.y + cosf(t * 0.31f) * sway};
            for (int j = 0; j < 6; j++) { float a = turn + j * pi / 3; v.push_back({o.x + cosf(a) * R, o.y + sinf(a) * R}); }
            p.line(v, 1 + k * 7 * (0.5f + e), l.second.mix(l.accent, z).fade(std::min(z * 1.6f, 1.f) * (0.35f + band(1 - z) * 0.65f)), true);
        }
        break;
    }
    case 4: {
        for (int i = 0; i < 380; i++) {
            float a = i * 2.39996f, away = 0.12f + fmodf(i * 0.61803f, 1), z = 1 - fmodf(fmodf(i * 0.7548f, 1) + travel * 0.22f, 1);
            float x = c.x + cosf(a) * away * W * 0.12f / z, y = c.y + sinf(a) * away * W * 0.12f / z;
            if (x < -9 || y < -9 || x > W + 9 || y > H + 9) continue;
            p.dot({x, y}, std::min(0.5f + (1 - z) * 2.4f * (1 + bass), 5.f), Color(i % 7 ? 0xffffff : l.accent.hex(), (1 - z)));
        }
        break;
    }
    case 5: {
        for (int k = 0; k < 4; k++) {
            Color q = k % 2 ? l.second : l.accent.mix(Color(0x35ffa0), k * 0.25f);
            vector<Pt> v;
            int n = 160;
            for (int i = 0; i <= n; i++) {
                float x = roundf(W * scale * i / n) / (W * scale); // по целым точкам экрана, без швов
                v.push_back({W * x, H * (0.28f + k * 0.13f) + sinf(x * 5 + t * (0.25f + k * 0.07f) + k) * H * 0.07f - band(fabsf(x * 2 - 1)) * H * 0.2f});
            }
            float high = H * 0.34f;
            for (int i = 0; i < n; i++) p.gradient({v[i].x, (v[i].y + v[i + 1].y) / 2, v[i + 1].x, v[i].y + high}, q.fade(0.16f + e * 0.4f), q.fade(0), false);
            p.line(v, 1.6f, q.fade(0.5f + e * 0.5f));
        }
        for (int k = 0; k < 6; k++) {
            float y = H * (0.86f + k * 0.03f);
            p.fill({0, y, W, H}, 0, Color(0x02030a, 0.4f));
        }
        break;
    }
    }
    if (now() - awake < 2.2) p.text(visualName(player.set.visual), {c.x, H - 22}, 13, Color(0xffffff, 0.8f), Side::Center);
}
void Stage::bar() {
    // кнопки поверх картинки: тёмная полоса внизу
    Look keep = p.look;
    Look l = makeLook(keep.kind == Kind::Minimal ? Kind::Classic : keep.kind, false, player.set.accent);
    p.look = l;
    Box r{0, p.height - 58, p.width, p.height};
    p.gradient({0, p.height - 110, p.width, p.height}, Color(0, 0), Color(0, 0.8f), false);
    area({"panel", r});
    bool on = player.playing();
    float y = r.y1 - 19;
    round({24, y}, 13, on ? Icon::Pause : Icon::Play, on ? T(L"Пауза ({toggle})", T(L"пробел")) : T(L"Играть ({toggle})", T(L"пробел")), [] { player.toggle(); });
    float x = 46;
    x += p.text(clockText(player.seeking >= 0 ? player.seeking : player.position()), {x, y}, 11.5f, l.text, Side::Left, 100, false, true);
    wstring whole = player.duration() > 0 ? clockText(player.duration()) : T(L"эфир");
    p.text(L" / " + whole, {x, y}, 11.5f, l.dim, Side::Left, 100, false, true);
    waveBar({16, r.y0 + 4, p.width - 16, r.y0 + 22}, true);
    round({p.width - 24, y}, 13, full ? Icon::Shrink : Icon::Expand, full ? T(L"Обычный размер") + L" (Esc)" : T(L"На весь экран") + L" (F)", [this] { setFull(!full); });
    round({p.width - 54, y}, 13, Icon::Sliders, T(L"Меню видео"), [this] { menu(); });
    if (p.width > 420) volumeBar({p.width - 190, y - 10, p.width - 80, y + 10});
    p.look = keep;
}
void Stage::menu() {
    vector<MenuItem> m;
    if (mode == Visual) for (int i = 0; i < 6; i++) m.push_back({visualName(i), [i, this] { player.set.visual = i; player.save(); awake = now(); }, player.set.visual == i});
    else if (mode == Ambient) {
        if (photo()) {
            m.push_back({T(L"Следующий снимок"), [this] { stepPhoto(1); }});
            MenuItem a{T(L"Как часто меняются снимки")};
            for (int s : paces) a.sub.push_back({paceName(s), [s, this] { player.set.photoPace = s; slideNext = now() + s; player.save(); }, (int)player.set.photoPace == s});
            m.push_back(a);
            m.push_back({L"-"});
        }
        for (auto &s : scenes.list) if (scenes.have(s.id)) { string id = s.id; m.push_back({s.name(), [id, this] { player.set.scene = id; player.save(); playScene(); }, player.set.scene == id}); }
        if (myVideos().size() > 1) m.push_back({T(L"Мои видео по очереди"), [this] { player.set.scene = ownVideos; player.save(); playScene(); }, player.set.scene == ownVideos});
        if (!myPhotos().empty()) m.push_back({T(L"Мои фотографии"), [this] { player.set.scene = ownPhotos; player.save(); playScene(); }, player.set.scene == ownPhotos});
        m.push_back({T(L"Все сцены") + L"…", [] { mainWindow.open(Panel::Ambient); }});
        m.push_back({T(L"Фоновые звуки…"), [] { mainWindow.open(Panel::Calm); }, nature.on});
    } else {
        m = player.trackMenu();
        m.push_back({T(L"Скорость"), nullptr, false, true, player.speedMenu()});
        m.push_back({T(L"Снимок кадра") + L"\tCtrl+S", [this] { snapshot(); }});
    }
    m.push_back({L"-"});
    m.push_back({player.playing() ? T(L"Пауза") : T(L"Играть"), [] { player.toggle(); }});
    m.push_back({full ? T(L"Обычный размер") + L"\tEsc" : T(L"На весь экран") + L"\tF", [this] { setFull(!full); }});
    m.push_back({T(L"Закрыть окно"), [this] { hide(); }});
    popup(h, m);
}
void Stage::paint() {
    Box r{0, 0, p.width, p.height};
    p.fill(r, 0, Color(0));
    Area all{"all", r};
    all.twice = [this] { setFull(!full); };
    all.menu = [this] { menu(); };
    if (mode == Visual) all.click = [this] { player.set.visual = (player.set.visual + 1) % 6; player.save(); awake = now(); };
    area(all);
    bool idle = now() - awake > 2.2;
    if (mode == Visual) return visual(r);
    if (mode == WebPage) return;
    if (picture) {
        bool amb = mode == Ambient;
        Deck *d = amb ? scene.get() : player.deck.get();
        put(picture, d);
        float w = d && d->state == Deck::Ready ? (float)d->width : picture->w, k = d && d->state == Deck::Ready ? (float)d->height : picture->h;
        int turn = d ? d->rotation : 0;
        if (turn % 180) std::swap(w, k);
        float z = amb ? std::max(r.w() / w, r.h() / k) : std::min(r.w() / w, r.h() / k); // сцена заполняет экран
        p.image(frame, Box::at(r.mid(), w * z, k * z), 1, turn);
        if (amb && player.set.dim > 0) p.fill(r, 0, Color(0, player.set.dim));
    }
    if (mode == Ambient && slide) {
        float come = std::min((float)((now() - slide->since) / (slideOld ? 3 : 1.2)), 1.f);
        if (come < 1 && slideOld) drawSlide(*slideOld, r, 1); else slideOld.reset();
        drawSlide(*slide, r, come * come * (3 - 2 * come));
        if (player.set.dim > 0) p.fill(r, 0, Color(0, player.set.dim));
    }
    if (mode == Ambient && greeting) return greetCard(r);
    if (mode == Ambient) {
        if (!idle && player.current >= 0) p.text(player.list[player.current].name(), {24, r.y1 - 28}, 14, Color(0xffffff, 0.75f), Side::Left, r.w() - 48, true);
        return;
    }
    wstring t = player.subtitleText();
    bool panel = !idle || !player.playing() || !pressed.empty();
    if (!t.empty()) p.block(t, {r.cx(), r.y1 - (panel ? 70 : std::max(18.f, r.h() * 0.05f))}, std::max(15.f, std::min(r.h() * 0.05f, 46.f)), Color(0xffffff), r.w() * 0.9f, true);
    if (panel) bar();
    if (!player.message.empty()) {
        float w = p.measure(player.message, 13) + 24;
        p.fill({r.cx() - w / 2, 16, r.cx() + w / 2, 42}, 8, Color(0, 0.6f));
        p.text(player.message, {r.cx(), 29}, 13, Color(0xffffff), Side::Center);
    }
}

LRESULT CALLBACK Stage::proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_NCCREATE) stage.h = h;
    return stage.handle(m, w, l);
}
bool common(HWND h, UINT m, WPARAM w, LPARAM l, LRESULT &out);
LRESULT Stage::handle(UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_ERASEBKGND: if (mode != WebPage) return 1; break;
    case WM_PAINT: { PAINTSTRUCT s; BeginPaint(h, &s); EndPaint(h, &s); draw(); return 0; }
    case WM_SIZE: if (player.web) player.web->resize(); draw(); return 0;
    case WM_GETMINMAXINFO: ((MINMAXINFO *)l)->ptMinTrackSize = {(LONG)(300 * scale), (LONG)(200 * scale)}; return 0;
    case 0x02E0: { RECT *r = (RECT *)l; scale = LOWORD(w) / 96.f; SetWindowPos(h, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE); return 0; }
    case WM_SETCURSOR: if (LOWORD(l) == HTCLIENT && full && now() - awake > 2.2 && mode != WebPage) { SetCursor(nullptr); return 1; } break;
    case WM_KEYDOWN: if (handleKey(w)) return 0; break;
    case WM_CLOSE:
        if (mode == WebPage || mode == Video) { if (player.web || (player.deck && player.deck->video)) player.stop(); }
        hide();
        return 0;
    }
    if (mouseMessage(m, w, l)) return 0;
    LRESULT out = 0;
    if (common(h, m, w, l, out)) return out;
    return DefWindowProcW(h, m, w, l);
}
