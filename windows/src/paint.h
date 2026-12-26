// Рисование: Direct2D и DirectWrite, они есть начиная с Windows 7.
#pragma once
#include "sound.h"
#include <d2d1.h>
#include <dwrite.h>

struct Color {
    float r = 0, g = 0, b = 0, a = 1;
    Color() {}
    Color(int hex, float alpha = 1) : r((hex >> 16 & 255) / 255.f), g((hex >> 8 & 255) / 255.f), b((hex & 255) / 255.f), a(alpha) {}
    Color fade(float k) const { Color c = *this; c.a *= k; return c; }
    Color mix(const Color &o, float t) const;
    int hex() const;
};
double contrast(const Color &a, const Color &b);
/// Тот же оттенок, но заметный на каждом из фонов.
Color readable(const Color &c, const vector<Color> &grounds, bool light);

struct Pt { float x = 0, y = 0; };
struct Box {
    float x0 = 0, y0 = 0, x1 = 0, y1 = 0;
    float w() const { return x1 - x0; }
    float h() const { return y1 - y0; }
    float cx() const { return (x0 + x1) / 2; }
    float cy() const { return (y0 + y1) / 2; }
    Pt mid() const { return {cx(), cy()}; }
    bool has(Pt p) const { return p.x >= x0 && p.x < x1 && p.y >= y0 && p.y < y1; }
    Box inset(float dx, float dy) const { return {x0 + dx, y0 + dy, x1 - dx, y1 - dy}; }
    static Box at(Pt c, float w, float h) { return {c.x - w / 2, c.y - h / 2, c.x + w / 2, c.y + h / 2}; }
};

enum class Kind { Classic, Future, Minimal };
enum class Spectrum { Blocks, Columns, Line, Off };
struct Look {
    Kind kind = Kind::Classic;
    bool light = false;
    Color body, display, raised, hover, edge, text, dim, idle, accent, second, onAccent;
    Spectrum spectrum = Spectrum::Blocks;
    bool rainbow = true;
};
/// `accent`: свой цвет или -1.
Look makeLook(Kind kind, bool light, int accent);

enum class Icon { Play, Pause, Stop, Previous, Next, RepeatAll, RepeatOne, Shuffle, Remove, Expand, Shrink, Speaker, Muted, Spark, Moon, List, Sliders, Gear, Film, Minus, Back };
enum class Side { Left, Center, Right };

class Painter {
public:
    ~Painter();
    /// Готовит холст к рисованию. Масштаб: пикселей в одной точке интерфейса.
    bool begin(HWND w, float scale);
    void end();
    void drop();
    float width = 0, height = 0;
    Look look;

    void fill(Box r, float radius, Color c);
    void outline(Box r, float radius, Color c, float width = 1);
    void dot(Pt c, float r, Color k);
    void ring(Pt c, float r, float width, Color k);
    void line(const vector<Pt> &p, float width, Color k, bool closed = false);
    void shape(const vector<Pt> &p, Color k);
    void glow(Pt c, float r, Color k, float strength);
    void gradient(Box r, Color a, Color b, bool across);
    /// `at`: середина по высоте. Возвращает ширину.
    float text(const wstring &s, Pt at, float size, Color c, Side side = Side::Left, float max = 100000, bool bold = false, bool mono = false);
    /// Несколько строк по центру, `at`: середина низа.
    float block(const wstring &s, Pt at, float size, Color c, float width, bool outlined);
    /// Абзац с переносами, `at`: левый верхний угол. Возвращает высоту. Без цвета только меряет.
    float para(const wstring &s, Pt at, float size, float width, const Color *c, Side side = Side::Left, bool bold = false);
    float measure(const wstring &s, float size, bool bold = false, bool mono = false);
    void icon(Icon i, Pt c, float s, Color k);
    void clip(Box r);
    void unclip();

    void disc(Box r, const wstring &title, float angle);
    Color heat(float t) const;
    void analyzer(Box r, const Meter &m);
    void backdrop(Box r, float position, float energy);
    void reactor(Pt c, float r, const Meter &m, float done, float turn);

    ID2D1Bitmap *bitmap(int w, int h, const void *bgra, int stride);
    void image(ID2D1Bitmap *b, Box r, float opacity = 1, int turn = 0);
    void cover(ID2D1Bitmap *b, Box r); // обрезает до квадрата
    ID2D1HwndRenderTarget *target() { return rt; }
    /// Растёт, когда холст создан заново и старые картинки уже не годятся.
    int generation = 0;

private:
    ID2D1HwndRenderTarget *rt = nullptr;
    ID2D1SolidColorBrush *brush = nullptr;
    HWND window = nullptr;
    ID2D1SolidColorBrush *use(Color c);
    IDWriteTextFormat *format(float size, bool bold, bool mono);
};

/// Картинка из файла или из памяти: BGRA с умноженной прозрачностью.
struct Pixels { int w = 0, h = 0; vector<uint8_t> d; };
bool loadImage(const wstring &file, const string &data, Pixels &out, int side = 640);
/// Картинка видео из проводника Windows.
bool videoPicture(const wstring &file, Pixels &out);
bool savePng(const wstring &file, int w, int h, const uint8_t *bgra, int stride);
