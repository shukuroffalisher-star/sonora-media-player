#include "app.h"
#include <windowsx.h>

const Area *View::find(Pt at, bool menu) const {
    for (size_t i = areas.size(); i-- > 0;) if (areas[i].r.has(at) && (!menu || areas[i].menu)) return &areas[i];
    return nullptr;
}
void View::draw() {
    if (!h || IsIconic(h)) return;
    stale = false;
    drawnAt = now();
    p.look = currentLook(player.set);
    if (!p.begin(h, scale)) return;
    areas.clear();
    paint();
    hintBubble();
    p.end();
    cost += now() - drawnAt, draws++;
    rescan();
}
void View::rescan() {
    const Area *a = find(mouse);
    string id = a ? a->id : "";
    if (id != over) over = id, overSince = now(), stale = true;
}
void View::hintBubble() {
    if (!player.set.hints || over.empty() || !pressed.empty() || now() - overSince < 0.7) return;
    const Area *a = nullptr;
    for (auto &x : areas) if (x.id == over) a = &x;
    if (!a || a->hint.empty()) return;
    float w = std::min(p.measure(a->hint, 11.5f) + 18, p.width - 8), k = 22;
    float x = std::min(std::max(a->r.cx() - w / 2, 4.f), p.width - w - 4);
    float y = a->r.y1 + 6 + k < p.height ? a->r.y1 + 6 : a->r.y0 - k - 6;
    if (a->r.h() > 60) y = std::min(mouse.y + 20, p.height - k - 4);
    Box b{x, y, x + w, y + k};
    p.fill(b, 6, p.look.hover);
    p.outline(b, 6, p.look.edge);
    p.text(a->hint, {x + 9, b.cy()}, 11.5f, p.look.text, Side::Left, w - 16);
}
bool View::mouseMessage(UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_MOUSEMOVE: {
        TRACKMOUSEEVENT t = {sizeof t, TME_LEAVE, h, 0};
        TrackMouseEvent(&t);
        Pt q = point(l);
        if (q.x == mouse.x && q.y == mouse.y) return true;
        mouse = q;
        movedAt = now();
        moved();
        if (!pressed.empty()) {
            for (auto &a : areas) if (a.id == pressed && a.drag) { auto f = a.drag; f(1, q); break; }
            stale = true;
        } else { rescan(); if (over == "wave") stale = true; }
        return true;
    }
    case WM_MOUSELEAVE: mouse = {-1, -1}; if (pressed.empty()) rescan(); stale = true; return true;
    case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: {
        mouse = point(l);
        SetFocus(h);
        const Area *a = find(mouse);
        if (!a) return false;
        if (m == WM_LBUTTONDBLCLK && a->twice) { auto f = a->twice; pressed.clear(); f(); stale = true; return true; }
        pressed = a->id;
        SetCapture(h);
        if (a->drag) { auto f = a->drag; f(0, mouse); }
        stale = true;
        return true;
    }
    case WM_LBUTTONUP: {
        if (pressed.empty()) return false;
        mouse = point(l);
        string id = pressed;
        pressed.clear();
        ReleaseCapture();
        std::function<void()> click;
        std::function<void(int, Pt)> drag;
        for (auto &a : areas) if (a.id == id) { drag = a.drag; if (a.r.has(mouse)) click = a.click; }
        if (drag) drag(2, mouse);
        if (click) click();
        stale = true;
        return true;
    }
    case WM_CAPTURECHANGED: if (!pressed.empty()) pressed.clear(), stale = true; return true;
    case WM_RBUTTONUP: {
        mouse = point(l);
        const Area *a = find(mouse, true);
        if (a) { auto f = a->menu; f(); stale = true; }
        return true;
    }
    case WM_MOUSEWHEEL: {
        POINT q = {GET_X_LPARAM(l), GET_Y_LPARAM(l)};
        ScreenToClient(h, &q);
        wheel((short)HIWORD(w) / 120.f, {q.x / scale, q.y / scale});
        stale = true;
        return true;
    }
    }
    return false;
}

void View::round(Pt c, float r, Icon i, const wstring &hint, std::function<void()> click, bool lit, bool primary) {
    string id = "r" + std::to_string((int)i) + "." + std::to_string((int)c.x);
    // «играть» и «пауза» одна и та же кнопка
    if (i == Icon::Play || i == Icon::Pause) id = "play" + std::to_string((int)r);
    const Look &l = p.look;
    bool on = hover(id), down = on && pressed == id;
    float s = down ? r * 0.94f : r;
    Color k;
    if (primary && l.kind == Kind::Future) {
        p.glow(c, s * 1.5f, l.accent, on ? 0.2f : 0.1f);
        p.dot(c, s, l.display);
        p.ring(c, s, 1.8f, l.accent);
        k = on ? l.accent.mix(l.text, 0.6f) : l.accent;
    } else if (primary) {
        p.dot(c, s + 2.5f, l.display);
        p.dot(c, s, on ? l.accent.mix(l.light ? Color(0) : Color(0xffffff), 0.14f) : l.accent);
        k = l.onAccent;
    } else {
        if (on) p.dot(c, s, l.hover);
        k = lit ? l.accent : on ? l.text : l.dim.mix(l.text, 0.5f);
    }
    p.icon(i, c, s * (primary ? 0.38f : r > 12 ? 0.42f : 0.46f), k);
    area({id, Box::at(c, r * 2, r * 2), hint, click});
}
float View::chip(const string &id, float x, float y, const wstring &text, const wstring &hint, std::function<void()> click, bool lit, bool menu, float h) {
    const Look &l = p.look;
    float w = p.measure(text, 11.5f) + 18;
    Box b{x, y - h / 2, x + w, y + h / 2};
    p.fill(b, l.kind == Kind::Future ? 3 : 6, lit ? l.accent : hover(id) ? l.hover : l.raised);
    if (l.kind == Kind::Future && !lit) p.outline(b, 3, l.edge);
    p.text(text, b.mid(), 11.5f, lit ? l.onAccent : l.text, Side::Center);
    area({id, b, hint, click});
    return b.x1 + 5;
}
void View::slider(const string &id, Box r, float v, const wstring &hint, std::function<void(float)> set, std::function<void()> reset) {
    const Look &l = p.look;
    Box g{r.x0, r.cy() - 1.5f, r.x1, r.cy() + 1.5f};
    float x = r.x0 + r.w() * std::min(std::max(v, 0.f), 1.f);
    p.fill(g, 2, l.idle);
    p.fill({g.x0, g.y0, x, g.y1}, 2, l.accent);
    p.dot({x, r.cy()}, hover(id) || pressed == id ? 6.5f : 5, l.text);
    Area a{id, r.inset(-6, 0), hint};
    a.drag = [=](int phase, Pt q) { set(std::min(std::max((q.x - r.x0) / r.w(), 0.f), 1.f)); };
    a.twice = reset;
    area(a);
}
void View::volumeBar(Box r) {
    const Look &l = p.look;
    float v = player.muted ? 0 : player.volume;
    round({r.x0 + 9, r.cy()}, 11, v > 0 ? Icon::Speaker : Icon::Muted, T(L"Выключить звук ({mute})", L"M"), [] { handleKey('M'); });
    Box g{r.x0 + 27, r.y0, r.x1, r.y1};
    Box line{g.x0, g.cy() - 1.5f, g.x1, g.cy() + 1.5f};
    float x = g.x0 + g.w() * v;
    p.fill(line, 2, l.idle);
    p.fill({line.x0, line.y0, x, line.y1}, 2, l.kind == Kind::Future ? l.accent : l.text);
    p.dot({x, g.cy()}, hover("volume") || pressed == "volume" ? 5.5f : 4.5f, l.text);
    Area a{"volume", g.inset(-5, 0), T(L"Громкость {1}%", std::to_wstring((int)lroundf(v * 100)))};
    a.drag = [g](int, Pt q) { player.setVolume((q.x - g.x0) / g.w()); };
    area(a);
}
void View::waveBar(Box r, bool slim) {
    const Look &l = p.look;
    double d = player.duration();
    bool on = d > 0;
    double at = player.seeking >= 0 ? player.seeking : player.position();
    auto x = [&](double t) { return r.x0 + r.w() * (float)std::min(std::max(t / std::max(d, 0.001), 0.0), 1.0); };
    auto time = [=](float q) { return std::min(std::max((q - r.x0) / r.w(), 0.f), 1.f) * d; };
    if (on) {
        Area a{"wave", {r.x0, r.y0 - 2, r.x1, r.y1 + 2}};
        a.drag = [=](int phase, Pt q) { // перематываем, когда отпустили
            player.seeking = phase == 2 ? -1 : time(q.x);
            if (phase == 2) player.seek(time(q.x));
        };
        area(a);
        if (player.abFrom >= 0) {
            float a0 = x(player.abFrom), a1 = x(player.abTo >= 0 ? player.abTo : std::max(at, player.abFrom));
            p.fill({a0, r.y0, a1, r.y1}, 3, l.accent.fade(0.16f));
        }
    }
    bool over = on && hover("wave");
    float here = x(at);
    if (slim) {
        Box g{r.x0, r.cy() - 1.5f, r.x1, r.cy() + 1.5f};
        p.fill(g, 2, l.idle);
        if (on) p.fill({g.x0, g.y0, here, g.y1}, 2, l.accent);
    } else {
        int n = (int)(r.w() / 4);
        vector<float> v = resample(player.levels, n);
        for (int i = 0; i < n; i++) {
            float c = r.x0 + i * 4 + 1.2f, h = std::max(v[i] * (r.h() - 4), 2.f);
            p.fill(Box::at({c, r.cy()}, 2.4f, h), 1.2f, on && c <= here ? l.accent.mix(l.second, (c - r.x0) / r.w()) : over && c <= mouse.x ? l.dim : l.idle);
        }
    }
    if (!on) return;
    for (int i = 0; i < 2; i++) {
        double t = i ? player.abTo : player.abFrom;
        if (t < 0) continue;
        p.fill({x(t) - 0.75f, r.y0, x(t) + 0.75f, r.y1}, 0, l.accent);
        Box b = Box::at({x(t), r.y0 - 4}, 12, 11);
        p.fill(b, 4, l.accent);
        p.text(i ? L"B" : L"A", b.mid(), 8.5f, l.onAccent, Side::Center, 100, true);
    }
    if (slim) p.dot({here, r.cy()}, over || pressed == "wave" ? 5.5f : 4, l.text);
    else p.fill({here - 0.75f, r.y0, here + 0.75f, r.y1}, 0, l.text);
    auto k = player.marks.find(player.path());
    if (k != player.marks.end())
        for (size_t i = 0; i < k->second.size(); i++) {
            double t = k->second[i];
            Pt c{x(t), r.y1 + 3};
            string id = "flag" + std::to_string(i);
            float s = hover(id) ? 1 : 0.75f;
            p.shape({{c.x, c.y - 6 * s}, {c.x + 5 * s, c.y + 3 * s}, {c.x - 5 * s, c.y + 3 * s}}, hover(id) ? l.accent : l.text);
            Area a{id, Box::at(c, 14, 12), T(L"Закладка {1}. Правый щелчок удаляет", clockText(t)), [t] { player.seek(t); }};
            HWND w = h;
            a.menu = [t, w] { popup(w, {{T(L"Удалить закладку {1}", clockText(t)), [t] { auto &v = player.marks[player.path()]; v.erase(std::remove(v.begin(), v.end(), t), v.end()); player.save(); mainWindow.repaint(); }}}); };
            area(a);
        }
    if (over || pressed == "wave") {
        wstring t = clockText(time(mouse.x));
        float w = t.size() * 6.6f + 8;
        Box b = Box::at({std::min(std::max(mouse.x, r.x0 + w / 2), r.x1 - w / 2), r.y0 - 6}, w, 15);
        p.fill(b, 5, l.hover);
        p.text(t, b.mid(), 10.5f, l.text, Side::Center, 200, false, true);
    }
}
