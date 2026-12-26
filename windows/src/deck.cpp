#include "deck.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/display.h>
#include <libavutil/hwcontext.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

Picture::~Picture() { av_frame_free(&f); }

static wstring tag(const AVDictionary *d, const char *key) {
    const AVDictionaryEntry *e = d ? av_dict_get(d, key, nullptr, 0) : nullptr;
    return e && e->value[0] ? wide(e->value) : L"";
}
static wstring anyTag(const AVFormatContext *f, const char *key) {
    wstring t = tag(f->metadata, key);
    for (unsigned i = 0; t.empty() && i < f->nb_streams; i++) t = tag(f->streams[i]->metadata, key);
    return t;
}
static bool isCover(const AVStream *s) { return s->disposition & AV_DISPOSITION_ATTACHED_PIC; }
static wstring language(const string &code) {
    static const std::map<string, wstring> names = {
        {"rus", L"Русский"}, {"ru", L"Русский"}, {"eng", L"English"}, {"en", L"English"}, {"uzb", L"O‘zbekcha"}, {"uz", L"O‘zbekcha"},
        {"ukr", L"Українська"}, {"uk", L"Українська"}, {"tur", L"Türkçe"}, {"tr", L"Türkçe"}, {"ger", L"Deutsch"}, {"deu", L"Deutsch"}, {"de", L"Deutsch"},
        {"fre", L"Français"}, {"fra", L"Français"}, {"fr", L"Français"}, {"spa", L"Español"}, {"es", L"Español"}, {"jpn", L"日本語"}, {"ja", L"日本語"}};
    auto i = names.find(code);
    return i == names.end() ? wide(code) : i->second;
}
static vector<Track> tracks(const AVFormatContext *f, AVMediaType type) {
    vector<Track> out;
    for (unsigned i = 0; i < f->nb_streams; i++) {
        AVStream *s = f->streams[i];
        if (s->codecpar->codec_type != type || isCover(s)) continue;
        if (type == AVMEDIA_TYPE_SUBTITLE) { // картинками не показываем
            const AVCodecDescriptor *d = avcodec_descriptor_get(s->codecpar->codec_id);
            if (!d || !(d->props & AV_CODEC_PROP_TEXT_SUB)) continue;
        }
        Track t{(int)i, tag(s->metadata, "title"), utf8(tag(s->metadata, "language"))};
        wstring l = t.lang.empty() || t.lang == "und" ? L"" : language(t.lang);
        if (t.name.empty()) t.name = l.empty() ? T(L"Дорожка {1}", std::to_wstring(out.size() + 1)) : l;
        else if (!l.empty()) t.name = l + L", " + t.name;
        out.push_back(t);
    }
    return out;
}
static double lengthOf(const AVFormatContext *f) { return f->duration == AV_NOPTS_VALUE ? 0 : std::max(0.0, f->duration / (double)AV_TIME_BASE); }

static AVPixelFormat pick(AVCodecContext *c, const AVPixelFormat *list) {
    for (const AVPixelFormat *p = list; c->hw_device_ctx && *p != AV_PIX_FMT_NONE; p++) {
        AVHWDeviceType t = ((AVHWDeviceContext *)c->hw_device_ctx->data)->type;
        if ((t == AV_HWDEVICE_TYPE_D3D11VA && *p == AV_PIX_FMT_D3D11) || (t == AV_HWDEVICE_TYPE_DXVA2 && *p == AV_PIX_FMT_DXVA2_VLD)) return *p;
    }
    for (const AVPixelFormat *p = list; *p != AV_PIX_FMT_NONE; p++)
        if (!(av_pix_fmt_desc_get(*p)->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *p;
    return AV_PIX_FMT_NONE;
}
static AVCodecContext *decoder(AVStream *s, bool hardware) {
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return nullptr;
    AVCodecContext *c = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(c, s->codecpar);
    c->pkt_timebase = s->time_base;
    if (c->codec_type == AVMEDIA_TYPE_VIDEO) {
        c->thread_count = 0;
        c->get_format = pick;
        if (hardware)
            for (AVHWDeviceType t : {AV_HWDEVICE_TYPE_D3D11VA, AV_HWDEVICE_TYPE_DXVA2})
                if (av_hwdevice_ctx_create(&c->hw_device_ctx, t, nullptr, nullptr, 0) >= 0) break;
    }
    if (avcodec_open2(c, codec, nullptr) < 0) avcodec_free_context(&c);
    return c;
}
static void quiet() {
    static std::once_flag once;
    std::call_once(once, [] { av_log_set_level(AV_LOG_QUIET); });
}

Deck::Deck(const string &u, DeckOptions o) : url(u), opt(o), paused(o.paused), out_(o.silent) {
    quiet();
    target = o.start;
    out_.pause(paused);
    reader = std::thread([this] { read(); });
}
Deck::~Deck() {
    quit = true;
    cv.notify_all();
    if (reader.joinable()) reader.join();
    clear(sound), clear(frames);
    avformat_close_input(&format);
}
void Deck::clear(Packets &p) {
    for (auto &x : p.q) av_packet_free(&x.first);
    p.q.clear();
    p.bytes = 0;
}

bool Deck::open() {
    format = avformat_alloc_context();
    format->interrupt_callback = {interrupted, this};
    AVDictionary *d = nullptr;
    if (url.compare(0, 4, "http") == 0) {
        av_dict_set(&d, "rw_timeout", "15000000", 0);
        av_dict_set(&d, "reconnect", "1", 0);
        av_dict_set(&d, "reconnect_streamed", "1", 0);
        av_dict_set(&d, "reconnect_delay_max", "5", 0);
    }
    int e = avformat_open_input(&format, url.c_str(), nullptr, &d);
    av_dict_free(&d);
    if (e >= 0) e = avformat_find_stream_info(format, nullptr);
    if (e < 0) {
        error = e == AVERROR(ENOENT)                                        ? T(L"файла больше нет на месте")
                : e == AVERROR(EACCES)                                      ? T(L"нет прав прочитать этот файл")
                : e == AVERROR_HTTP_NOT_FOUND || e == AVERROR_HTTP_OTHER_4XX ? T(L"по этой ссылке ничего нет")
                : isLink(url)                                               ? T(L"сайт не отвечает, проверьте ссылку и интернет")
                                                                            : T(L"файл повреждён или это не музыка и не видео");
        return false;
    }
    base = format->start_time == AV_NOPTS_VALUE ? 0 : format->start_time / (double)AV_TIME_BASE;
    duration = lengthOf(format);
    live = isLink(url) && duration <= 0;
    title = anyTag(format, "title"), artist = anyTag(format, "artist");
    if (title.empty()) title = anyTag(format, "icy-name");
    audios = tracks(format, AVMEDIA_TYPE_AUDIO);
    subtitles = tracks(format, AVMEDIA_TYPE_SUBTITLE);
    for (unsigned i = 0; i < format->nb_streams; i++) {
        AVStream *s = format->streams[i];
        s->discard = AVDISCARD_ALL;
        if (isCover(s) && s->attached_pic.size > 0 && cover.empty()) cover.assign((char *)s->attached_pic.data, s->attached_pic.size);
    }
    for (unsigned i = 0; i < format->nb_streams && videoStream < 0; i++) {
        AVStream *s = format->streams[i];
        if (s->codecpar->codec_type != AVMEDIA_TYPE_VIDEO || isCover(s) || s->codecpar->width <= 0) continue;
        if (!avcodec_find_decoder(s->codecpar->codec_id)) continue;
        videoStream = (int)i;
        s->discard = AVDISCARD_DEFAULT;
        AVRational shape = av_guess_sample_aspect_ratio(format, s, nullptr);
        width = (int)lround(s->codecpar->width * (shape.num > 0 && shape.den > 0 ? av_q2d(shape) : 1));
        height = s->codecpar->height;
        AVRational r = av_guess_frame_rate(format, s, nullptr);
        fps = r.num > 0 && r.den > 0 ? av_q2d(r) : 25;
        const AVPacketSideData *mat = av_packet_side_data_get(s->codecpar->coded_side_data, s->codecpar->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
        if (mat) {
            double turn = -av_display_rotation_get((const int32_t *)mat->data);
            if (!std::isnan(turn)) rotation = ((int)lround(turn / 90) * 90 % 360 + 360) % 360;
        }
        video = true;
    }
    if (!opt.silent && !audios.empty()) {
        int n = 0;
        for (size_t i = 0; i < audios.size(); i++) if (!opt.soundLanguage.empty() && audios[i].lang == opt.soundLanguage) { n = (int)i; break; }
        wantAudio = n;
        audioStream = audios[n].stream;
        format->streams[audioStream]->discard = AVDISCARD_DEFAULT;
        audio = true;
    } else wantAudio = -1;
    if (!video && !audio) { error = T(L"в файле нет звука и видео"); return false; }
    if (duration > 0 && target >= duration - 0.5) target = 0;
    if (target > 0.01) seekTo = target.load();
    return true;
}

void Deck::play(bool on) {
    paused = !on;
    out_.pause(!on);
    cv.notify_all();
}
void Deck::seek(double t) {
    std::lock_guard<std::mutex> l(m);
    if (duration > 0) t = std::min(t, std::max(duration - 0.1, 0.0));
    seekTo = std::max(t, 0.0);
    target = seekTo.load();
    done = false;
    cv.notify_all();
}
double Deck::position() {
    { std::lock_guard<std::mutex> l(m); if (seekTo >= 0) return seekTo; }
    if (state != Ready) return target;
    double t = clock();
    if (std::isnan(t)) t = target;
    return duration > 0 ? std::min(std::max(t, 0.0), duration) : std::max(t, 0.0);
}
void Deck::setAudio(int n) {
    if (n < 0 || n >= (int)audios.size() || n == wantAudio) return;
    double at = position();
    wantAudio = n;
    seek(at);
}

void Deck::read() {
    if (!open()) { state = Failed; return; }
    state = Ready;
    hearer = std::thread([this] { hear(); });
    if (video) viewer = std::thread([this] { view(); });
    AVPacket *p = av_packet_alloc();
    int troubles = 0;
    while (!quit) {
        double to = -1;
        {
            std::unique_lock<std::mutex> l(m);
            to = seekTo;
            if (to < 0) {
                bool enough = sound.bytes + frames.bytes > (48u << 20) ||
                              ((!audio || sound.q.size() > 120) && (!video || frames.q.size() > 60));
                if (eof || enough) { cv.wait_for(l, std::chrono::milliseconds(20)); continue; }
            }
        }
        if (to >= 0) {
            int a = audio && wantAudio >= 0 ? audios[wantAudio].stream : -1;
            if (a != audioStream) {
                std::lock_guard<std::mutex> l(m);
                if (audioStream >= 0) format->streams[audioStream]->discard = AVDISCARD_ALL;
                format->streams[a]->discard = AVDISCARD_DEFAULT;
                audioStream = a;
            }
            int64_t t = llround((to + base) * AV_TIME_BASE);
            int e = avformat_seek_file(format, -1, INT64_MIN, t, t, 0);
            if (e < 0) e = av_seek_frame(format, -1, t, AVSEEK_FLAG_BACKWARD);
            if (e < 0) av_seek_frame(format, -1, t, AVSEEK_FLAG_ANY);
            std::lock_guard<std::mutex> l(m);
            clear(sound), clear(frames), ready.clear();
            eof = false, videoDone = false, done = false;
            target = to;
            lastVideo = 0;
            jumped = true;
            serial++;
            if (seekTo == to) seekTo = -1;
            cv.notify_all();
            continue;
        }
        int e = av_read_frame(format, p);
        if (e < 0) {
            if (quit) break;
            if (e == AVERROR(EAGAIN)) { Sleep(5); continue; }
            // битый кусок посередине пропускаем, но не вечно
            if (e != AVERROR_EOF && !(format->pb && format->pb->eof_reached) && ++troubles < 50) { Sleep(10); continue; }
            eof = true;
            cv.notify_all();
            continue;
        }
        troubles = 0;
        std::lock_guard<std::mutex> l(m);
        Packets *to2 = p->stream_index == audioStream ? &sound : p->stream_index == videoStream ? &frames : nullptr;
        if (to2 && seekTo < 0) {
            AVPacket *x = av_packet_alloc();
            av_packet_move_ref(x, p);
            to2->bytes += x->size + 64;
            to2->q.emplace_back(x, serial.load());
            cv.notify_all();
        } else av_packet_unref(p);
    }
    av_packet_free(&p);
    if (hearer.joinable()) hearer.join();
    if (viewer.joinable()) viewer.join();
}

AVPacket *Deck::take(Packets &p, int &ser) {
    std::unique_lock<std::mutex> l(m);
    if (p.q.empty()) { cv.wait_for(l, std::chrono::milliseconds(10)); if (p.q.empty()) return nullptr; }
    AVPacket *x = p.q.front().first;
    ser = p.q.front().second;
    p.q.pop_front();
    p.bytes -= x->size + 64;
    cv.notify_all();
    return x;
}

namespace {
/// Меняет скорость, не меняя высоту голоса.
struct Tempo {
    AVFilterGraph *g = nullptr;
    AVFilterContext *in = nullptr, *out = nullptr;
    double rate = 1;
    long long pts = 0;
    AVFrame *f = av_frame_alloc();
    ~Tempo() { avfilter_graph_free(&g); av_frame_free(&f); }
    void reset() { avfilter_graph_free(&g); }
    bool make(double r) {
        reset();
        g = avfilter_graph_alloc();
        rate = r, pts = 0;
        string chain;
        double left = r;
        while (left > 2) chain += "atempo=2,", left /= 2;
        while (left < 0.5) chain += "atempo=0.5,", left /= 0.5;
        char b[40];
        snprintf(b, 40, "%d", (int)lround(left * 1000));
        char *end = nullptr;
        long mil = strtol(b, &end, 10);
        snprintf(b, 40, "atempo=%ld.%03ld", mil / 1000, mil % 1000);
        chain += b;
        chain += ",aformat=sample_fmts=flt:channel_layouts=stereo";
        AVFilterInOut *i = nullptr, *o = nullptr;
        bool ok = avfilter_graph_create_filter(&in, avfilter_get_by_name("abuffer"), "in", "sample_rate=48000:sample_fmt=flt:channel_layout=stereo:time_base=1/48000", nullptr, g) >= 0 &&
                  avfilter_graph_create_filter(&out, avfilter_get_by_name("abuffersink"), "out", nullptr, nullptr, g) >= 0;
        if (ok) {
            i = avfilter_inout_alloc(), o = avfilter_inout_alloc();
            o->name = av_strdup("in"), o->filter_ctx = in, o->pad_idx = 0, o->next = nullptr;
            i->name = av_strdup("out"), i->filter_ctx = out, i->pad_idx = 0, i->next = nullptr;
            ok = avfilter_graph_parse_ptr(g, chain.c_str(), &i, &o, nullptr) >= 0 && avfilter_graph_config(g, nullptr) >= 0;
            avfilter_inout_free(&i), avfilter_inout_free(&o);
        }
        if (!ok) reset();
        return ok;
    }
    void run(const vector<float> &x, vector<float> &y) {
        f->format = AV_SAMPLE_FMT_FLT, f->sample_rate = kRate, f->nb_samples = (int)x.size() / 2;
        av_channel_layout_default(&f->ch_layout, 2);
        f->pts = pts;
        pts += f->nb_samples;
        if (av_frame_get_buffer(f, 0) >= 0) {
            memcpy(f->data[0], x.data(), x.size() * 4);
            if (av_buffersrc_add_frame(in, f) < 0) av_frame_unref(f);
        }
        y.clear();
        while (av_buffersink_get_frame(out, f) >= 0) {
            const float *s = (const float *)f->data[0];
            y.insert(y.end(), s, s + 2 * f->nb_samples);
            av_frame_unref(f);
        }
    }
};
/// Любой звук в стерео 48 кГц.
struct Mixer {
    SwrContext *swr = nullptr;
    int rate = 0, format = -1, channels = 0;
    ~Mixer() { swr_free(&swr); }
    void reset() { swr_free(&swr); }
    bool run(AVFrame *a, vector<float> &y) {
        y.clear();
        if (a && (a->sample_rate <= 0 || a->ch_layout.nb_channels <= 0)) return true;
        if (a && (!swr || rate != a->sample_rate || format != a->format || channels != a->ch_layout.nb_channels)) {
            swr_free(&swr);
            if (a->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) {
                int n = a->ch_layout.nb_channels;
                av_channel_layout_uninit(&a->ch_layout);
                av_channel_layout_default(&a->ch_layout, n);
            }
            AVChannelLayout stereo;
            av_channel_layout_default(&stereo, 2);
            if (swr_alloc_set_opts2(&swr, &stereo, AV_SAMPLE_FMT_FLT, kRate, &a->ch_layout, (AVSampleFormat)a->format, a->sample_rate, 0, nullptr) < 0 || swr_init(swr) < 0) { swr_free(&swr); return false; }
            rate = a->sample_rate, format = a->format, channels = a->ch_layout.nb_channels;
        }
        if (!swr) return true;
        int most = swr_get_out_samples(swr, a ? a->nb_samples : 0);
        if (most <= 0) return true;
        y.resize((size_t)most * 2);
        uint8_t *to[1] = {(uint8_t *)y.data()};
        int n = swr_convert(swr, to, most, a ? (const uint8_t **)a->extended_data : nullptr, a ? a->nb_samples : 0);
        y.resize(n > 0 ? (size_t)n * 2 : 0);
        return n >= 0;
    }
};
}

void Deck::hear() {
    AVCodecContext *c = nullptr;
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST); // звук важнее картинки
    int opened = -1, ser = -1;
    AVFrame *a = av_frame_alloc();
    Mixer mixer;
    Tempo tempo;
    Filter filter;
    double at = 0, owed = 0; // время следующего отсчёта; запись, уже отданная в ускоритель
    bool first = true, drained = false;
    vector<float> x, y;
    float loud = 0;
    auto stop = [&] { return quit || serial != ser || seekTo >= 0; };
    // `n` кадров в `x`, которые начинаются в `at`
    auto give = [&] {
        int n = (int)x.size() / 2;
        if (!n) return;
        double media = (double)n / kRate, sp = speed;
        const vector<float> *z = &x;
        double from = at, per = 1;
        if (fabs(sp - 1) > 0.001) {
            if (!tempo.g || tempo.rate != sp) tempo.make(sp), owed = 0;
            if (tempo.g) {
                tempo.run(x, y);
                z = &y;
                from = at - owed;
                owed += media;
                double out = (double)(y.size() / 2) / kRate;
                per = sp;
                owed = std::max(owed - out * sp, 0.0);
            }
        } else if (tempo.g) tempo.reset(), owed = 0;
        at += media;
        if (z->empty()) return;
        vector<float> w = *z;
        Tone t;
        { std::lock_guard<std::mutex> l(m); t = tone; }
        int k = (int)w.size() / 2;
        filter.run(w.data(), k, t);
        float want = volume;
        for (int i = 0; i < k; i++) {
            loud += (want - loud) * 0.002f;
            w[2 * i] *= loud, w[2 * i + 1] *= loud;
        }
        out_.write(w.data(), k, from, per, stop);
    };
    auto silence = [&](double seconds) {
        while (seconds > 0.0005 && !stop()) {
            int n = std::max(1, (int)(std::min(seconds, 0.02) * kRate));
            x.assign((size_t)n * 2, 0.f);
            give();
            seconds -= (double)n / kRate;
        }
    };
    auto accept = [&](double t) { // готовый кусок в `x` со временем `t`
        if (x.empty()) return;
        double len = (double)(x.size() / 2) / kRate;
        if (std::isnan(t)) t = at;
        if (first && live) { at = t; first = false; }
        if (t + len <= at - (first ? 0 : 0.2)) return; // раньше места, куда перешли
        if (first && t < at) {
            size_t cut = std::min((size_t)((at - t) * kRate) * 2, x.size());
            x.erase(x.begin(), x.begin() + cut);
        } else if (t > at + (first ? 0.005 : 0.1)) {
            if (t - at < 10) { vector<float> keep; keep.swap(x); silence(t - at); x.swap(keep); } else at = t;
        }
        first = false;
        give();
    };
    while (!quit) {
        if (serial != ser) {
            ser = serial;
            out_.flush();
            clockSerial = ser;
            mixer.reset(), tempo.reset();
            at = target, owed = 0, first = true, drained = false;
            loud = 0;
            int want;
            { std::lock_guard<std::mutex> l(m); want = audioStream; }
            if (want != opened) {
                avcodec_free_context(&c);
                c = want >= 0 ? decoder(format->streams[want], false) : nullptr;
                opened = want;
            } else if (c) avcodec_flush_buffers(c);
        }
        if (done) { Sleep(10); continue; }
        if (c && !drained) {
            int s = ser;
            AVPacket *p = take(sound, s);
            if (p && s != ser) { av_packet_free(&p); continue; }
            bool last = false;
            if (!p) {
                std::lock_guard<std::mutex> l(m);
                last = eof && sound.q.empty() && serial == ser && seekTo < 0;
            }
            if (!p && !last) continue;
            // «пока занят» значит: заберите готовое и пришлите тот же кусок ещё раз
            int e, tries = 0;
            do {
                e = avcodec_send_packet(c, p);
                while (!stop() && avcodec_receive_frame(c, a) >= 0) {
                    double t = a->best_effort_timestamp == AV_NOPTS_VALUE ? NAN : a->best_effort_timestamp * av_q2d(c->pkt_timebase) - base;
                    if (mixer.swr) t -= swr_get_delay(mixer.swr, kRate) / (double)kRate;
                    if (mixer.run(a, x)) accept(t);
                    av_frame_unref(a);
                }
            } while (e == AVERROR(EAGAIN) && !stop() && ++tries < 100);
            av_packet_free(&p);
            if (last && !stop()) {
                mixer.run(nullptr, x);
                if (!x.empty()) give();
                drained = true;
            }
            continue;
        }
        // звука нет или он кончился раньше картинки: время ведёт тишина
        if (video && !(videoDone && videoSerial == ser && at >= lastVideo)) { silence(0.02); continue; }
        if (!video && !eof) { Sleep(5); continue; }
        out_.finish();
        while (!stop() && !out_.drained()) Sleep(5);
        if (!stop()) done = true;
    }
    av_frame_free(&a);
    avcodec_free_context(&c);
}

void Deck::view() {
    AVStream *s = format->streams[videoStream];
    AVCodecContext *c = decoder(s, opt.hardware);
    if (!c) { videoDone = true; videoSerial = serial.load(); return; }
    AVFrame *v = av_frame_alloc(), *soft = av_frame_alloc();
    SwsContext *sws = nullptr;
    int key[5] = {};
    int ser = -1;
    double last = NAN, step = 1 / std::max(fps, 1.0), given = 0;
    bool end = false;
    auto stop = [&] { return quit || serial != ser || seekTo >= 0; };
    auto show = [&](AVFrame *f, double t, double d) {
        AVFrame *use = f;
        chip = f->hw_frames_ctx != nullptr;
        if (chip) {
            av_frame_unref(soft);
            if (av_hwframe_transfer_data(soft, f, 0) < 0) return false;
            soft->colorspace = f->colorspace, soft->color_range = f->color_range;
            use = soft;
        }
        // больше экрана кадр не нужен
        double k = std::min({1.0, (double)opt.maxWidth / std::max(width, 1), (double)opt.maxHeight / std::max(height, 1)});
        if (rotation % 180) k = std::min({1.0, (double)opt.maxHeight / std::max(width, 1), (double)opt.maxWidth / std::max(height, 1)});
        int w = std::max(2, (int)lround(use->width * k) & ~1), h = std::max(2, (int)lround(use->height * k) & ~1);
        int fresh[5] = {use->width, use->height, use->format, w, h};
        if (!sws || memcmp(key, fresh, sizeof key)) {
            sws_freeContext(sws);
            sws = sws_alloc_context();
            av_opt_set_int(sws, "srcw", use->width, 0), av_opt_set_int(sws, "srch", use->height, 0);
            av_opt_set_int(sws, "src_format", use->format, 0);
            av_opt_set_int(sws, "dstw", w, 0), av_opt_set_int(sws, "dsth", h, 0);
            av_opt_set_int(sws, "dst_format", AV_PIX_FMT_BGRA, 0);
            av_opt_set_int(sws, "sws_flags", w == use->width ? SWS_POINT : SWS_FAST_BILINEAR, 0);
            av_opt_set_int(sws, "threads", 0, 0);
            const AVPixFmtDescriptor *pd = av_pix_fmt_desc_get((AVPixelFormat)use->format);
            bool full = use->color_range == AVCOL_RANGE_JPEG || use->format == AV_PIX_FMT_YUVJ420P || (pd && pd->flags & AV_PIX_FMT_FLAG_RGB);
            int space = use->colorspace == AVCOL_SPC_UNSPECIFIED || use->colorspace == AVCOL_SPC_RGB ? (use->height > 576 ? SWS_CS_ITU709 : SWS_CS_ITU601) : use->colorspace;
            if (sws_init_context(sws, nullptr, nullptr) < 0) { sws_freeContext(sws); sws = nullptr; return false; }
            sws_setColorspaceDetails(sws, sws_getCoefficients(space), full, sws_getCoefficients(SWS_CS_DEFAULT), 1, 0, 1 << 16, 1 << 16);
            memcpy(key, fresh, sizeof key);
        }
        auto p = std::make_shared<Picture>();
        p->f = av_frame_alloc();
        p->f->format = AV_PIX_FMT_BGRA, p->f->width = w, p->f->height = h;
        if (av_frame_get_buffer(p->f, 32) < 0 || sws_scale_frame(sws, p->f, use) < 0) return false;
        p->t = t, p->d = d, p->w = w, p->h = h, p->stride = p->f->linesize[0], p->px = p->f->data[0];
        std::unique_lock<std::mutex> l(m);
        while (ready.size() >= 4 && !stop()) cv.wait_for(l, std::chrono::milliseconds(10));
        if (stop()) return true;
        p->id = ++ids;
        ready.push_back(p);
        lastVideo = t + d;
        given = now();
        return true;
    };
    while (!quit) {
        if (serial != ser) {
            ser = serial;
            avcodec_flush_buffers(c);
            last = NAN, end = false;
        }
        if (end) { Sleep(10); continue; }
        int q = ser;
        AVPacket *p = take(frames, q);
        if (p && q != ser) { // перемотали только что: это уже ключевой кадр нового места, терять его нельзя
            ser = q;
            avcodec_flush_buffers(c);
            last = NAN, end = false;
        }
        bool fin = false;
        if (!p) {
            std::lock_guard<std::mutex> l(m);
            fin = eof && frames.q.empty() && serial == ser && seekTo < 0;
            if (!fin) continue;
        }
        // «пока занят» значит: заберите готовое и пришлите тот же кусок ещё раз
        int e, tries = 0;
        do {
            e = avcodec_send_packet(c, p);
            while (!stop() && avcodec_receive_frame(c, v) >= 0) {
                double t = v->best_effort_timestamp == AV_NOPTS_VALUE ? NAN : v->best_effort_timestamp * av_q2d(c->pkt_timebase) - base;
                if (std::isnan(t)) t = std::isnan(last) ? target.load() : last + step;
                double d = v->duration > 0 ? v->duration * av_q2d(c->pkt_timebase) : step;
                last = t;
                decoded = t, skipping = c->skip_frame;
                if (!live && t + d <= target) { // до места перемотки спешим: ненужные кадры не считаем
                    c->skip_frame = t < target - 0.3 ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
                    av_frame_unref(v);
                    continue;
                }
                // не успеваем: опоздавшие кадры не готовим, но картинка не замирает
                double clock = this->clock();
                bool late = !paused && !std::isnan(clock) && t + d < clock - 0.03 && now() - given < 0.2;
                // отстали на четверть секунды: догоняем до конца, иначе губы так и не попадут в звук
                double lag = paused || std::isnan(clock) ? 0 : clock - t;
                c->skip_frame = lag > (c->skip_frame == AVDISCARD_NONREF ? 0.05 : 0.25) ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
                if (late) lost++;
                else if (!show(v, t, d) && c->hw_device_ctx) {
                    // видеочип подвёл: дальше считает процессор
                    av_frame_unref(v);
                    avcodec_free_context(&c);
                    c = decoder(s, false);
                    if (!c) { videoDone = true; videoSerial = ser; av_frame_free(&v), av_frame_free(&soft); sws_freeContext(sws); return; }
                    double back = position();
                    seek(back);
                    break;
                }
                av_frame_unref(v);
            }
        } while (e == AVERROR(EAGAIN) && !stop() && ++tries < 100);
        av_packet_free(&p);
        packets++;
        if (e < 0 && !fin && !stop()) refused++, lastError = e;
        if (fin && !stop()) { end = true; videoDone = true; videoSerial = ser; }
    }
    av_frame_free(&v), av_frame_free(&soft);
    sws_freeContext(sws);
    avcodec_free_context(&c);
}

string Deck::inside() {
    std::lock_guard<std::mutex> l(m);
    char b[300];
    snprintf(b, 300, "очередь %d и %d, готово %d (%.2f), сейчас %.2f, раскодировано до %.2f, пакетов %d, отказов %d (%d), конец %d %d, перемотка %d %.2f, цель %.2f, часы %.2f, пропуск %d, чип %d",
             (int)frames.q.size(), (int)sound.q.size(), (int)ready.size(), ready.empty() ? -1 : ready.front()->t, current ? current->t : -1, decoded.load(), packets.load(), refused.load(), lastError.load(), (int)eof, (int)videoDone, serial.load(), seekTo.load(), target.load(), out_.clock(), skipping.load(), (int)chip);
    return b;
}
std::shared_ptr<Picture> Deck::picture() {
    if (state != Ready || !video) return nullptr;
    double t = position();
    std::lock_guard<std::mutex> l(m);
    bool took = false;
    while (!ready.empty() && (ready.front()->t <= t + 0.002 || !current || jumped || live)) {
        jumped = false;
        if (took) lost++;
        current = ready.front();
        ready.pop_front();
        took = true;
        if (live && ready.size() < 2) break;
    }
    if (took) drawn++, cv.notify_all();
    return current;
}

// сведения о файле

static AVFormatContext *quickOpen(const wstring &path, const std::atomic<bool> *cancel) {
    quiet();
    AVFormatContext *f = avformat_alloc_context();
    f->interrupt_callback = {[](void *p) -> int { return p && *(const std::atomic<bool> *)p; }, (void *)cancel};
    if (avformat_open_input(&f, utf8(path).c_str(), nullptr, nullptr) < 0) return nullptr;
    if (avformat_find_stream_info(f, nullptr) < 0) avformat_close_input(&f);
    return f;
}
Meta probe(const wstring &path) {
    Meta m;
    AVFormatContext *f = quickOpen(path, nullptr);
    if (!f) return m;
    m.title = anyTag(f, "title"), m.artist = anyTag(f, "artist"), m.duration = lengthOf(f);
    for (unsigned i = 0; i < f->nb_streams; i++) {
        AVMediaType t = f->streams[i]->codecpar->codec_type;
        if (t == AVMEDIA_TYPE_AUDIO) m.ok = true;
        if (t == AVMEDIA_TYPE_VIDEO && !isCover(f->streams[i])) m.ok = m.video = true;
    }
    avformat_close_input(&f);
    return m;
}
vector<float> levelsOf(const wstring &path, const std::atomic<bool> &cancel) {
    constexpr int N = 600;
    vector<float> out;
    AVFormatContext *f = quickOpen(path, &cancel);
    if (!f) return out;
    double length = lengthOf(f);
    int n = av_find_best_stream(f, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
    AVCodecContext *c = n >= 0 && length > 0 ? decoder(f->streams[n], false) : nullptr;
    if (c) {
        for (unsigned i = 0; i < f->nb_streams; i++) f->streams[i]->discard = (int)i == n ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
        double base = f->start_time == AV_NOPTS_VALUE ? 0 : f->start_time / (double)AV_TIME_BASE;
        vector<double> sum(N);
        vector<long long> count(N);
        AVPacket *p = av_packet_alloc();
        AVFrame *a = av_frame_alloc();
        Mixer mixer;
        vector<float> x;
        double at = 0;
        bool more = true;
        while (more && !cancel) {
            more = av_read_frame(f, p) >= 0;
            if (more && p->stream_index != n) { av_packet_unref(p); continue; }
            avcodec_send_packet(c, more ? p : nullptr);
            av_packet_unref(p);
            while (avcodec_receive_frame(c, a) >= 0) {
                if (a->best_effort_timestamp != AV_NOPTS_VALUE) at = a->best_effort_timestamp * av_q2d(c->pkt_timebase) - base;
                mixer.run(a, x);
                for (size_t i = 0; i + 1 < x.size(); i += 8) { // четверти отсчётов хватает
                    int k = std::min(std::max((int)((at + (double)(i / 2) / kRate) / length * N), 0), N - 1);
                    float s = (x[i] + x[i + 1]) / 2;
                    sum[k] += s * s, count[k]++;
                }
                at += (double)(x.size() / 2) / kRate;
                av_frame_unref(a);
            }
        }
        av_packet_free(&p), av_frame_free(&a), avcodec_free_context(&c);
        if (!cancel) {
            out.resize(N);
            for (int i = 0; i < N; i++) out[i] = count[i] ? (float)sqrt(sum[i] / (double)count[i]) : 0;
        }
    }
    avformat_close_input(&f);
    return out;
}

vector<short> recordOf(const wstring &path) {
    vector<short> out;
    AVFormatContext *f = quickOpen(path, nullptr);
    if (!f) return out;
    int n = av_find_best_stream(f, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
    AVCodecContext *c = n >= 0 ? decoder(f->streams[n], false) : nullptr;
    if (c) {
        AVPacket *p = av_packet_alloc();
        AVFrame *a = av_frame_alloc();
        Mixer mixer;
        vector<float> x;
        out.reserve((size_t)(std::min(std::max(lengthOf(f), 0.0), 600.0) * kRate) * 2 + 8192);
        for (bool more = true; more;) {
            more = av_read_frame(f, p) >= 0;
            if (more && p->stream_index != n) { av_packet_unref(p); continue; }
            avcodec_send_packet(c, more ? p : nullptr);
            av_packet_unref(p);
            while (avcodec_receive_frame(c, a) >= 0) {
                mixer.run(a, x);
                for (float v : x) out.push_back((short)(std::min(std::max(v, -1.f), 1.f) * 32767));
                av_frame_unref(a);
            }
        }
        av_packet_free(&p), av_frame_free(&a), avcodec_free_context(&c);
    }
    avformat_close_input(&f);
    return out;
}

/// Убирает разметку: «{\i1}», «<b>», служебные поля ASS.
static wstring plain(const char *text, bool ass) {
    string s = text;
    if (ass) for (int i = 0; i < 8; i++) { size_t k = s.find(','); if (k == string::npos) break; s = s.substr(k + 1); }
    string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '{' && i + 1 < s.size() && s[i + 1] == '\\') { while (i < s.size() && s[i] != '}') i++; continue; }
        if (s[i] == '<') { size_t k = s.find('>', i); if (k != string::npos && k - i < 60) { i = k; continue; } }
        if (s[i] == '\\' && i + 1 < s.size() && (s[i + 1] == 'N' || s[i + 1] == 'n')) { out += '\n'; i++; continue; }
        if (s[i] == '\\' && i + 1 < s.size() && s[i + 1] == 'h') { out += ' '; i++; continue; }
        if (s[i] != '\r') out += s[i];
    }
    while (!out.empty() && (out.back() == '\n' || out.back() == ' ')) out.pop_back();
    return wide(out);
}
vector<Cue> subtitlesOf(const wstring &path, int stream, const std::atomic<bool> &cancel) {
    struct Memory { string d; size_t at = 0; } mem;
    vector<Cue> out;
    AVFormatContext *f = nullptr;
    AVIOContext *io = nullptr;
    if (stream < 0) {
        // отдельный файл сначала переводим в UTF-8
        string raw;
        if (!readFile(path, raw)) return out;
        mem.d = decodeText(raw);
        quiet();
        f = avformat_alloc_context();
        io = avio_alloc_context((unsigned char *)av_malloc(32768), 32768, 0, &mem,
            [](void *p, uint8_t *b, int n) -> int {
                Memory *m = (Memory *)p;
                size_t k = std::min((size_t)n, m->d.size() - m->at);
                if (!k) return AVERROR_EOF;
                memcpy(b, m->d.data() + m->at, k);
                m->at += k;
                return (int)k;
            }, nullptr,
            [](void *p, int64_t to, int how) -> int64_t {
                Memory *m = (Memory *)p;
                if (how == AVSEEK_SIZE) return (int64_t)m->d.size();
                int64_t t = how == SEEK_CUR ? (int64_t)m->at + to : how == SEEK_END ? (int64_t)m->d.size() + to : to;
                if (t < 0 || t > (int64_t)m->d.size()) return -1;
                m->at = (size_t)t;
                return t;
            });
        f->pb = io;
        f->flags |= AVFMT_FLAG_CUSTOM_IO;
        if (avformat_open_input(&f, utf8(fileName(path)).c_str(), nullptr, nullptr) < 0) f = nullptr;
        else avformat_find_stream_info(f, nullptr);
        if (f) stream = av_find_best_stream(f, AVMEDIA_TYPE_SUBTITLE, -1, -1, nullptr, 0);
    } else f = quickOpen(path, &cancel);
    if (f && stream >= 0 && stream < (int)f->nb_streams) {
        AVStream *s = f->streams[stream];
        for (unsigned i = 0; i < f->nb_streams; i++) f->streams[i]->discard = (int)i == stream ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
        double base = f->start_time == AV_NOPTS_VALUE || io ? 0 : f->start_time / (double)AV_TIME_BASE;
        AVCodecContext *c = decoder(s, false);
        AVPacket *p = av_packet_alloc();
        while (c && !cancel && av_read_frame(f, p) >= 0) {
            AVSubtitle sub;
            int got = 0;
            if (p->stream_index == stream && avcodec_decode_subtitle2(c, &sub, &got, p) >= 0 && got) {
                double at = p->pts == AV_NOPTS_VALUE ? 0 : p->pts * av_q2d(s->time_base) - base;
                double to = sub.end_display_time && sub.end_display_time != UINT32_MAX ? at + sub.end_display_time / 1000.0
                                                                                      : at + (p->duration > 0 ? p->duration * av_q2d(s->time_base) : 4);
                for (unsigned i = 0; i < sub.num_rects; i++) {
                    AVSubtitleRect *r = sub.rects[i];
                    wstring t = r->ass ? plain(r->ass, true) : r->text ? plain(r->text, false) : L"";
                    if (!t.empty()) out.push_back({at + sub.start_display_time / 1000.0, to, t});
                }
                avsubtitle_free(&sub);
            }
            av_packet_unref(p);
        }
        av_packet_free(&p);
        avcodec_free_context(&c);
    }
    if (f) avformat_close_input(&f);
    if (io) { av_freep(&io->buffer); avio_context_free(&io); }
    std::stable_sort(out.begin(), out.end(), [](const Cue &a, const Cue &b) { return a.from < b.from; });
    return out;
}
