// Тонкая обёртка над FFmpeg: открыть, прочитать пакет, раскодировать, перемотать.
#pragma once
#include <CoreVideo/CoreVideo.h>
#include <stdbool.h>
#include <stdint.h>
#include "calm.h"

typedef struct SNFile SNFile;
typedef struct AVPacket SNPacket;

typedef struct {
    bool hardware;
    bool deinterlace;
    int timeout;
    const char *_Nullable agent;
    const char *_Nullable proxy;
} SNOptions;

typedef enum { SN_AUDIO = 0, SN_VIDEO = 1, SN_SUBTITLE = 2 } SNKind;

typedef struct {
    char codec[32];
    char title[256];
    char language[16];
    int width, height;     // размер на экране: с учётом формы пикселя, без поворота
    double fps;
    double rotation;       // по часовой стрелке, градусы
    bool cover;            // обложка, а не видео
    bool hdr;
} SNStream;

#define SN_END (-1)
#define SN_FAIL (-2)
#define SN_MORE (-3)

SNFile *_Nonnull sn_new(void);
/// Прерывает открытие и чтение из любого потока.
void sn_cancel(SNFile *_Nonnull f);
/// Ноль или код ошибки; текст ошибки попадает в `error`.
int sn_open(SNFile *_Nonnull f, const char *_Nonnull url, SNOptions o, char *_Nonnull error, int size);
void sn_free(SNFile *_Nullable f);

/// Точная длительность сырого потока: считает все пакеты и возвращается в начало.
double sn_measure(SNFile *_Nonnull f);
double sn_duration(const SNFile *_Nonnull f);
bool sn_is_playlist(const SNFile *_Nonnull f); // HLS или DASH
int sn_count(const SNFile *_Nonnull f, SNKind kind);
bool sn_stream(const SNFile *_Nonnull f, SNKind kind, int index, SNStream *_Nonnull out);
const char *_Nullable sn_tag(const SNFile *_Nonnull f, const char *_Nonnull name);
/// Обложка внутри файла.
const uint8_t *_Nullable sn_cover(const SNFile *_Nonnull f, int *_Nonnull size);

/// Выбирает дорожку; -1 выключает.
int sn_select(SNFile *_Nonnull f, SNKind kind, int index);
/// Вид пакета, SN_END или SN_FAIL.
int sn_read(SNFile *_Nonnull f, SNPacket *_Nullable *_Nonnull out);
int sn_packet_size(const SNPacket *_Nonnull p);
double sn_packet_time(const SNFile *_Nonnull f, const SNPacket *_Nonnull p);
bool sn_packet_key(const SNPacket *_Nonnull p);
void sn_packet_free(SNPacket *_Nullable p);
int sn_seek(SNFile *_Nonnull f, double seconds);
void sn_flush(SNFile *_Nonnull f, SNKind kind);

/// NULL в `p` означает конец. SN_MORE: сначала заберите готовое.
int sn_send(SNFile *_Nonnull f, SNKind kind, const SNPacket *_Nullable p);
/// Стерео, 48 кГц, float вперемежку. Возвращает число кадров.
int sn_audio(SNFile *_Nonnull f, float *_Nonnull out, int capacity, double *_Nonnull time);
#define SN_SKIP 1
/// Кадр с временем и длительностью или NULL и причина в `status`.
/// Кадры, которые кончились раньше `from`, не готовятся: SN_SKIP.
CVPixelBufferRef _Nullable sn_video(SNFile *_Nonnull f, double from, double *_Nonnull time, double *_Nonnull duration, int *_Nonnull status) CF_RETURNS_RETAINED;
/// Не раскодировать лишнее, когда процессор не успевает.
void sn_hurry(SNFile *_Nonnull f, bool on);
bool sn_on_chip(const SNFile *_Nonnull f);

typedef void (*SNSubtitle)(void *_Nullable context, double from, double to, const char *_Nonnull text);
/// Все субтитры дорожки по очереди. `encoding` пустой: UTF-8.
int sn_subtitles(SNFile *_Nonnull f, int index, const char *_Nullable encoding, SNSubtitle _Nonnull each, void *_Nullable context);
