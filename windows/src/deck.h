// Один открытый файл или поток: чтение, раскодирование, часы.
#pragma once
#include "sound.h"

struct AVFrame;
struct AVPacket;
struct AVFormatContext;
struct AVCodecContext;

struct Picture { // кадр BGRA
    AVFrame *f = nullptr;
    double t = 0, d = 0;
    int w = 0, h = 0, stride = 0;
    const uint8_t *px = nullptr;
    long long id = 0;
    ~Picture();
};
struct Track { int stream; wstring name; string lang; };
struct Cue { double from, to; wstring text; };

struct DeckOptions {
    bool silent = false;   // без звука: сцены Ambient mode
    bool hardware = true;
    bool paused = false;
    double start = 0;
    int maxWidth = 1920, maxHeight = 1080;
    string soundLanguage;
};

class Deck {
public:
    Deck(const string &url, DeckOptions o);
    ~Deck();
    enum { Opening, Ready, Failed };
    std::atomic<int> state{Opening};
    // готово, когда state == Ready
    wstring error, title, artist;
    double duration = 0;
    bool video = false, audio = false, live = false;
    int width = 0, height = 0, rotation = 0;
    double fps = 0;
    string cover;
    vector<Track> audios, subtitles;

    void play(bool on);
    bool playing() const { return !paused; }
    void seek(double t);
    double position();
    bool ended() const { return done; }
    void setVolume(float v) { volume = v; }
    void setSpeed(double v) { speed = v; }
    void setTone(const Tone &t) { std::lock_guard<std::mutex> l(m); tone = t; }
    void setAudio(int track);
    int audioTrack() const { return wantAudio; }
    /// Кадр для этого мгновения; тот же самый, пока не пришло время нового.
    std::shared_ptr<Picture> picture();
    void samples(float *out, int n) { out_.samples(out, n); }
    int dropped() const { return lost; }
    /// Что внутри, для проверок.
    string inside();
    std::atomic<double> decoded{-1};
    std::atomic<int> packets{0}, refused{0}, lastError{0}, skipping{0};
    int shown() const { return drawn; }
    bool onChip() const { return chip; }

private:
    struct Packets {
        std::deque<std::pair<AVPacket *, int>> q;
        size_t bytes = 0;
    };
    string url;
    DeckOptions opt;
    std::atomic<bool> quit{false}, paused, done{false}, eof{false}, videoDone{false}, chip{false};
    std::atomic<int> serial{0}, wantAudio{0}, lost{0}, drawn{0}, videoSerial{-1}, clockSerial{-1};
    bool jumped = false; // после перемотки первый же кадр показываем сразу
    /// Время того, что слышно. После перемотки, пока звук не начат заново, его нет.
    double clock() { return clockSerial == serial ? out_.clock() : NAN; }
    std::atomic<float> volume{1};
    std::atomic<double> speed{1}, target{0}, lastVideo{0};
    std::atomic<double> seekTo{-1};
    std::mutex m;
    std::condition_variable cv;
    Packets sound, frames;
    std::deque<std::shared_ptr<Picture>> ready;
    std::shared_ptr<Picture> current;
    long long ids = 0;
    Tone tone;
    AVFormatContext *format = nullptr;
    int audioStream = -1, videoStream = -1;
    double base = 0;
    Out out_;
    std::thread reader, hearer, viewer;

    static int interrupted(void *p) { return ((Deck *)p)->quit; }
    static void clear(Packets &p);
    void read();
    void hear();
    void view();
    bool open();
    AVPacket *take(Packets &p, int &ser);

};

/// Коротко о файле для плейлиста.
struct Meta { bool ok = false; wstring title, artist; double duration = 0; bool video = false; };
Meta probe(const wstring &path);
/// Громкость по всей длине, 600 столбиков.
/// Весь звук файла: стерео `kRate` вперемежку. Пусто, если не открылся.
vector<short> recordOf(const wstring &path);
vector<float> levelsOf(const wstring &path, const std::atomic<bool> &cancel);
/// Субтитры из файла рядом или из дорожки `stream` самого видео.
vector<Cue> subtitlesOf(const wstring &path, int stream, const std::atomic<bool> &cancel);
