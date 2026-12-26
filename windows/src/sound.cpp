#include "sound.h"

#include <mmreg.h>

const float bandFrequencies[10] = {31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
const vector<Preset> presets = {
    {L"Ровный", {0, 0, 0, 0, 0, 0, 0, 0, 0, 0}},
    {L"Рок", {5, 4, 3, 1, -1, -1, 1, 3, 4, 5}},
    {L"Поп", {-1, 0, 2, 3, 4, 3, 1, 0, -1, -1}},
    {L"Джаз", {3, 2, 1, 2, -1, -1, 0, 1, 2, 3}},
    {L"Классика", {4, 3, 2, 1, 0, 0, 0, 2, 3, 4}},
    {L"Электроника", {5, 5, 2, 0, -2, 1, 0, 2, 4, 5}},
    {L"Хип-хоп", {6, 5, 2, 3, -1, -1, 1, 0, 2, 3}},
    {L"Голос", {-4, -3, -1, 1, 3, 4, 4, 3, 1, -1}},
    {L"Больше баса", {7, 6, 5, 3, 1, 0, 0, 0, 0, 0}},
    {L"Больше верхов", {0, 0, 0, 0, 0, 1, 3, 5, 6, 7}},
};

void Filter::update() {
    for (int i = 0; i < 10; i++) { // колокол из «Audio EQ Cookbook»
        float amp = powf(10, gains[i + 1] / 40), w = 2 * (float)M_PI * bandFrequencies[i] / kRate;
        float alpha = sinf(w) / (2 * 1.41f), a0 = 1 + alpha / amp;
        f[i] = {(1 + alpha * amp) / a0, -2 * cosf(w) / a0, (1 - alpha * amp) / a0, -2 * cosf(w) / a0, (1 - alpha / amp) / a0};
    }
}
void Filter::run(float *x, int frames, const Tone &t) {
    float want[11];
    want[0] = (t.on ? t.pre : 0) + t.level;
    for (int i = 0; i < 10; i++) want[i + 1] = t.on ? t.bands[i] : 0;
    if (!ready) { memcpy(gains, want, sizeof want); update(); ready = true; }
    float left = std::min(1 - t.balance, 1.f), right = std::min(1 + t.balance, 1.f);
    for (int from = 0; from < frames; from += 64) {
        int n = std::min(64, frames - from);
        float *s = x + 2 * from;
        if (memcmp(gains, want, sizeof want)) { // ползунки доезжают плавно, без щелчков
            for (int i = 0; i < 11; i++) {
                gains[i] += (want[i] - gains[i]) * 0.12f;
                if (fabsf(want[i] - gains[i]) < 0.02f) gains[i] = want[i];
            }
            update();
        }
        if (t.mono) for (int i = 0; i < n; i++) s[2 * i] = s[2 * i + 1] = (s[2 * i] + s[2 * i + 1]) / 2;
        bool flat = true;
        for (float g : gains) if (g != 0) flat = false;
        if (!flat) {
            float volume = powf(10, gains[0] / 20);
            for (int i = 0; i < 2 * n; i++) s[i] *= volume;
            for (int b = 0; b < 10; b++) {
                if (gains[b + 1] == 0) continue;
                const Biquad &q = f[b];
                float *m = z[b];
                for (int i = 0; i < n; i++)
                    for (int c = 0; c < 2; c++) {
                        float in = s[2 * i + c], out = q.b0 * in + m[c];
                        m[c] = q.b1 * in - q.a1 * out + m[c + 2];
                        m[c + 2] = q.b2 * in - q.a2 * out;
                        s[2 * i + c] = out;
                    }
            }
            for (int i = 0; i < 2 * n; i++) { // громкие места мягко прижимаем
                float a = fabsf(s[i]);
                if (a > 0.85f) s[i] = (s[i] < 0 ? -1 : 1) * (0.85f + 0.15f * tanhf((a - 0.85f) / 0.15f));
            }
        }
        if (left != 1 || right != 1) for (int i = 0; i < n; i++) s[2 * i] *= left, s[2 * i + 1] *= right;
    }
}

void analyze(const float *in, float out[kBands]) {
    constexpr int N = 2048;
    static thread_local float re[N], im[N];
    for (int i = 0, j = 0; i < N; i++) {
        re[j] = in[i] * (0.5f - 0.5f * cosf(2 * (float)M_PI * i / N));
        im[j] = 0;
        int bit = N >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
    }
    for (int len = 2; len <= N; len <<= 1) {
        float a = -2 * (float)M_PI / len, wr = cosf(a), wi = sinf(a);
        for (int i = 0; i < N; i += len) {
            float cr = 1, ci = 0;
            for (int k = 0; k < len / 2; k++) {
                int p = i + k, q = p + len / 2;
                float tr = re[q] * cr - im[q] * ci, ti = re[q] * ci + im[q] * cr;
                re[q] = re[p] - tr, im[q] = im[p] - ti;
                re[p] += tr, im[p] += ti;
                float n = cr * wr - ci * wi;
                ci = cr * wi + ci * wr;
                cr = n;
            }
        }
    }
    auto edge = [](int b) { return (int)(50 * powf(16000.f / 50, (float)b / kBands) * N / kRate); };
    for (int b = 0; b < kBands; b++) {
        int from = std::max(edge(b), 1), to = std::min(std::max(edge(b + 1), from + 1), N / 2);
        float peak = 0;
        for (int k = from; k < to; k++) peak = std::max(peak, sqrtf(re[k] * re[k] + im[k] * im[k]));
        // высокие частоты в музыке тише, поэтому немного поднимаем их
        float db = 20 * log10f(std::max(peak * 4 / N, 1e-6f)) + b * 0.9f;
        out[b] = std::min(std::max((db + 58) / 55, 0.f), 1.f);
    }
}
void Meter::update(const float *levels, float dt) {
    for (int i = 0; i < kBands; i++) {
        bars[i] = std::max(levels ? levels[i] : 0.f, bars[i] - 1.9f * dt);
        if (bars[i] >= peaks[i]) peaks[i] = bars[i], speed[i] = 0;
        else speed[i] += 1.1f * dt, peaks[i] = std::max(peaks[i] - speed[i] * dt, bars[i]);
    }
}
bool Meter::still() const { for (float p : peaks) if (p > 0) return false; return true; }
float Meter::energy() const { float s = 0; for (float b : bars) s += b; return s / kBands; }

vector<float> resample(const vector<float> &l, int n) {
    vector<float> out(std::max(n, 0));
    if (l.empty()) return out;
    for (int i = 0; i < n; i++) {
        size_t from = i * l.size() / n, to = std::max((i + 1) * l.size() / n, from + 1);
        out[i] = *std::max_element(l.begin() + from, l.begin() + std::min(to, l.size()));
    }
    return out;
}
float leveling(const vector<float> &l) {
    double sum = 0;
    int n = 0;
    for (float x : l) if (x > 0.003f) sum += x * x, n++;
    double db = n ? 10 * log10(sum / n) : -16;
    return (float)std::min(std::max(-16 - db, -12.0), 6.0);
}

// вывод

Out::Out(bool silent) : wanted(!silent), ring(1 << 17) {
    event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    for (auto &d : data) d.resize(Size * 2);
    std::lock_guard<std::mutex> l(m);
    open();
}
Out::~Out() {
    { std::lock_guard<std::mutex> l(m); close(); }
    CloseHandle(event);
}
void Out::open() {
    retry = now() + 2;
    if (!wanted) return;
    WAVEFORMATEX f = {};
    f.wFormatTag = WAVE_FORMAT_PCM, f.nChannels = 2, f.nSamplesPerSec = kRate, f.wBitsPerSample = 16;
    f.nBlockAlign = 4, f.nAvgBytesPerSec = kRate * 4;
    if (waveOutOpen(&device, WAVE_MAPPER, &f, (DWORD_PTR)event, 0, CALLBACK_EVENT) != MMSYSERR_NOERROR) { device = nullptr; return; }
    for (int i = 0; i < Blocks; i++) {
        head[i] = {};
        head[i].lpData = (LPSTR)data[i].data();
        head[i].dwBufferLength = Size * 4;
        waveOutPrepareHeader(device, &head[i], sizeof(WAVEHDR));
        head[i].dwFlags |= WHDR_DONE;
    }
    if (paused) waveOutPause(device);
}
void Out::close() {
    if (!device) return;
    waveOutReset(device);
    for (auto &h : head) waveOutUnprepareHeader(device, &h, sizeof h);
    waveOutClose(device);
    device = nullptr;
}
long long Out::played() {
    if (!device) return std::min((long long)((ran + (paused ? 0 : now() - began)) * kRate), sent);
    MMTIME t = {};
    t.wType = TIME_SAMPLES;
    if (waveOutGetPosition(device, &t, sizeof t) != MMSYSERR_NOERROR) return sent;
    long long n = t.wType == TIME_BYTES ? t.u.cb / 4 : t.wType == TIME_MS ? (long long)t.u.ms * kRate / 1000 : t.u.sample;
    return std::min(n, sent);
}
void Out::push(const std::function<bool()> &stop, std::unique_lock<std::mutex> &l) {
    for (;;) {
        if (stop()) { part.clear(); return; }
        bool room = device ? (head[next].dwFlags & WHDR_DONE) != 0 : sent - played() <= (Blocks - 1) * Size;
        if (room) break;
        l.unlock();
        WaitForSingleObject(event, 5);
        l.lock();
    }
    if (device) {
        for (int i = 0; i < Size * 2; i++) data[next][i] = (short)lrintf(std::min(std::max(part[i], -1.f), 1.f) * 32767);
        head[next].dwFlags &= ~WHDR_DONE;
        if (waveOutWrite(device, &head[next], sizeof(WAVEHDR)) != MMSYSERR_NOERROR) {
            // колонки отключили: идём дальше по часам, новое устройство подхватим сами
            long long at = played();
            head[next].dwFlags |= WHDR_DONE;
            close();
            ran = (double)at / kRate, began = now();
            retry = now() + 1;
        }
        next = (next + 1) % Blocks;
    }
    sent += Size;
    part.erase(part.begin(), part.begin() + Size * 2);
}
void Out::write(const float *x, int frames, double media, double per, const std::function<bool()> &stop) {
    std::unique_lock<std::mutex> l(m);
    if (wanted && !device && now() > retry && !paused) {
        // пробуем вернуть звук: начинаем отсчёт заново с этого места
        open();
        if (device) { written = sent = 0; part.clear(); marks.clear(); next = 0; guessed = 0; ran = 0; began = now(); }
    }
    if (marks.empty() || fabs(marks.back().media + (double)(written - marks.back().at) * marks.back().per / kRate - media) > 0.0005 || marks.back().per != per)
        marks.push_back({written, media, per});
    for (int i = 0; i < frames; i++) ring[(written + i) & (ring.size() - 1)] = (x[2 * i] + x[2 * i + 1]) / 2;
    written += frames;
    part.insert(part.end(), x, x + 2 * frames);
    while ((int)part.size() >= Size * 2 && !stop()) push(stop, l);
}
void Out::finish() {
    std::unique_lock<std::mutex> l(m);
    if (part.empty()) return;
    part.resize(Size * 2);
    int tries = 0;
    push([&] { return ++tries > 200; }, l);
}
void Out::flush() {
    std::lock_guard<std::mutex> l(m);
    if (device) {
        waveOutReset(device);
        for (auto &h : head) h.dwFlags |= WHDR_DONE;
        if (paused) waveOutPause(device); else waveOutRestart(device);
    }
    part.clear(), marks.clear();
    written = sent = 0;
    next = 0;
    ran = 0, began = now(), guessed = 0;
    std::fill(ring.begin(), ring.end(), 0.f);
}
void Out::pause(bool on) {
    std::lock_guard<std::mutex> l(m);
    if (on == paused) return;
    if (on) ran += now() - began; else began = now();
    paused = on;
    guessed = 0;
    if (device) { if (on) waveOutPause(device); else waveOutRestart(device); }
}
bool Out::drained() {
    std::lock_guard<std::mutex> l(m);
    return played() >= sent;
}
double Out::clock() {
    std::lock_guard<std::mutex> l(m);
    if (marks.empty()) return NAN;
    double at = (double)played(), t = now();
    // звуковая карта сообщает время ступеньками по 10 мс, а кадрам нужны ровные часы
    if (!paused && guessed > 0) {
        double soft = guess + (t - guessed) * kRate, off = at - soft;
        if (fabs(off) < kRate * 0.06) at = std::min(soft + off * 0.05, (double)sent);
    }
    guess = at, guessed = t;
    while (marks.size() > 1 && (double)marks[1].at <= at) marks.pop_front();
    return marks[0].media + std::max(at - (double)marks[0].at, 0.0) * marks[0].per / kRate;
}
void Out::samples(float *out, int n) {
    std::lock_guard<std::mutex> l(m);
    long long end = played();
    for (int i = 0; i < n; i++) {
        long long k = end - n + i;
        out[i] = k >= 0 && k > written - (long long)ring.size() ? ring[k & (ring.size() - 1)] : 0;
    }
}
