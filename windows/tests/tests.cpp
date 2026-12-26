// Проверки без окон. Первый аргумент: папка с образцами.
#include "../src/deck.h"
#include "../src/paint.h"
#include "../../Sources/CSonora/include/calm.h"
#include <cstdio>

static int bad = 0, all = 0;
#define CHECK(x) do { all++; if (!(x)) { bad++; printf("НЕ ТАК %d: %s\n", __LINE__, #x); } } while (0)

static bool wait(Deck &d, std::function<bool()> f, double s = 8) { double t = now() + s; while (now() < t) { if (f()) return true; d.picture(); Sleep(5); } return false; }

int wmain(int n, wchar_t **a) {
    SetConsoleOutputCP(CP_UTF8);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    // JSON
    Json j;
    CHECK(Json::parse("{\"a\":[1,2.5,-3e2],\"b\":\"\\u041f\\n\\\"\",\"c\":true,\"d\":null}", j));
    CHECK(j["a"].a.size() == 3 && j["a"].a[2].n == -300 && j["b"].s == "П\n\"" && j["c"].flag() && j["нет"].type == Json::Null);
    Json k;
    CHECK(Json::parse(j.dump(), k) && k.dump() == j.dump());
    for (const char *s : {"", "{", "[1,", "{\"a\"}", "{\"a\":1}x", "\"\\u12\"", "nul"}) CHECK(!Json::parse(s, k));
    CHECK(!Json::parse(string(100000, '['), k));
    // ссылки
    CHECK(embed("https://www.youtube.com/watch?v=abc_-1&t=1m5s").start == 65 && embed("https://youtu.be/abc?t=9").id == "abc");
    CHECK(embed("https://youtube.com/shorts/xyz").id == "xyz" && !embed("https://youtube.com/watch?v=a'b").kind && !embed("https://youtube.com/").kind);
    CHECK(embed("https://vk.com/video-1_2").kind == Embed::Frame && !embed("https://vk.com/video").kind && !embed("https://vk.com/feed").kind);
    CHECK(embed("https://vimeo.com/123456/ab").id == "123456?h=ab" && embed("https://twitch.tv/some").id == "channel:\"some\"");
    CHECK(findLinks("смотри (youtu.be/abc), и https://a.b/c!").size() == 2 && findLinks("просто слова C:/x").empty());
    CHECK(linkTitle("https://a.b/My_song%20one.mp3") == L"My song one.mp3");
    CHECK(newer("0.10.0", "0.9.9") && !newer("1.0", "1.0.0") && !newer("0.4.1", "0.4.2"));
    CHECK(clockText(3725) == L"1:02:05" && clockText(NAN) == L"0:00" && clockText(-5) == L"0:00");
    CHECK(isVideoFile(L"C:\\x\\A.MKV") && !isVideoFile(L"a.mp3") && isMediaFile(L"a.FLAC") && !isMediaFile(L"a.txt") && !isMediaFile(L"mp3"));
    CHECK(decodeText("\xCF\xF0\xE8\xE2\xE5\xF2") == "Привет" && decodeText(string("\xFF\xFE\x1F\x04", 4)) == "П" && decodeText("Привет") == "Привет");
    // переводы: вставки попадают на свои места, а без перевода остаётся русский
    CHECK(T(L"{1} из {2}", L"3", L"7") == L"3 из 7" && T(L"Плейлист") == L"Плейлист");
    CHECK(setWords("{\"{1} из {2}\":\"{2} / {1}\",\"Скорость ({slower} медленнее, {faster} быстрее)\":\"{faster} fast, {slower} slow\"}"));
    CHECK(T(L"{1} из {2}", L"3", L"7") == L"7 / 3" && T(L"Скорость ({slower} медленнее, {faster} быстрее)", L"[", L"]") == L"] fast, [ slow");
    CHECK(!setWords("[]"));
    setWords("{}");
    CHECK(isPhotoFile(L"a.JPG") && !isPhotoFile(L"a.mp4") && isPhotoFile(L"b.heic"));
    // настоящие записи: открываются, нужной длины и слышны
    for (const wchar_t *n : {L"rain", L"sea", L"wind", L"fire", L"thunder", L"stream", L"leaves", L"crickets", L"saturn", L"ice"}) {
        vector<short> pcm = recordOf(wstring(L"Sounds\\") + n + L".m4a");
        CHECK(pcm.size() > 2u * 48000 * 50);
        if (pcm.empty()) continue;
        Calm *c = calm_new(7);
        calm_record(c, CALM_ICE, pcm.data(), (int)(pcm.size() / 2));
        calm_volume(c, CALM_ICE, 1);
        float b[2 * 960], top = 0;
        for (int i = 0; i < 1500; i++) { calm_render(c, b, 960); for (float v : b) top = std::max(top, std::isfinite(v) ? fabsf(v) : 99.f); }
        CHECK(top > 0.02f && top <= 1.f);
        calm_free(c);
    }
    // фоновые звуки: каждый слышен, без перегрузки
    for (int k = 0; k < CALM_COUNT; k++) {
        if (k == CALM_ICE) continue; // без записи молчит
        Calm *c = calm_new(7);
        calm_volume(c, k, 1);
        float b[2 * 960], top = 0;
        double sum = 0;
        for (int i = 0; i < 400 && sum < 1; i++) { calm_render(c, b, 960); for (float v : b) sum += v * v, top = std::max(top, std::isfinite(v) ? fabsf(v) : 99.f); }
        if (!(sum > 0.05 && top <= 1.2f)) printf("звук %d: %.3f, пик %.2f\n", k, sum, top);
        CHECK(sum > 0.05 && top <= 1.2f);
        calm_free(c);
    }
    // цвета: любой выбранный читается
    for (int kind = 0; kind < 3; kind++) for (int light = 0; light < 2; light++) for (int c : {0x1d3c5f, 0, 0xffffff, 0x0000ff, 0x280000, 0xfff000, 0x808080}) {
        Look l = makeLook((Kind)kind, light, c);
        for (auto &g : {l.body, l.display, l.raised}) CHECK(contrast(l.accent, g) >= 4.4);
        CHECK(contrast(l.accent, l.onAccent) >= 4.4);
    }
    // спектр: 1 кГц виден в своей полосе; ровный эквалайзер звук не меняет
    float s[2048], out[kBands];
    for (int i = 0; i < 2048; i++) s[i] = sinf(2 * (float)M_PI * 1000 * i / kRate);
    analyze(s, out);
    CHECK(std::max_element(out, out + kBands) - out == 9 || std::max_element(out, out + kBands) - out == 10);
    vector<float> x(960, 0.5f), y = x;
    Filter f;
    Tone t;
    f.run(x.data(), 480, t);
    CHECK(x == y);
    t.on = true;
    t.bands[5] = 12;
    Filter g;
    for (int i = 0; i < 480; i++) x[2 * i] = x[2 * i + 1] = 0.1f * sinf(2 * (float)M_PI * 1000 * i / kRate);
    g.run(x.data(), 480, t);
    CHECK(*std::max_element(x.begin(), x.end()) > 0.25f);

    if (n > 1) {
        SYSTEM_INFO si;
        GetSystemInfo(&si);
        printf("Процессоров %lu\n", si.dwNumberOfProcessors);
        wstring dir = wstring(a[1]) + L"\\";
        CHECK(sha256(dir + L"нет такого") == "" && fileSize(dir + L"нет такого") == -1);
        Pixels px;
        CHECK(loadImage(dir + L"scenes\\p1.jpg", "", px, 400) && px.w == 400 && px.h == 225 && px.d.size() == 400 * 225 * 4);
        vector<string> found;
        collect(dir + L"scenes", found, isPhotoFile);
        CHECK(found.size() == 4);
        for (const wchar_t *name : {L"h264.mp4", L"hevc.mkv", L"av1.mkv", L"vp9.webm", L"mpeg4.avi", L"тема.m4a", L"tone.mp3", L"tone.flac", L"tone.opus", L"tone.wma"}) {
            bool vid = isVideoFile(name);
            DeckOptions o;
            Deck d(utf8(dir + name), o);
            d.setVolume(0);
            bool ok = wait(d, [&] { return d.state != Deck::Opening; });
            CHECK(ok && d.state == Deck::Ready);
            CHECK(d.video == vid && d.duration > 1);
            double from = now(), p0 = d.position();
            bool went = wait(d, [&] { return d.position() > p0 + 1; }, 6);
            double took = now() - from;
            CHECK(went && took > 0.8 && took < 2.5);
            if (vid) CHECK(wait(d, [&] { return d.picture() != nullptr; }, 4));
            d.seek(d.duration * 0.6);
            CHECK(wait(d, [&] { return d.position() > d.duration * 0.6 + 0.2; }, 6));
            if (vid) { // после перемотки картинка догоняет звук
                string trace;
                double told = 0, t0 = now();
                bool ok = wait(d, [&] {
                    auto q = d.picture();
                    if (now() - told > 0.25) { told = now(); char b[80]; snprintf(b, 80, " %.2f:%.2f/%.2f", now() - t0, q ? q->t : -1, d.position()); trace += b; }
                    return q && fabs(q->t - d.position()) < 0.3;
                }, 4);
                CHECK(ok);
                printf("после перемотки%s, показано %d, потеряно %d\n", trace.c_str(), d.shown(), d.dropped());
            }
            d.play(false);
            Sleep(60);
            double still = d.position();
            Sleep(200);
            CHECK(fabs(d.position() - still) < 0.02);
            d.play(true);
            d.setSpeed(2);
            Sleep(400);
            double p1 = d.position(), t1 = now();
            Sleep(700);
            double rate = (d.position() - p1) / (now() - t1);
            CHECK(d.ended() || (rate > 1.7 && rate < 2.3));
            d.seek(d.duration - 0.6);
            CHECK(wait(d, [&] { return d.ended(); }, 6));
            printf("%s: %dx%d %.1f c, скорость %.2f, потеряно %d из %d, видеокарта %d\n", utf8(name).c_str(), d.width, d.height, d.duration, rate, d.dropped(), d.shown() + d.dropped(), (int)d.onChip());
            fflush(stdout);
        }
        { Deck d(utf8(dir + L"broken.mp4"), {}); CHECK(wait(d, [&] { return d.state != Deck::Opening; }) && d.state == Deck::Failed && !d.error.empty()); }
        { Deck d(utf8(dir + L"нет.mp4"), {}); CHECK(wait(d, [&] { return d.state != Deck::Opening; }) && d.error == L"файла больше нет на месте"); }
        for (int i = 0; i < 25; i++) { Deck d(utf8(dir + L"h264.mp4"), {}); if (i % 2) Sleep(i * 6); d.seek(i % 5); } // быстрое закрытие
        { Deck d(utf8(dir + L"h264.mp4"), {}); wait(d, [&] { return d.state == Deck::Ready; }); for (int i = 0; i < 60; i++) d.seek((i * 7 % 10) * 0.8), Sleep(7); d.seek(3); CHECK(wait(d, [&] { auto q = d.picture(); return q && q->t > 2.8 && q->t < 5; })); }
        for (const wchar_t *f : {L"h264.mp4", L"hevc.mkv"}) { // после каждой перемотки картинка появляется
            Deck d(utf8(dir + f), {});
            d.setVolume(0);
            wait(d, [&] { return d.state == Deck::Ready; });
            int stuck = 0;
            for (int i = 0; i < 40; i++) {
                double to = 0.5 + i * 37 % 60 / 10.0;
                d.seek(to);
                if (!wait(d, [&] { auto q = d.picture(); return q && fabs(q->t - d.position()) < 0.3 && fabs(q->t - to) < 2.5; }, 2)) stuck++, printf("%d) %.1f: %s\n", i, to, d.inside().c_str());
                Sleep(i % 7 * 9);
            }
            if (stuck) printf("%s: картинка замерла %d раз из 40\n", utf8(f).c_str(), stuck);
            CHECK(stuck == 0);
            CHECK(d.refused == 0);
        }
        std::atomic<bool> no{false};
        Meta m = probe(dir + L"h264.mp4");
        CHECK(m.ok && m.video && m.duration > 5);
        CHECK(!probe(dir + L"broken.mp4").ok);
        CHECK(levelsOf(dir + L"тема.m4a", no).size() == 600);
        auto c1 = subtitlesOf(dir + L"h264.srt", -1, no);
        CHECK(c1.size() == 2 && c1[0].text == L"Привет\nмир" && fabs(c1[0].from - 1) < 0.01);
        Deck d(utf8(dir + L"hevc.mkv"), {});
        CHECK(wait(d, [&] { return d.state == Deck::Ready; }) && d.audios.size() == 2 && d.subtitles.size() == 1);
        if (!d.subtitles.empty()) CHECK(subtitlesOf(dir + L"hevc.mkv", d.subtitles[0].stream, no).size() == 2);
        d.setAudio(1);
        CHECK(wait(d, [&] { return d.position() > 1; }, 6) && d.audioTrack() == 1);
        string got;
        CHECK(httpGet("https://github.com/shukuroffalisher-star/sonora-media-player/releases/download/ambient/scenes.json", [&](const char *p, size_t z) { got.append(p, z); return true; }) == 200 && Json::parse(got, j) && j.a.size() > 3);
    }
    printf("Проверок %d, не прошло %d\n", all, bad);
    fflush(stdout);
    TerminateProcess(GetCurrentProcess(), bad ? 1 : 0);
}
