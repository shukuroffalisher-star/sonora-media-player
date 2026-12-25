#include "csonora.h"

#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/avstring.h>
#include <libavutil/display.h>
#include <libavutil/hwcontext_videotoolbox.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

struct SNFile {
    AVFormatContext *format;
    AVCodecContext *codec[2];
    int selected[2]; // номер дорожки в файле
    atomic_bool cancel;
    SNOptions options;
    char agent[256], proxy[256];
    double start;

    AVFrame *frame;
    SwrContext *swr;
    AVChannelLayout layout;
    int rate, sample_format;
    double tail_time; // где кончился отданный звук

    AVFrame *picture, *ready;
    AVBufferRef *device;
    struct SwsContext *sws;
    CVPixelBufferPoolRef pool;
    int pool_width, pool_height;
    OSType pool_format;
    AVFilterGraph *graph;
    AVFilterContext *in, *out;
    int graph_format, graph_width, graph_height;
    double last_video, step;
    bool on_chip;
};

static int interrupted(void *p) { return atomic_load(&((SNFile *)p)->cancel); }

static void setup(void) { av_log_set_level(AV_LOG_QUIET); }

SNFile *sn_new(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, setup);
    SNFile *f = calloc(1, sizeof *f);
    f->selected[0] = f->selected[1] = -1;
    f->frame = av_frame_alloc();
    f->picture = av_frame_alloc();
    f->ready = av_frame_alloc();
    return f;
}

void sn_cancel(SNFile *f) { atomic_store(&f->cancel, true); }

int sn_open(SNFile *f, const char *url, SNOptions o, char *error, int size) {
    f->options = o;
    if (o.agent) av_strlcpy(f->agent, o.agent, sizeof f->agent);
    if (o.proxy) av_strlcpy(f->proxy, o.proxy, sizeof f->proxy);
    f->options.agent = f->options.proxy = NULL;
    f->format = avformat_alloc_context();
    f->format->interrupt_callback = (AVIOInterruptCB){interrupted, f};
    AVDictionary *d = NULL;
    if (!strncmp(url, "http", 4)) {
        // сеть бывает неровной: ждём недолго и переподключаемся
        av_dict_set_int(&d, "rw_timeout", (int64_t)o.timeout * 1000000, 0);
        av_dict_set(&d, "reconnect", "1", 0);
        av_dict_set(&d, "reconnect_streamed", "1", 0);
        av_dict_set(&d, "reconnect_delay_max", "5", 0);
        av_dict_set(&d, "icy", "1", 0);
        if (f->agent[0]) av_dict_set(&d, "user_agent", f->agent, 0);
        if (f->proxy[0]) av_dict_set(&d, "http_proxy", f->proxy, 0);
    }
    int e = avformat_open_input(&f->format, url, NULL, &d);
    av_dict_free(&d);
    if (e >= 0) e = avformat_find_stream_info(f->format, NULL);
    if (e < 0) {
        av_strerror(e, error, size);
        if (e == AVERROR_HTTP_NOT_FOUND || e == AVERROR_HTTP_OTHER_4XX) av_strlcpy(error, "404", size);
        return e;
    }
    f->start = f->format->start_time == AV_NOPTS_VALUE ? 0 : f->format->start_time / (double)AV_TIME_BASE;
    for (unsigned i = 0; i < f->format->nb_streams; i++) f->format->streams[i]->discard = AVDISCARD_ALL;
    return 0;
}

static void close_codec(SNFile *f, SNKind kind) {
    if (kind > SN_VIDEO) return;
    avcodec_free_context(&f->codec[kind]);
    f->selected[kind] = -1;
    if (kind == SN_AUDIO) {
        swr_free(&f->swr);
        av_channel_layout_uninit(&f->layout);
    } else {
        avfilter_graph_free(&f->graph);
        sws_freeContext(f->sws);
        f->sws = NULL;
        CVPixelBufferPoolRelease(f->pool);
        f->pool = NULL;
    }
}

void sn_free(SNFile *f) {
    if (!f) return;
    close_codec(f, SN_AUDIO);
    close_codec(f, SN_VIDEO);
    av_buffer_unref(&f->device);
    av_frame_free(&f->frame);
    av_frame_free(&f->picture);
    av_frame_free(&f->ready);
    avformat_close_input(&f->format);
    free(f);
}

static enum AVMediaType media(SNKind kind) {
    return kind == SN_AUDIO ? AVMEDIA_TYPE_AUDIO : kind == SN_VIDEO ? AVMEDIA_TYPE_VIDEO : AVMEDIA_TYPE_SUBTITLE;
}

static AVStream *find(const SNFile *f, SNKind kind, int index) {
    if (!f->format || index < 0) return NULL;
    for (unsigned i = 0; i < f->format->nb_streams; i++) {
        AVStream *s = f->format->streams[i];
        if (s->codecpar->codec_type == media(kind) && index-- == 0) return s;
    }
    return NULL;
}

double sn_duration(const SNFile *f) {
    return f->format->duration == AV_NOPTS_VALUE ? 0 : fmax(0, f->format->duration / (double)AV_TIME_BASE);
}

double sn_measure(SNFile *f) {
    AVStream *s = f->format->streams[0];
    s->discard = AVDISCARD_DEFAULT;
    AVPacket *p = av_packet_alloc();
    int64_t sum = 0;
    while (av_read_frame(f->format, p) >= 0) {
        if (p->stream_index == 0) sum += p->duration;
        av_packet_unref(p);
    }
    av_packet_free(&p);
    s->discard = AVDISCARD_ALL;
    av_seek_frame(f->format, 0, s->start_time == AV_NOPTS_VALUE ? 0 : s->start_time, AVSEEK_FLAG_BACKWARD);
    return sum * av_q2d(s->time_base);
}

bool sn_is_playlist(const SNFile *f) {
    const char *n = f->format->iformat->name;
    return strstr(n, "hls") || strstr(n, "dash");
}

int sn_count(const SNFile *f, SNKind kind) {
    int n = 0;
    while (find(f, kind, n)) n++;
    return n;
}

static const char *text(const AVDictionary *d, const char *key) {
    const AVDictionaryEntry *e = av_dict_get(d, key, NULL, 0);
    return e && e->value[0] ? e->value : NULL;
}

bool sn_stream(const SNFile *f, SNKind kind, int index, SNStream *out) {
    memset(out, 0, sizeof *out);
    AVStream *s = find(f, kind, index);
    if (!s) return false;
    AVCodecParameters *c = s->codecpar;
    av_strlcpy(out->codec, avcodec_get_name(c->codec_id), sizeof out->codec);
    const char *t = text(s->metadata, "title"), *l = text(s->metadata, "language");
    if (t) av_strlcpy(out->title, t, sizeof out->title);
    if (l) av_strlcpy(out->language, l, sizeof out->language);
    if (kind != SN_VIDEO) return true;
    AVRational shape = av_guess_sample_aspect_ratio(f->format, s, NULL);
    double wide = shape.num > 0 && shape.den > 0 ? av_q2d(shape) : 1;
    out->width = (int)lround(c->width * wide);
    out->height = c->height;
    AVRational fps = av_guess_frame_rate(f->format, s, NULL);
    out->fps = fps.num > 0 && fps.den > 0 ? av_q2d(fps) : 25;
    out->cover = s->disposition & AV_DISPOSITION_ATTACHED_PIC;
    out->hdr = c->color_trc == AVCOL_TRC_SMPTE2084 || c->color_trc == AVCOL_TRC_ARIB_STD_B67;
    const AVPacketSideData *m = av_packet_side_data_get(c->coded_side_data, c->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
    if (m) {
        double turn = -av_display_rotation_get((const int32_t *)m->data);
        if (!isnan(turn)) out->rotation = fmod(round(turn) + 360, 360);
    }
    return true;
}

const char *sn_tag(const SNFile *f, const char *name) {
    const char *t = text(f->format->metadata, name);
    for (unsigned i = 0; !t && i < f->format->nb_streams; i++) t = text(f->format->streams[i]->metadata, name);
    return t;
}

const uint8_t *sn_cover(const SNFile *f, int *size) {
    for (unsigned i = 0; i < f->format->nb_streams; i++) {
        AVStream *s = f->format->streams[i];
        if (s->disposition & AV_DISPOSITION_ATTACHED_PIC && s->attached_pic.size > 0) {
            *size = s->attached_pic.size;
            return s->attached_pic.data;
        }
    }
    return NULL;
}

static enum AVPixelFormat pick(AVCodecContext *c, const enum AVPixelFormat *list) {
    SNFile *f = c->opaque;
    for (const enum AVPixelFormat *p = list; f->device && *p != AV_PIX_FMT_NONE; p++)
        if (*p == AV_PIX_FMT_VIDEOTOOLBOX) return *p;
    for (const enum AVPixelFormat *p = list; *p != AV_PIX_FMT_NONE; p++)
        if (!(av_pix_fmt_desc_get(*p)->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *p;
    return AV_PIX_FMT_NONE;
}

int sn_select(SNFile *f, SNKind kind, int index) {
    if (f->selected[kind] >= 0) f->format->streams[f->selected[kind]]->discard = AVDISCARD_ALL;
    close_codec(f, kind);
    if (index < 0) return 0;
    AVStream *s = find(f, kind, index);
    if (!s) return AVERROR_STREAM_NOT_FOUND;
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return AVERROR_DECODER_NOT_FOUND;
    AVCodecContext *c = avcodec_alloc_context3(codec);
    int e = avcodec_parameters_to_context(c, s->codecpar);
    c->pkt_timebase = s->time_base;
    c->opaque = f;
    if (kind == SN_VIDEO) {
        c->thread_count = 0;
        c->get_format = pick;
        if (f->options.hardware && !f->options.deinterlace) {
            if (!f->device) av_hwdevice_ctx_create(&f->device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0);
            if (f->device) c->hw_device_ctx = av_buffer_ref(f->device);
        } else {
            av_buffer_unref(&f->device);
        }
        f->step = 1 / fmax(1, av_q2d(av_guess_frame_rate(f->format, s, NULL)));
        if (!isfinite(f->step)) f->step = 0.04;
        f->last_video = NAN;
    }
    f->tail_time = NAN;
    if (e >= 0) e = avcodec_open2(c, codec, NULL);
    if (e < 0) {
        avcodec_free_context(&c);
        return e;
    }
    f->codec[kind] = c;
    f->selected[kind] = s->index;
    s->discard = AVDISCARD_DEFAULT;
    return 0;
}

int sn_read(SNFile *f, SNPacket **out) {
    *out = NULL;
    AVPacket *p = av_packet_alloc();
    for (;;) {
        int e = av_read_frame(f->format, p);
        if (e == AVERROR(EAGAIN) && !interrupted(f)) continue;
        if (e < 0) {
            av_packet_free(&p);
            return e == AVERROR_EOF || (f->format->pb && f->format->pb->eof_reached && !f->format->pb->error) ? SN_END : SN_FAIL;
        }
        for (int k = 0; k < 2; k++)
            if (p->stream_index == f->selected[k]) {
                *out = p;
                return k;
            }
        av_packet_unref(p);
    }
}

int sn_packet_size(const SNPacket *p) { return p->size; }

double sn_packet_time(const SNFile *f, const SNPacket *p) {
    int64_t t = p->pts != AV_NOPTS_VALUE ? p->pts : p->dts;
    return t == AV_NOPTS_VALUE ? NAN : t * av_q2d(f->format->streams[p->stream_index]->time_base) - f->start;
}

bool sn_packet_key(const SNPacket *p) { return p->flags & AV_PKT_FLAG_KEY; }

void sn_packet_free(SNPacket *p) { av_packet_free(&p); }

int sn_seek(SNFile *f, double seconds) {
    int64_t t = llround((seconds + f->start) * AV_TIME_BASE);
    int e = avformat_seek_file(f->format, -1, INT64_MIN, t, t, 0);
    if (e < 0) e = av_seek_frame(f->format, -1, t, AVSEEK_FLAG_BACKWARD);
    // сырые потоки без указателя: ищем примерно, по байтам
    if (e < 0) e = av_seek_frame(f->format, -1, t, AVSEEK_FLAG_ANY);
    return e;
}

void sn_flush(SNFile *f, SNKind kind) {
    if (f->codec[kind]) avcodec_flush_buffers(f->codec[kind]);
    if (kind == SN_AUDIO) {
        if (f->swr) swr_free(&f->swr);
        f->tail_time = NAN;
    } else {
        avfilter_graph_free(&f->graph);
        f->last_video = NAN;
    }
}

int sn_send(SNFile *f, SNKind kind, const SNPacket *p) {
    if (!f->codec[kind]) return SN_FAIL;
    int e = avcodec_send_packet(f->codec[kind], p);
    return e == AVERROR(EAGAIN) ? SN_MORE : e < 0 && e != AVERROR_EOF ? SN_FAIL : 0;
}

int sn_audio(SNFile *f, float *out, int capacity, double *time) {
    uint8_t *planes[1] = {(uint8_t *)out};
    *time = NAN;
    if (f->swr) {
        // то, что не поместилось в прошлый раз
        int64_t held = swr_get_out_samples(f->swr, 0) - 32;
        if (held > capacity) {
            int n = swr_convert(f->swr, planes, capacity, NULL, 0);
            if (n > 0) return n;
        }
    }
    AVFrame *a = f->frame;
    int e = avcodec_receive_frame(f->codec[SN_AUDIO], a);
    if (e == AVERROR(EAGAIN)) return SN_MORE;
    if (e == AVERROR_EOF) {
        int n = f->swr ? swr_convert(f->swr, planes, capacity, NULL, 0) : 0;
        return n > 0 ? n : SN_END;
    }
    if (e < 0) return SN_FAIL;
    if (!a->ch_layout.nb_channels || a->sample_rate <= 0) {
        av_frame_unref(a);
        return 0;
    }
    if (a->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) {
        int n = a->ch_layout.nb_channels;
        av_channel_layout_uninit(&a->ch_layout);
        av_channel_layout_default(&a->ch_layout, n);
    }
    if (!f->swr || f->rate != a->sample_rate || f->sample_format != a->format || av_channel_layout_compare(&f->layout, &a->ch_layout)) {
        swr_free(&f->swr);
        AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
        e = swr_alloc_set_opts2(&f->swr, &stereo, AV_SAMPLE_FMT_FLT, 48000, &a->ch_layout, a->format, a->sample_rate, 0, NULL);
        if (e >= 0) e = swr_init(f->swr);
        if (e < 0) {
            swr_free(&f->swr);
            av_frame_unref(a);
            return SN_FAIL;
        }
        f->rate = a->sample_rate;
        f->sample_format = a->format;
        av_channel_layout_uninit(&f->layout);
        av_channel_layout_copy(&f->layout, &a->ch_layout);
    }
    double late = swr_get_delay(f->swr, 48000) / 48000.0;
    if (a->best_effort_timestamp != AV_NOPTS_VALUE)
        *time = a->best_effort_timestamp * av_q2d(f->codec[SN_AUDIO]->pkt_timebase) - f->start - late;
    int n = swr_convert(f->swr, planes, capacity, (const uint8_t **)a->extended_data, a->nb_samples);
    av_frame_unref(a);
    return n < 0 ? SN_FAIL : n;
}

static void paint(CVPixelBufferRef b, const AVFrame *v) {
    int matrix = v->colorspace, primaries = v->color_primaries, curve = v->color_trc;
    // у старых файлов цвет не подписан: SD и HD считают по-разному
    if (matrix == AVCOL_SPC_UNSPECIFIED || matrix == AVCOL_SPC_RGB) matrix = v->height > 576 ? AVCOL_SPC_BT709 : AVCOL_SPC_SMPTE170M;
    if (primaries == AVCOL_PRI_UNSPECIFIED) primaries = v->height > 576 ? AVCOL_PRI_BT709 : AVCOL_PRI_SMPTE170M;
    if (curve == AVCOL_TRC_UNSPECIFIED) curve = AVCOL_TRC_BT709;
    CFStringRef m = av_map_videotoolbox_color_matrix_from_av(matrix);
    CFStringRef p = av_map_videotoolbox_color_primaries_from_av(primaries);
    CFStringRef t = av_map_videotoolbox_color_trc_from_av(curve);
    CVBufferSetAttachment(b, kCVImageBufferYCbCrMatrixKey, m ? m : kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, p ? p : kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, t ? t : kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
}

/// Кадр процессора в буфер, который понимает экран.
static CVPixelBufferRef upload(SNFile *f, const AVFrame *v) {
    const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(v->format);
    if (!d || v->width < 2 || v->height < 2) return NULL;
    bool deep = d->comp[0].depth > 8;
    bool full = v->color_range == AVCOL_RANGE_JPEG || v->format == AV_PIX_FMT_YUVJ420P || d->flags & AV_PIX_FMT_FLAG_RGB;
    enum AVPixelFormat to = deep ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12;
    OSType format = deep ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                         : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    int w = v->width & ~1, h = v->height & ~1;
    if (!f->pool || f->pool_width != w || f->pool_height != h || f->pool_format != format) {
        CVPixelBufferPoolRelease(f->pool);
        f->pool = NULL;
        CFMutableDictionaryRef a = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionaryRef surface = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFNumberRef nw = CFNumberCreate(NULL, kCFNumberIntType, &w), nh = CFNumberCreate(NULL, kCFNumberIntType, &h);
        CFNumberRef nf = CFNumberCreate(NULL, kCFNumberSInt32Type, &format);
        CFDictionarySetValue(a, kCVPixelBufferWidthKey, nw);
        CFDictionarySetValue(a, kCVPixelBufferHeightKey, nh);
        CFDictionarySetValue(a, kCVPixelBufferPixelFormatTypeKey, nf);
        CFDictionarySetValue(a, kCVPixelBufferIOSurfacePropertiesKey, surface);
        CVPixelBufferPoolCreate(NULL, NULL, a, &f->pool);
        CFRelease(nw), CFRelease(nh), CFRelease(nf), CFRelease(surface), CFRelease(a);
        if (!f->pool) return NULL;
        f->pool_width = w, f->pool_height = h, f->pool_format = format;
    }
    CVPixelBufferRef b = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, f->pool, &b)) return NULL;
    f->sws = sws_getCachedContext(f->sws, w, h, v->format, w, h, to, SWS_BILINEAR, NULL, NULL, NULL);
    if (!f->sws) {
        CVPixelBufferRelease(b);
        return NULL;
    }
    int space = v->colorspace == AVCOL_SPC_UNSPECIFIED || v->colorspace == AVCOL_SPC_RGB ? (v->height > 576 ? SWS_CS_ITU709 : SWS_CS_ITU601) : v->colorspace;
    const int *table = sws_getCoefficients(space);
    sws_setColorspaceDetails(f->sws, table, full, table, full, 0, 1 << 16, 1 << 16);
    CVPixelBufferLockBaseAddress(b, 0);
    uint8_t *data[4] = {CVPixelBufferGetBaseAddressOfPlane(b, 0), CVPixelBufferGetBaseAddressOfPlane(b, 1)};
    int lines[4] = {(int)CVPixelBufferGetBytesPerRowOfPlane(b, 0), (int)CVPixelBufferGetBytesPerRowOfPlane(b, 1)};
    sws_scale(f->sws, (const uint8_t *const *)v->data, v->linesize, 0, h, data, lines);
    CVPixelBufferUnlockBaseAddress(b, 0);
    return b;
}

/// Убирает гребёнку у чересстрочных кадров.
static int weave(SNFile *f, AVFrame *v) {
    if (!f->graph || f->graph_format != v->format || f->graph_width != v->width || f->graph_height != v->height) {
        avfilter_graph_free(&f->graph);
        f->graph = avfilter_graph_alloc();
        AVRational b = f->codec[SN_VIDEO]->pkt_timebase;
        char args[160];
        snprintf(args, sizeof args, "video_size=%dx%d:pix_fmt=%d:time_base=%d/%d:pixel_aspect=1/1", v->width, v->height, v->format, b.num, b.den);
        AVFilterContext *mid = NULL;
        int e = avfilter_graph_create_filter(&f->in, avfilter_get_by_name("buffer"), "in", args, NULL, f->graph);
        if (e >= 0) e = avfilter_graph_create_filter(&mid, avfilter_get_by_name("bwdif"), "mid", "mode=send_frame:deint=interlaced", NULL, f->graph);
        if (e >= 0) e = avfilter_graph_create_filter(&f->out, avfilter_get_by_name("buffersink"), "out", NULL, NULL, f->graph);
        if (e >= 0) e = avfilter_link(f->in, 0, mid, 0);
        if (e >= 0) e = avfilter_link(mid, 0, f->out, 0);
        if (e >= 0) e = avfilter_graph_config(f->graph, NULL);
        if (e < 0) {
            avfilter_graph_free(&f->graph);
            return e;
        }
        f->graph_format = v->format, f->graph_width = v->width, f->graph_height = v->height;
    }
    v->pts = v->best_effort_timestamp;
    return av_buffersrc_add_frame_flags(f->in, v, AV_BUFFERSRC_FLAG_KEEP_REF);
}

CVPixelBufferRef sn_video(SNFile *f, double from, double *time, double *duration, int *status) {
    AVFrame *v = f->picture;
    bool filter = f->options.deinterlace;
    AVFrame *show = v;
    for (;;) {
        if (filter && f->graph && av_buffersink_get_frame(f->out, f->ready) >= 0) {
            show = f->ready;
            show->best_effort_timestamp = show->pts;
            break;
        }
        int e = avcodec_receive_frame(f->codec[SN_VIDEO], v);
        if (e < 0) {
            *status = e == AVERROR(EAGAIN) ? SN_MORE : e == AVERROR_EOF ? SN_END : SN_FAIL;
            return NULL;
        }
        if (!filter || weave(f, v) < 0) break;
        av_frame_unref(v);
    }
    AVRational base = f->codec[SN_VIDEO]->pkt_timebase;
    double t = show->best_effort_timestamp == AV_NOPTS_VALUE ? NAN : show->best_effort_timestamp * av_q2d(base) - f->start;
    if (isnan(t)) t = isnan(f->last_video) ? 0 : f->last_video + f->step;
    f->last_video = t;
    *time = t;
    *duration = show->duration > 0 ? show->duration * av_q2d(base) : f->step;
    if (t + *duration <= from) {
        av_frame_unref(show);
        *status = SN_SKIP;
        return NULL;
    }
    CVPixelBufferRef b;
    f->on_chip = show->format == AV_PIX_FMT_VIDEOTOOLBOX;
    if (f->on_chip) b = CVPixelBufferRetain((CVPixelBufferRef)show->data[3]);
    else b = upload(f, show);
    if (b) paint(b, show);
    av_frame_unref(show);
    *status = b ? 0 : SN_FAIL;
    return b;
}

void sn_hurry(SNFile *f, bool on) {
    if (f->codec[SN_VIDEO]) f->codec[SN_VIDEO]->skip_frame = on ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
}

bool sn_on_chip(const SNFile *f) { return f->on_chip; }

int sn_subtitles(SNFile *f, int index, const char *encoding, SNSubtitle each, void *context) {
    AVStream *s = find(f, SN_SUBTITLE, index);
    if (!s) return AVERROR_STREAM_NOT_FOUND;
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return AVERROR_DECODER_NOT_FOUND;
    const AVCodecDescriptor *kind = avcodec_descriptor_get(s->codecpar->codec_id);
    if (kind && !(kind->props & AV_CODEC_PROP_TEXT_SUB)) return AVERROR_PATCHWELCOME; // картинками
    AVCodecContext *c = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(c, s->codecpar);
    c->pkt_timebase = s->time_base;
    AVDictionary *d = NULL;
    if (encoding && encoding[0]) av_dict_set(&d, "sub_charenc", encoding, 0);
    int e = avcodec_open2(c, codec, &d);
    av_dict_free(&d);
    AVPacket *p = av_packet_alloc();
    s->discard = AVDISCARD_DEFAULT;
    while (e >= 0 && (e = av_read_frame(f->format, p)) >= 0) {
        AVSubtitle sub;
        int got = 0;
        if (p->stream_index == s->index && avcodec_decode_subtitle2(c, &sub, &got, p) >= 0 && got) {
            double at = p->pts == AV_NOPTS_VALUE ? 0 : p->pts * av_q2d(s->time_base) - f->start;
            double from = at + sub.start_display_time / 1000.0;
            double to = sub.end_display_time && sub.end_display_time != UINT32_MAX ? at + sub.end_display_time / 1000.0
                                                                                  : at + (p->duration > 0 ? p->duration * av_q2d(s->time_base) : 4);
            for (unsigned i = 0; i < sub.num_rects; i++) {
                AVSubtitleRect *r = sub.rects[i];
                if (r->ass || r->text) each(context, from, to, r->ass ? r->ass : r->text);
            }
            avsubtitle_free(&sub);
        }
        av_packet_unref(p);
    }
    av_packet_free(&p);
    avcodec_free_context(&c);
    return e == AVERROR_EOF ? 0 : e;
}
