#include "paint.h"

#include <shlobj.h>

#include <initguid.h>
#include <wincodec.h>

template <class T> static void drop1(T *&p) { if (p) p->Release(); p = nullptr; }
static ID2D1Factory *factory() {
    static ID2D1Factory *f = [] {
        ID2D1Factory *x = nullptr;
        D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory), nullptr, (void **)&x);
        return x;
    }();
    return f;
}
static IDWriteFactory *writer() {
    static IDWriteFactory *f = [] {
        IDWriteFactory *x = nullptr;
        DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), (IUnknown **)&x);
        return x;
    }();
    return f;
}

Color Color::mix(const Color &o, float t) const {
    t = std::min(std::max(t, 0.f), 1.f);
    Color c;
    c.r = r + (o.r - r) * t, c.g = g + (o.g - g) * t, c.b = b + (o.b - b) * t, c.a = a + (o.a - a) * t;
    return c;
}
int Color::hex() const { return (int)lroundf(r * 255) << 16 | (int)lroundf(g * 255) << 8 | (int)lroundf(b * 255); }
double contrast(const Color &a, const Color &b) {
    auto light = [](const Color &c) {
        auto f = [](double v) { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); };
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
    };
    double x = light(a), y = light(b);
    return (std::max(x, y) + 0.05) / (std::min(x, y) + 0.05);
}
Color readable(const Color &c, const vector<Color> &grounds, bool light) {
    auto good = [&](const Color &x) { for (auto &g : grounds) if (contrast(x, g) < 4.5) return false; return true; };
    if (good(c)) return c;
    float most = std::max({c.r, c.g, c.b});
    Color full = c; // тот же оттенок на полной яркости
    if (most > 0.001f) full.r /= most, full.g /= most, full.b /= most; else full = Color(0xffffff);
    for (int i = 1; i <= 40; i++) {
        float t = i / 40.f;
        Color x = light ? c.mix(Color(0), t) : t <= 0.5f ? c.mix(full, t * 2) : full.mix(Color(0xffffff), t * 2 - 1);
        if (good(x)) return x;
    }
    return light ? Color(0) : Color(0xffffff);
}

Look makeLook(Kind kind, bool light, int accent) {
    static const int sets[6][11] = {
        {0x1b1d21, 0x101114, 0x2a2d33, 0x363a42, 0x33363d, 0xf1efea, 0x9b9da3, 0x4a4d55, 0xff8a3d, 0xff8a3d, 0x101114},
        {0xe9e7e2, 0xf8f7f4, 0xd9d6cf, 0xcbc7be, 0xcfccc4, 0x23242a, 0x666870, 0xb3b0a8, 0xe2621a, 0xe2621a, 0xffffff},
        {0x080a1c, 0x0c1030, 0x151a42, 0x212a66, 0x2a3580, 0xe9f6ff, 0x8d9bd0, 0x39457f, 0x29e6ff, 0xff3dc8, 0x080a1c},
        {0xe6ecfb, 0xf5f8ff, 0xd3ddf6, 0xbfcdf0, 0xaebfe8, 0x141a3c, 0x55618f, 0xa7b4d9, 0x0084c7, 0xd0219c, 0xffffff},
        {0x202022, 0x161617, 0x2f2f32, 0x3c3c40, 0x38383b, 0xf5f5f7, 0x98989d, 0x505054, 0xf5f5f7, 0xf5f5f7, 0x161617},
        {0xf6f6f7, 0xffffff, 0xe5e5e8, 0xd8d8dc, 0xdcdce0, 0x1d1d1f, 0x6e6e73, 0xc2c2c7, 0x1d1d1f, 0x1d1d1f, 0xffffff}};
    const int *c = sets[(int)kind * 2 + (light ? 1 : 0)];
    Look l;
    l.kind = kind, l.light = light;
    l.body = c[0], l.display = c[1], l.raised = c[2], l.hover = c[3], l.edge = c[4], l.text = c[5], l.dim = c[6], l.idle = c[7];
    l.accent = c[8], l.second = c[9], l.onAccent = c[10];
    if (accent >= 0) {
        l.accent = readable(Color(accent), {l.body, l.display, l.raised}, light);
        if (kind != Kind::Future) l.second = l.accent;
        l.onAccent = contrast(l.accent, Color(0x101114)) > contrast(l.accent, Color(0xffffff)) ? Color(0x101114) : Color(0xffffff);
    }
    return l;
}

// холст

Painter::~Painter() { drop(); }
void Painter::drop() { drop1(brush); drop1(rt); }
bool Painter::begin(HWND w, float scale) {
    RECT r;
    GetClientRect(w, &r);
    if (r.right < 2 || r.bottom < 2 || !factory()) return false;
    D2D1_SIZE_U size = {(UINT32)r.right, (UINT32)r.bottom};
    if (!rt || window != w) {
        drop();
        window = w;
        D2D1_RENDER_TARGET_PROPERTIES p = {};
        p.type = D2D1_RENDER_TARGET_TYPE_DEFAULT;
        p.pixelFormat = {DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE};
        D2D1_HWND_RENDER_TARGET_PROPERTIES h = {w, size, D2D1_PRESENT_OPTIONS_IMMEDIATELY};
        if (FAILED(factory()->CreateHwndRenderTarget(&p, &h, &rt))) { rt = nullptr; return false; }
        generation++;
    } else rt->Resize(&size);
    rt->SetDpi(96 * scale, 96 * scale);
    width = r.right / scale, height = r.bottom / scale;
    rt->BeginDraw();
    D2D1_MATRIX_3X2_F one = {{{1, 0, 0, 1, 0, 0}}};
    rt->SetTransform(&one);
    rt->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    return true;
}
void Painter::end() {
    if (rt && rt->EndDraw(nullptr, nullptr) == (HRESULT)D2DERR_RECREATE_TARGET) drop();
}
ID2D1SolidColorBrush *Painter::use(Color c) {
    D2D1_COLOR_F k = {c.r, c.g, c.b, c.a};
    if (!brush) rt->CreateSolidColorBrush(&k, nullptr, &brush);
    if (brush) brush->SetColor(&k);
    return brush;
}
static D2D1_RECT_F rect(Box r) { return {r.x0, r.y0, r.x1, r.y1}; }

void Painter::fill(Box r, float radius, Color c) {
    if (r.w() <= 0 || r.h() <= 0) return;
    float k = std::min({radius, r.w() / 2, r.h() / 2});
    if (k <= 0.1f) { D2D1_RECT_F q = rect(r); rt->FillRectangle(&q, use(c)); return; }
    D2D1_ROUNDED_RECT q = {rect(r), k, k};
    rt->FillRoundedRectangle(&q, use(c));
}
void Painter::outline(Box r, float radius, Color c, float width) {
    r = r.inset(width / 2, width / 2);
    float k = std::min({radius, r.w() / 2, r.h() / 2});
    D2D1_ROUNDED_RECT q = {rect(r), k, k};
    rt->DrawRoundedRectangle(&q, use(c), width);
}
void Painter::dot(Pt c, float r, Color k) {
    D2D1_ELLIPSE e = {{c.x, c.y}, r, r};
    rt->FillEllipse(&e, use(k));
}
void Painter::ring(Pt c, float r, float width, Color k) {
    D2D1_ELLIPSE e = {{c.x, c.y}, r, r};
    rt->DrawEllipse(&e, use(k), width);
}
static ID2D1PathGeometry *path(const vector<Pt> &p, bool closed, bool filled) {
    ID2D1PathGeometry *g = nullptr;
    ID2D1GeometrySink *s = nullptr;
    if (p.size() < 2 || FAILED(factory()->CreatePathGeometry(&g))) return nullptr;
    if (FAILED(g->Open(&s))) { drop1(g); return nullptr; }
    s->BeginFigure({p[0].x, p[0].y}, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
    s->AddLines((const D2D1_POINT_2F *)&p[1], (UINT32)p.size() - 1);
    s->EndFigure(closed ? D2D1_FIGURE_END_CLOSED : D2D1_FIGURE_END_OPEN);
    s->Close();
    s->Release();
    return g;
}
void Painter::line(const vector<Pt> &p, float width, Color k, bool closed) {
    if (p.size() == 2 && !closed) { rt->DrawLine({p[0].x, p[0].y}, {p[1].x, p[1].y}, use(k), width); return; }
    static ID2D1StrokeStyle *round = [] {
        ID2D1StrokeStyle *s = nullptr;
        D2D1_STROKE_STYLE_PROPERTIES q = {D2D1_CAP_STYLE_FLAT, D2D1_CAP_STYLE_FLAT, D2D1_CAP_STYLE_FLAT, D2D1_LINE_JOIN_ROUND, 10, D2D1_DASH_STYLE_SOLID, 0};
        factory()->CreateStrokeStyle(&q, nullptr, 0, &s);
        return s;
    }();
    if (ID2D1PathGeometry *g = path(p, closed, false)) { rt->DrawGeometry(g, use(k), width, round); g->Release(); }
}
void Painter::shape(const vector<Pt> &p, Color k) {
    if (ID2D1PathGeometry *g = path(p, true, true)) { rt->FillGeometry(g, use(k)); g->Release(); }
}
void Painter::glow(Pt c, float r, Color k, float strength) {
    float a = std::min(strength * 2, 1.f);
    D2D1_GRADIENT_STOP s[3] = {{0, {k.r, k.g, k.b, a}}, {0.5f, {k.r, k.g, k.b, a * 0.35f}}, {1, {k.r, k.g, k.b, 0}}};
    ID2D1GradientStopCollection *g = nullptr;
    ID2D1RadialGradientBrush *b = nullptr;
    if (FAILED(rt->CreateGradientStopCollection(s, 3, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP, &g))) return;
    D2D1_RADIAL_GRADIENT_BRUSH_PROPERTIES q = {{c.x, c.y}, {0, 0}, r, r};
    if (SUCCEEDED(rt->CreateRadialGradientBrush(&q, nullptr, g, &b))) {
        D2D1_ELLIPSE e = {{c.x, c.y}, r, r};
        rt->FillEllipse(&e, b);
        b->Release();
    }
    g->Release();
}
void Painter::gradient(Box r, Color a, Color z, bool across) {
    D2D1_GRADIENT_STOP s[2] = {{0, {a.r, a.g, a.b, a.a}}, {1, {z.r, z.g, z.b, z.a}}};
    ID2D1GradientStopCollection *g = nullptr;
    ID2D1LinearGradientBrush *b = nullptr;
    if (FAILED(rt->CreateGradientStopCollection(s, 2, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP, &g))) return;
    D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES q = {{r.x0, r.y0}, {across ? r.x1 : r.x0, across ? r.y0 : r.y1}};
    if (SUCCEEDED(rt->CreateLinearGradientBrush(&q, nullptr, g, &b))) {
        D2D1_RECT_F k = rect(r);
        rt->FillRectangle(&k, b);
        b->Release();
    }
    g->Release();
}
void Painter::clip(Box r) { D2D1_RECT_F q = rect(r); rt->PushAxisAlignedClip(&q, D2D1_ANTIALIAS_MODE_ALIASED); }
void Painter::unclip() { rt->PopAxisAlignedClip(); }

// текст

IDWriteTextFormat *Painter::format(float size, bool bold, bool mono) {
    static std::map<int, IDWriteTextFormat *> all;
    int key = (int)lroundf(size * 20) * 4 + (bold ? 1 : 0) + (mono ? 2 : 0);
    auto &f = all[key];
    if (!f && writer()) {
        writer()->CreateTextFormat(mono ? L"Consolas" : L"Segoe UI", nullptr, bold ? DWRITE_FONT_WEIGHT_SEMI_BOLD : DWRITE_FONT_WEIGHT_NORMAL,
                                   DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"ru", &f);
        if (f) {
            f->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            IDWriteInlineObject *dots = nullptr;
            writer()->CreateEllipsisTrimmingSign(f, &dots);
            DWRITE_TRIMMING t = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
            f->SetTrimming(&t, dots);
            drop1(dots);
        }
    }
    return f;
}
float Painter::measure(const wstring &s, float size, bool bold, bool mono) {
    IDWriteTextFormat *f = format(size, bold, mono);
    IDWriteTextLayout *l = nullptr;
    if (!f || FAILED(writer()->CreateTextLayout(s.c_str(), (UINT32)s.size(), f, 100000, 100, &l))) return 0;
    DWRITE_TEXT_METRICS m = {};
    l->GetMetrics(&m);
    l->Release();
    return m.widthIncludingTrailingWhitespace;
}
float Painter::text(const wstring &s, Pt at, float size, Color c, Side side, float max, bool bold, bool mono) {
    IDWriteTextFormat *f = format(size, bold, mono);
    IDWriteTextLayout *l = nullptr;
    if (!f || s.empty() || max < 5 || FAILED(writer()->CreateTextLayout(s.c_str(), (UINT32)s.size(), f, max, 100, &l))) return 0;
    DWRITE_TEXT_METRICS m = {};
    DWRITE_LINE_METRICS k[1] = {};
    UINT32 n = 0;
    l->GetMetrics(&m);
    l->GetLineMetrics(k, 1, &n);
    float w = std::min(m.widthIncludingTrailingWhitespace, max);
    float x = side == Side::Left ? at.x : side == Side::Center ? at.x - w / 2 : at.x - w;
    // середина заглавных букв на глаз совпадает с серединой кнопок
    float y = at.y + size * 0.35f - k[0].baseline;
    rt->DrawTextLayout({x, y}, l, use(c), D2D1_DRAW_TEXT_OPTIONS_NONE);
    l->Release();
    return w;
}
float Painter::block(const wstring &s, Pt at, float size, Color c, float width, bool outlined) {
    IDWriteTextFormat *f = format(size, true, false);
    IDWriteTextLayout *l = nullptr;
    if (!f || s.empty() || FAILED(writer()->CreateTextLayout(s.c_str(), (UINT32)s.size(), f, width, 10000, &l))) return 0;
    l->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
    l->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    DWRITE_TEXT_METRICS m = {};
    l->GetMetrics(&m);
    float x = at.x - width / 2, y = at.y - m.height, e = std::max(1.f, size * 0.06f);
    if (outlined)
        for (int i = 0; i < 8; i++) {
            float a = i * (float)M_PI / 4;
            rt->DrawTextLayout({x + cosf(a) * e, y + sinf(a) * e}, l, use(Color(0, 0.8f)), D2D1_DRAW_TEXT_OPTIONS_NONE);
        }
    rt->DrawTextLayout({x, y}, l, use(c), D2D1_DRAW_TEXT_OPTIONS_NONE);
    l->Release();
    return m.height;
}

float Painter::para(const wstring &s, Pt at, float size, float width, const Color *c, Side side, bool bold) {
    IDWriteTextFormat *f = format(size, bold, false);
    IDWriteTextLayout *l = nullptr;
    if (!f || s.empty() || FAILED(writer()->CreateTextLayout(s.c_str(), (UINT32)s.size(), f, std::max(width, 10.f), 10000, &l))) return 0;
    l->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
    if (side == Side::Center) l->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    DWRITE_TEXT_METRICS m = {};
    l->GetMetrics(&m);
    if (c) rt->DrawTextLayout({at.x, at.y}, l, use(*c), D2D1_DRAW_TEXT_OPTIONS_NONE);
    l->Release();
    return m.height;
}

// значки

void Painter::icon(Icon i, Pt c, float s, Color k) {
    auto at = [&](float x, float y) { return Pt{c.x + x * s, c.y + y * s}; };
    auto tri = [&](float a, float b) { shape({at(a, -1), at(b, 0), at(a, 1)}, k); };
    auto bar = [&](float x, float w) { fill(Box::at(at(x, 0), w * s, 2 * s), 1, k); };
    const float wide = 1.6f;
    switch (i) {
    case Icon::Play: tri(-0.65f, 1.05f); break;
    case Icon::Pause: bar(-0.5f, 0.55f); bar(0.5f, 0.55f); break;
    case Icon::Stop: fill(Box::at(c, 1.7f * s, 1.7f * s), 2, k); break;
    case Icon::Previous: tri(0.9f, -0.7f); bar(-0.95f, 0.32f); break;
    case Icon::Next: tri(-0.9f, 0.7f); bar(0.95f, 0.32f); break;
    case Icon::Shuffle:
        for (float d : {1.f, -1.f}) {
            line({at(-1.3f, -0.7f * d), at(-0.6f, -0.7f * d), at(0.4f, 0.7f * d), at(0.9f, 0.7f * d)}, wide, k);
            shape({at(0.75f, 0.15f * d), at(1.45f, 0.7f * d), at(0.75f, 1.25f * d)}, k);
        }
        break;
    case Icon::Expand: case Icon::Shrink: {
        float edge = i == Icon::Expand ? 1.05f : 0.35f, arm = i == Icon::Expand ? 0.35f : 1.05f;
        for (float x : {1.f, -1.f}) for (float y : {1.f, -1.f}) line({at(arm * x, edge * y), at(edge * x, edge * y), at(edge * x, arm * y)}, wide, k);
        break;
    }
    case Icon::Speaker: case Icon::Muted:
        fill({at(-1.2f, 0).x, at(0, -0.45f).y, at(-0.6f, 0).x, at(0, 0.45f).y}, 1, k);
        shape({at(-0.7f, -0.4f), at(0.1f, -1), at(0.1f, 1), at(-0.7f, 0.4f)}, k);
        if (i == Icon::Muted) line({at(0.45f, -0.45f), at(1.3f, 0.45f)}, wide, k), line({at(0.45f, 0.45f), at(1.3f, -0.45f)}, wide, k);
        else for (float r : {0.6f, 1.15f}) {
            vector<Pt> p;
            for (int j = -4; j <= 4; j++) p.push_back(at(0.1f + r * cosf(j * 0.2f), r * sinf(j * 0.2f)));
            line(p, wide, k);
        }
        break;
    case Icon::Moon: {
        vector<Pt> p;
        for (int j = 0; j <= 24; j++) { float a = -1.25f - (2 * (float)M_PI - 1.88f) * j / 24; p.push_back(at(0.95f * cosf(a), 0.95f * sinf(a))); }
        Pt a = p.back(), b = p[0], m = {(a.x + b.x) / 2, (a.y + b.y) / 2}, q = {m.x + (c.x - m.x) * 1.35f, m.y + (c.y - m.y) * 1.35f};
        for (int j = 1; j < 12; j++) { float t = j / 12.f, u = 1 - t; p.push_back({u * u * a.x + 2 * u * t * q.x + t * t * b.x, u * u * a.y + 2 * u * t * q.y + t * t * b.y}); }
        line(p, wide, k, true);
        break;
    }
    case Icon::Spark: {
        const float h[5] = {0.45f, 1, 0.6f, 0.95f, 0.35f};
        for (int j = 0; j < 5; j++) line({at(-1 + j * 0.5f, -h[j]), at(-1 + j * 0.5f, h[j])}, wide, k);
        break;
    }
    case Icon::List: for (float y : {-0.8f, 0.f, 0.8f}) dot(at(-1, y), 0.2f * s, k), line({at(-0.5f, y), at(1.1f, y)}, wide, k); break;
    case Icon::Sliders: {
        const float y[3] = {0.35f, -0.4f, 0.1f};
        for (int j = 0; j < 3; j++) line({at(-0.8f + j * 0.8f, -1), at(-0.8f + j * 0.8f, 1)}, wide, k), dot(at(-0.8f + j * 0.8f, y[j]), 0.36f * s, k);
        break;
    }
    case Icon::Gear:
        for (int j = 0; j < 8; j++) { float a = j * (float)M_PI / 4; line({at(0.7f * cosf(a), 0.7f * sinf(a)), at(1.15f * cosf(a), 1.15f * sinf(a))}, 0.42f * s, k); }
        ring(c, 0.6f * s, 0.36f * s, k);
        break;
    case Icon::Film: outline(Box::at(c, 2.3f * s + wide, 1.8f * s + wide), 2.5f, k, wide); shape({at(-0.3f, -0.45f), at(0.5f, 0), at(-0.3f, 0.45f)}, k); break;
    case Icon::Remove: line({at(-1, -1), at(1, 1)}, wide, k), line({at(-1, 1), at(1, -1)}, wide, k); break;
    case Icon::Minus: line({at(-1, 0), at(1, 0)}, wide, k); break;
    case Icon::Back: line({at(0.4f, -0.9f), at(-0.5f, 0), at(0.4f, 0.9f)}, wide, k); break;
    case Icon::RepeatAll: case Icon::RepeatOne:
        for (float d : {1.f, -1.f}) {
            line({at(-1.25f * d, 0.15f * d), at(-1.25f * d, -0.4f * d), at(-0.85f * d, -0.8f * d), at(1.15f * d, -0.8f * d)}, wide, k);
            shape({at(0.9f * d, -1.35f * d), at(1.6f * d, -0.8f * d), at(0.9f * d, -0.25f * d)}, k);
        }
        if (i == Icon::RepeatOne) { Pt b = at(1.55f, -1.35f); dot(b, 5.5f, look.accent); text(L"1", b, 8.5f, look.onAccent, Side::Center, 100, true); }
        break;
    }
}

// готовые части

void Painter::disc(Box r, const wstring &title, float angle) {
    static const int labels[6] = {0xff8a3d, 0xe85d5d, 0xe9c46a, 0x5fb49c, 0x6a9fd8, 0xd9d3c7};
    unsigned hash = 7;
    for (unsigned char b : utf8(title)) hash = hash * 31 + b;
    Pt c = r.mid();
    float R = r.w() / 2;
    dot(c, R, Color(0x25272c));
    for (int k = 0; k < 7; k++) ring(c, R * (0.94f - k * 0.075f), 1, Color(0x17181c));
    for (float from : {0.f, (float)M_PI})
        for (int k = 0; k < 6; k++) {
            float at = R * (0.9f - k * 0.075f);
            vector<Pt> p;
            for (int j = 0; j <= 8; j++) { float a = angle + from + (j - 4) * 0.07f; p.push_back({c.x + cosf(a) * at, c.y + sinf(a) * at}); }
            line(p, 1.2f, Color(0xffffff, 0.15f));
        }
    dot(c, R * 0.38f, Color(labels[hash % 6]));
    dot({c.x + cosf(angle + 0.9f) * R * 0.25f, c.y + sinf(angle + 0.9f) * R * 0.25f}, R * 0.045f, Color(0x101114));
    dot(c, R * 0.06f, Color(0x101114));
}
Color Painter::heat(float t) const {
    if (!look.rainbow) return look.accent.mix(look.second, t);
    static const int stops[5] = {0x2fc44f, 0x8fd63a, 0xf4d035, 0xff8a2a, 0xf03a2e};
    t = std::min(std::max(t, 0.f), 1.f) * 4;
    int i = std::min((int)t, 3);
    return Color(stops[i]).mix(Color(stops[i + 1]), t - i);
}
void Painter::analyzer(Box r, const Meter &m) {
    const int rows = 11;
    float w = r.w() / kBands, h = r.h() / rows;
    if (look.spectrum == Spectrum::Off) return;
    if (look.spectrum == Spectrum::Line) {
        auto at = [&](int b) { return Pt{r.x0 + (b + 0.5f) * w, r.y1 - std::max(m.bars[b], 0.02f) * r.h()}; };
        for (int b = 1; b < kBands; b++) line({at(b - 1), at(b)}, 1.8f, heat((m.bars[b - 1] + m.bars[b]) / 2));
    } else {
        bool blocks = look.spectrum == Spectrum::Blocks;
        for (int row = 0; row < rows; row++) {
            float y = r.y1 - (row + 1) * h;
            Color c = heat((float)row / (rows - 1));
            for (int b = 0; b < kBands; b++) {
                bool lit = row < (int)lroundf(m.bars[b] * rows);
                if (lit || blocks) fill({r.x0 + b * w, y, r.x0 + (b + 1) * w - 1.2f, y + h - (blocks ? 1 : 0)}, 0, lit ? c : c.fade(0.10f));
            }
        }
    }
    for (int b = 0; b < kBands; b++)
        if (m.peaks[b] > 0.02f) { float y = std::max(r.y1 - m.peaks[b] * r.h() - 1, r.y0); fill({r.x0 + b * w, y, r.x0 + (b + 1) * w - 1.2f, y + 1.5f}, 0, look.text); }
}
void Painter::backdrop(Box r, float position, float energy) {
    fill(r, 0, look.body);
    if (look.kind != Kind::Future) return;
    const int dark[3] = {0x0b0d2a, 0x150a30, 0x05060f}, light[3] = {0xdfe9ff, 0xf1e3fb, 0xf3f6ff};
    const int *sky = look.light ? light : dark;
    gradient(r, Color(sky[0]), Color(sky[1]), true);
    gradient(r, Color(sky[2], 0), Color(sky[2]), false);
    clip(r);
    float away = r.w() * 0.45f;
    glow({r.x0 + r.w() * 0.18f, r.cy()}, away, look.accent, 0.06f + energy * 0.08f);
    glow({r.x1 - r.w() * 0.1f, r.y0}, away, look.second, 0.06f + energy * 0.06f);
    float depth = std::min(r.h() * 0.42f, 110.f), horizon = r.y1 - depth;
    for (int k = -12; k <= 12; k++) line({{r.cx() + k * r.w() * 0.03f, horizon}, {r.cx() + k * r.w() * 0.13f, r.y1}}, 1, look.second.fade(0.10f));
    float run = fmodf(position * 0.7f, 1);
    for (int k = 0; k < 8; k++) { float t = (k + run) / 8, y = horizon + depth * t * t; line({{r.x0, y}, {r.x1, y}}, 1, look.second.fade(0.04f + 0.20f * t)); }
    unclip();
}
void Painter::reactor(Pt c, float r, const Meter &m, float done, float turn) {
    float e = m.energy();
    const float pi = (float)M_PI;
    glow(c, r * (1.7f + e * 0.7f), look.accent, 0.10f + e * 0.25f);
    auto at = [&](float a, float q) { return Pt{c.x + sinf(a) * q, c.y - cosf(a) * q}; };
    if (look.spectrum != Spectrum::Off)
        for (int b = 0; b < kBands; b++) {
            float t = (b + 0.5f) / kBands, len = 2 + m.bars[b] * r * 0.42f;
            Color k = look.rainbow ? look.second.mix(look.accent, t) : heat(t);
            for (float side : {-1.f, 1.f}) {
                float a = side * pi * (1 - t);
                line({at(a, r + 7), at(a, r + 7 + len)}, 5, k.fade(0.18f));
                line({at(a, r + 7), at(a, r + 7 + len)}, 2, k);
            }
        }
    auto arc = [&](float from, float to, float q, float w, Color k) {
        int n = (int)(fabsf(to - from) * 12) + 2;
        vector<Pt> p;
        for (int j = 0; j <= n; j++) p.push_back(at(from + (to - from) * j / n, q));
        line(p, w, k);
    };
    ring(c, r, 2, look.idle.fade(0.7f));
    for (int k = 0; k < 3; k++) { float a = fmodf(turn * 0.25f, 2 * pi) + k * 2 * pi / 3; arc(a, a + 0.9f, r - 6, 1.2f, look.second.fade(0.7f)); }
    for (int k = 0; k < 48; k++) {
        float a = k / 48.f, b = std::min((k + 1) / 48.f + 0.002f, done);
        if (a >= done) break;
        arc(a * 2 * pi, b * 2 * pi, r, 2.6f, look.accent.mix(look.second, a));
    }
    Pt head = at(done * 2 * pi, r);
    glow(head, 9, look.text, 0.3f);
    dot(head, 2.8f, look.text);
}

// картинки

ID2D1Bitmap *Painter::bitmap(int w, int h, const void *px, int stride) {
    ID2D1Bitmap *b = nullptr;
    D2D1_BITMAP_PROPERTIES p = {{DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE}, 96, 96};
    if (!rt || FAILED(rt->CreateBitmap({(UINT32)w, (UINT32)h}, px, stride, &p, &b))) return nullptr;
    return b;
}
void Painter::image(ID2D1Bitmap *b, Box r, float opacity, int turn) {
    if (!b) return;
    if (turn) { // поворот вокруг середины
        float a = turn * (float)M_PI / 180, c = roundf(cosf(a)), s = roundf(sinf(a));
        Pt m = r.mid();
        D2D1_MATRIX_3X2_F t = {{{c, s, -s, c, m.x - c * m.x + s * m.y, m.y - s * m.x - c * m.y}}}, one = {{{1, 0, 0, 1, 0, 0}}};
        rt->SetTransform(&t);
        D2D1_RECT_F q = rect(turn % 180 ? Box::at(m, r.h(), r.w()) : r);
        rt->DrawBitmap(b, &q, opacity, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, nullptr);
        rt->SetTransform(&one);
        return;
    }
    D2D1_RECT_F q = rect(r);
    rt->DrawBitmap(b, &q, opacity, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, nullptr);
}
void Painter::cover(ID2D1Bitmap *b, Box r) {
    if (!b) return;
    D2D1_SIZE_U s;
#ifdef WIDL_EXPLICIT_AGGREGATE_RETURNS
    b->GetPixelSize(&s);
#else
    s = b->GetPixelSize();
#endif
    float k = (float)std::min(s.width, s.height), x = (s.width - k) / 2, y = (s.height - k) / 2;
    D2D1_RECT_F from = {x, y, x + k, y + k};
    D2D1_RECT_F to = rect(r);
    rt->DrawBitmap(b, &to, 1, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, &from);
}

static IWICImagingFactory *imaging() {
    static IWICImagingFactory *f = [] {
        IWICImagingFactory *x = nullptr;
        CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory), (void **)&x);
        return x;
    }();
    return f;
}
/// Как повёрнут снимок с телефона.
static WICBitmapTransformOptions turned(IWICBitmapFrameDecode *frame) {
    IWICMetadataQueryReader *q = nullptr;
    PROPVARIANT v;
    PropVariantInit(&v);
    int o = 1;
    if (SUCCEEDED(frame->GetMetadataQueryReader(&q)) && SUCCEEDED(q->GetMetadataByName(L"/app1/ifd/{ushort=274}", &v)) && v.vt == VT_UI2) o = v.uiVal;
    PropVariantClear(&v);
    drop1(q);
    return o == 3 ? WICBitmapTransformRotate180 : o == 6 ? WICBitmapTransformRotate90 : o == 8 ? WICBitmapTransformRotate270 : WICBitmapTransformRotate0;
}
bool loadImage(const wstring &file, const string &data, Pixels &out, int side) {
    IWICImagingFactory *f = imaging();
    if (!f) return false;
    IWICStream *s = nullptr;
    IWICBitmapDecoder *d = nullptr;
    IWICBitmapFrameDecode *frame = nullptr;
    IWICBitmapSource *src = nullptr;
    IWICFormatConverter *c = nullptr;
    IWICBitmapScaler *scale = nullptr;
    IWICBitmap *whole = nullptr;
    IWICBitmapFlipRotator *rot = nullptr;
    bool ok = false;
    if (!file.empty()) f->CreateDecoderFromFilename(file.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &d);
    else if (SUCCEEDED(f->CreateStream(&s)) && SUCCEEDED(s->InitializeFromMemory((BYTE *)data.data(), (DWORD)data.size())))
        f->CreateDecoderFromStream(s, nullptr, WICDecodeMetadataCacheOnDemand, &d);
    UINT w = 0, h = 0;
    if (d && SUCCEEDED(d->GetFrame(0, &frame)) && SUCCEEDED(frame->GetSize(&w, &h)) && w && h) {
        src = frame;
        UINT big = std::max(w, h);
        if (big > (UINT)side && SUCCEEDED(f->CreateBitmapScaler(&scale))) {
            w = std::max(1u, (UINT)((double)w * side / big)), h = std::max(1u, (UINT)((double)h * side / big));
            if (SUCCEEDED(scale->Initialize(frame, w, h, WICBitmapInterpolationModeFant))) src = scale; else frame->GetSize(&w, &h);
        }
        WICBitmapTransformOptions way = file.empty() ? WICBitmapTransformRotate0 : turned(frame);
        if (way != WICBitmapTransformRotate0) {
            // повороту нужны готовые точки, иначе он читает файл заново на каждую строку
            if (SUCCEEDED(f->CreateBitmapFromSource(src, WICBitmapCacheOnLoad, &whole)) && SUCCEEDED(f->CreateBitmapFlipRotator(&rot)) && SUCCEEDED(rot->Initialize(whole, way))) src = rot, src->GetSize(&w, &h);
        }
        if (SUCCEEDED(f->CreateFormatConverter(&c)) && SUCCEEDED(c->Initialize(src, GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) {
            out.w = (int)w, out.h = (int)h;
            out.d.resize((size_t)w * h * 4);
            ok = SUCCEEDED(c->CopyPixels(nullptr, w * 4, (UINT)out.d.size(), out.d.data()));
        }
    }
    drop1(c), drop1(rot), drop1(whole), drop1(scale), drop1(frame), drop1(d), drop1(s);
    return ok;
}
bool videoPicture(const wstring &file, Pixels &out) {
    IShellItemImageFactory *f = nullptr;
    HBITMAP b = nullptr;
    bool ok = false;
    if (SUCCEEDED(SHCreateItemFromParsingName(file.c_str(), nullptr, __uuidof(IShellItemImageFactory), (void **)&f)) && SUCCEEDED(f->GetImage({480, 270}, SIIGBF_THUMBNAILONLY, &b))) {
        BITMAP i = {};
        GetObjectW(b, sizeof i, &i);
        BITMAPINFO m = {};
        m.bmiHeader = {sizeof(BITMAPINFOHEADER), i.bmWidth, -abs(i.bmHeight), 1, 32, BI_RGB};
        out.w = i.bmWidth, out.h = abs(i.bmHeight), out.d.resize((size_t)out.w * out.h * 4);
        HDC d = GetDC(nullptr);
        ok = out.w > 0 && GetDIBits(d, b, 0, out.h, out.d.data(), &m, DIB_RGB_COLORS) > 0;
        ReleaseDC(nullptr, d);
        for (size_t k = 3; k < out.d.size(); k += 4) out.d[k] = 255;
        DeleteObject(b);
    }
    drop1(f);
    return ok;
}
bool savePng(const wstring &file, int w, int h, const uint8_t *px, int stride) {
    IWICImagingFactory *f = imaging();
    IWICStream *s = nullptr;
    IWICBitmapEncoder *e = nullptr;
    IWICBitmapFrameEncode *k = nullptr;
    WICPixelFormatGUID kind = GUID_WICPixelFormat32bppBGRA;
    bool ok = f && SUCCEEDED(f->CreateStream(&s)) && SUCCEEDED(s->InitializeFromFilename(file.c_str(), GENERIC_WRITE)) &&
              SUCCEEDED(f->CreateEncoder(GUID_ContainerFormatPng, nullptr, &e)) && SUCCEEDED(e->Initialize(s, WICBitmapEncoderNoCache)) &&
              SUCCEEDED(e->CreateNewFrame(&k, nullptr)) && SUCCEEDED(k->Initialize(nullptr)) && SUCCEEDED(k->SetSize(w, h)) &&
              SUCCEEDED(k->SetPixelFormat(&kind)) && SUCCEEDED(k->WritePixels(h, stride, stride * h, (BYTE *)px)) && SUCCEEDED(k->Commit()) && SUCCEEDED(e->Commit());
    drop1(k), drop1(e), drop1(s);
    return ok;
}
