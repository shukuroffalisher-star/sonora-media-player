// Звук: эквалайзер, спектр, вывод на колонки.
#pragma once
#include "base.h"
#include <mmsystem.h>

constexpr int kRate = 48000;
constexpr int kBands = 19;
extern const float bandFrequencies[10];
struct Preset { const wchar_t *name; float bands[10]; };
extern const vector<Preset> presets;

struct Tone {
    bool on = false;
    float pre = 0, bands[10] = {};
    float level = 0; // выравнивание и усиление, дБ
    float balance = 0;
    bool mono = false;
};

class Filter {
public:
    void run(float *x, int frames, const Tone &t);
private:
    struct Biquad { float b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0; } f[10];
    float gains[11] = {}, z[10][4] = {};
    bool ready = false;
    void update();
};

/// Уровни полос от 0 до 1 по 2048 отсчётам.
void analyze(const float *samples, float out[kBands]);

struct Meter {
    float bars[kBands] = {}, peaks[kBands] = {}, speed[kBands] = {};
    void update(const float *levels, float dt);
    bool still() const;
    float energy() const;
};
vector<float> resample(const vector<float> &levels, int n);
/// Поправка, с которой треки звучат одинаково громко, дБ.
float leveling(const vector<float> &levels);

/// Вывод звука и часы. Без звуковой карты время идёт само, видео не останавливается.
class Out {
public:
    explicit Out(bool silent);
    ~Out();
    /// Ждёт места. `media`: время первого отсчёта, `per`: сколько секунд записи в секунде звука.
    void write(const float *x, int frames, double media, double per, const std::function<bool()> &stop);
    void finish(); // дослать неполный кусок
    void flush();
    void pause(bool on);
    bool drained();
    /// Время записи, которое слышно сейчас, или NAN.
    double clock();
    void samples(float *out, int n);
    bool silent() const { return !device; }
private:
    static constexpr int Blocks = 8, Size = 960;
    struct Mark { long long at; double media, per; };
    std::mutex m;
    HWAVEOUT device = nullptr;
    bool wanted, paused = true;
    double retry = 0;
    HANDLE event;
    WAVEHDR head[Blocks] = {};
    vector<short> data[Blocks];
    vector<float> part;
    int next = 0;
    long long written = 0, sent = 0;
    std::deque<Mark> marks;
    double began = 0, ran = 0; // часы без звуковой карты
    double guess = 0, guessed = 0; // сглаженные часы
    vector<float> ring;
    void open();
    void close();
    long long played();
    void push(const std::function<bool()> &stop, std::unique_lock<std::mutex> &l);
};
