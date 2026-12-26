#include "calm.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define RATE 48000.0f
#define TAU 6.28318530718f
#define DROPS 48
#define POPS 16
#define NOTES 6
#define PARTS 4
#define COMBS 4

typedef struct { float b[7]; } Pink;
typedef struct { float low, band; } Svf;                    // резонансный фильтр
typedef struct { float phase, step, level, fall, left, right; } Drop;
typedef struct { float level, fall, left, right; Svf f; float cut; } Pop;
typedef struct { float at, length, hz, pan, a, b, c; } Note;
typedef struct { float phase, gone, length, size, far; } Wave;

struct Calm {
    // что попросили; пишет другой поток
    float want[CALM_COUNT], wantMaster, wantBeat, wantTone;
    float now[CALM_COUNT], master, beat, tone;
    unsigned seed;
    Pink pink[8];
    float rainLow[2], rainHigh[2], rainBody[2], rainSlow, rainGoal;
    Drop drops[DROPS];
    Wave waves[2];
    float seaLow[2][2], seaDeep[2];
    Svf wind[2][2];
    float gust[2], gustGoal[2], gustCut[2], cutGoal[2];
    float fireLow[2], fireDeep[2], flicker, flickerGoal, busy;
    Pop pops[POPS];
    float noiseLow[2], noiseDeep[2];
    Note notes[NOTES];
    float bowlWait, bowlLevel[PARTS], bowlHeard[PARTS], bowlPhase[PARTS][2], bowlTone;
    float beatPhase[2];
    // гроза, ручей, листва, сверчки, пещера
    float thunderWait, thunder, thunderGoal, thunderLow[2], thunderDeep[2], thunderPan;
    float streamLow[2], streamHigh[2];
    Drop bubbles[DROPS];
    float leaf, leafGoal, leafHigh[2], leafLow[2];
    struct { float phase, clock, hz, rate, pan, on, wait; } cricket[4];
    Drop cave[8];
    float caveWait;
    // космос
    Svf deep[2][3];
    float deepSweep[3], hum[6], shipLow[2], shipSlow;
    Svf solar[2][3];
    float solarSweep[3];
    struct { float phase, hz, level, goal, fall, pan; } dust[14];
    float pulse, pulseTone[2], pulseNoise[2];
    struct { float phase, hz, to, gone, length, pan; } call[3];
    // хор, колокольчики, шумы
    struct { float phase[3], at, length, hz, pan; } voice[4];
    Svf vowel[2][3];
    struct { float phase[3], hz, level, heard, pan; } chime[8];
    float chimeWait, chimeWind;
    Pink more[14];
    float whiteLow[2], fanLow[2], fanPhase, fanHum, planeLow[2], planeDeep[2], planeHum[2];
    float trainAt, trainLow[2], trainHit, trainBody[2];
    float wantShape[4], bright, space, pace, drift, breath[CALM_COUNT], bit[2];
    float comb[2][COMBS][2048], damp[2][COMBS];
    int combAt[2][COMBS];
    float pass[2][2][640];
    int passAt[2][2];
};

static float get(const float *p) { float v; __atomic_load(p, &v, __ATOMIC_RELAXED); return v; }
static void put(float *p, float v) { __atomic_store(p, &v, __ATOMIC_RELAXED); }

static unsigned roll(Calm *c) {
    unsigned x = c->seed;
    x ^= x << 13, x ^= x >> 17, x ^= x << 5;
    return c->seed = x;
}
static float unit(Calm *c) { return (float)(roll(c) >> 8) / 16777216.0f; }
static float white(Calm *c) { return unit(c) * 2 - 1; }
static float between(Calm *c, float a, float b) { return a + (b - a) * unit(c); }
static float hold(float x, float a, float b) { return x >= a ? (x < b ? x : b) : a; } // NaN тоже даёт a

static float pink(Calm *c, Pink *p) {
    float w = white(c), *b = p->b;
    b[0] = 0.99886f * b[0] + w * 0.0555179f;
    b[1] = 0.99332f * b[1] + w * 0.0750759f;
    b[2] = 0.96900f * b[2] + w * 0.1538520f;
    b[3] = 0.86650f * b[3] + w * 0.3104856f;
    b[4] = 0.55000f * b[4] + w * 0.5329522f;
    b[5] = -0.7616f * b[5] - w * 0.0168980f;
    float out = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362f;
    b[6] = w * 0.115926f;
    return out * 0.11f;
}
static float band(Svf *f, float x, float k, float q) {
    f->low += k * f->band;
    f->band += k * (x - f->low - q * f->band);
    return f->band;
}
static float spin(float *phase, float hz) {
    *phase += hz / RATE;
    if (*phase >= 1) *phase -= 1;
    return sinf(TAU * *phase);
}
/// Опускает тон в нужную октаву.
static float octave(float hz, float from) {
    while (hz >= from * 2) hz /= 2;
    while (hz < from) hz *= 2;
    return hz;
}

Calm *calm_new(unsigned seed) {
    Calm *c = (Calm *)calloc(1, sizeof(Calm));
    if (!c) return NULL;
    c->seed = seed ? seed : 1;
    for (int i = 0; i < 16; i++) roll(c);
    c->wantBeat = c->beat = 6, c->wantTone = c->tone = 432, c->wantMaster = 0.6f;
    c->rainSlow = c->rainGoal = 1;
    // первая волна подходит сразу, ноты вступают по очереди
    c->waves[0] = (Wave){0, 0, 9, 1, 0.4f};
    c->waves[1] = (Wave){0, -5, 11, 0.8f, 0.6f};
    for (int i = 0; i < NOTES; i++) c->notes[i].length = 0, c->notes[i].at = -(float)i * 2.2f;
    for (int s = 0; s < 2; s++) c->gust[s] = c->gustGoal[s] = 0.5f, c->gustCut[s] = c->cutGoal[s] = 350;
    c->bowlWait = 0.4f, c->bowlTone = 432;
    c->flicker = c->flickerGoal = 0.7f;
    for (int i = 0; i < 4; i++) c->wantShape[i] = 0.5f;
    c->wantShape[3] = 0;
    c->bright = c->space = c->pace = 0.5f;
    c->thunderWait = 2, c->caveWait = 0.3f, c->chimeWait = 0.3f, c->leaf = c->leafGoal = 0.5f;
    for (int i = 0; i < CALM_COUNT; i++) c->breath[i] = unit(c);
    for (int i = 0; i < 3; i++) c->deepSweep[i] = unit(c), c->solarSweep[i] = unit(c), c->call[i].gone = -(float)i * 4, c->call[i].length = 0;
    for (int i = 0; i < 4; i++) {
        c->cricket[i].hz = between(c, 3600, 4700), c->cricket[i].rate = between(c, 24, 34), c->cricket[i].pan = (i + 0.5f) / 4, c->cricket[i].wait = i * 0.7f;
        c->voice[i].at = -(float)i * 3;
    }
    return c;
}
void calm_free(Calm *c) { free(c); }
void calm_volume(Calm *c, int i, float v) { if (i >= 0 && i < CALM_COUNT) put(&c->want[i], hold(v, 0, 1)); }
void calm_master(Calm *c, float v) { put(&c->wantMaster, hold(v, 0, 1)); }
void calm_shape(Calm *c, float bright, float space, float pace, float drift) {
    float v[4] = {bright, space, pace, drift};
    for (int i = 0; i < 4; i++) put(&c->wantShape[i], hold(v[i], 0, 1));
}
void calm_beat(Calm *c, float hz) { put(&c->wantBeat, hold(hz, 0.5f, 40)); }
void calm_tone(Calm *c, float hz) { put(&c->wantTone, hold(hz, 60, 2000)); }

/// Сколько событий в секунду при таком темпе: от трети до трёх раз от обычного.
static float often(Calm *c, float perSecond) { return perSecond * powf(9, c->pace - 0.5f) / RATE; }
static float rest(Calm *c, float a, float b) { return between(c, a, b) * powf(9, 0.5f - c->pace); }

static void rain(Calm *c, float g, float *l, float *r) {
    static const float kHigh = 0.0512f, kLow = 0.5441f, kBody = 0.0259f; // 400, 6000 и 200 Гц
    float x[2];
    c->rainSlow += (c->rainGoal - c->rainSlow) * 0.000008f;
    if (unit(c) < 0.000005f) c->rainGoal = between(c, 0.75f, 1.2f);
    for (int s = 0; s < 2; s++) {
        float n = pink(c, &c->pink[s]);
        c->rainHigh[s] += (n - c->rainHigh[s]) * kHigh;
        c->rainLow[s] += (n - c->rainHigh[s] - c->rainLow[s]) * kLow;
        c->rainBody[s] += (n - c->rainBody[s]) * kBody;
        x[s] = (c->rainLow[s] * 0.75f + c->rainBody[s] * 0.35f) * c->rainSlow;
    }
    // отдельные капли ближе к слушателю
    if (unit(c) < 70 / RATE * c->rainSlow) for (int i = 0; i < DROPS; i++) if (c->drops[i].level < 0.0001f) {
        float pan = unit(c), loud = unit(c);
        c->drops[i] = (Drop){0, between(c, 900, 4200) / RATE, 0.015f + loud * loud * loud * 0.10f, expf(-1 / (between(c, 0.0015f, 0.007f) * RATE)), sqrtf(1 - pan), sqrtf(pan)};
        break;
    }
    for (int i = 0; i < DROPS; i++) {
        Drop *d = &c->drops[i];
        if (d->level < 0.0001f) continue;
        float v = sinf(TAU * d->phase) * d->level;
        d->phase += d->step, d->step *= 1.00002f, d->level *= d->fall;
        if (d->phase > 1) d->phase -= 1;
        x[0] += v * d->left, x[1] += v * d->right;
    }
    *l += x[0] * g, *r += x[1] * g;
}

static void sea(Calm *c, float g, float *l, float *r) {
    float x[2] = {0, 0};
    for (int i = 0; i < 2; i++) {
        Wave *w = &c->waves[i];
        w->gone += 1 / RATE;
        if (w->gone > w->length) *w = (Wave){0, -between(c, 0, 1.5f), between(c, 8, 13), between(c, 0.6f, 1), between(c, 0.3f, 0.7f)};
        float t = hold(w->gone / w->length, 0, 1), e;
        // накатывает быстрее, чем уходит
        if (t < 0.35f) { e = t / 0.35f; e = e * e * (3 - 2 * e); } else { e = 1 - (t - 0.35f) / 0.65f; e = e * e; }
        float k = hold(0.02f + 0.38f * e * e, 0.02f, 0.4f);
        for (int s = 0; s < 2; s++) {
            float n = pink(c, &c->pink[2 + s]);
            c->seaLow[i][s] += (n - c->seaLow[i][s]) * k;
            float side = s ? w->far : 1 - w->far;
            x[s] += c->seaLow[i][s] * e * w->size * (0.7f + 0.6f * side);
        }
    }
    for (int s = 0; s < 2; s++) {
        c->seaDeep[s] += (white(c) * 0.5f - c->seaDeep[s]) * 0.012f;
        x[s] = x[s] * 1.1f + c->seaDeep[s] * 0.5f;
    }
    *l += x[0] * g, *r += x[1] * g;
}

static void wind(Calm *c, float g, float *l, float *r) {
    float x[2];
    for (int s = 0; s < 2; s++) {
        if (unit(c) < 0.35f / RATE) c->gustGoal[s] = between(c, 0.2f, 1), c->cutGoal[s] = 180 + 520 * c->gustGoal[s] * between(c, 0.7f, 1);
        c->gust[s] += (c->gustGoal[s] - c->gust[s]) * 0.000012f;
        c->gustCut[s] += (c->cutGoal[s] - c->gustCut[s]) * 0.000012f;
        float n = pink(c, &c->pink[4 + s]), k = TAU * c->gustCut[s] / RATE;
        x[s] = (band(&c->wind[s][0], n, k, 0.45f) * 0.8f + band(&c->wind[s][1], n, k * 0.45f, 0.8f) * 0.6f) * c->gust[s];
    }
    // стороны немного слышат друг друга
    *l += (x[0] * 0.8f + x[1] * 0.35f) * g * 1.5f, *r += (x[1] * 0.8f + x[0] * 0.35f) * g * 1.5f;
}

static void fire(Calm *c, float g, float *l, float *r) {
    float x[2];
    if (unit(c) < 6 / RATE) c->flickerGoal = between(c, 0.4f, 1);
    c->flicker += (c->flickerGoal - c->flicker) * 0.0002f;
    // треск идёт сериями
    if (unit(c) < often(c, 0.5f)) c->busy = between(c, 6, 28);
    c->busy += (3 - c->busy) * 0.00003f;
    for (int s = 0; s < 2; s++) {
        float n = white(c);
        c->fireLow[s] += (n - c->fireLow[s]) * 0.028f;
        c->fireDeep[s] += (c->fireLow[s] - c->fireDeep[s]) * 0.012f;
        x[s] = c->fireLow[s] * 0.22f * c->flicker + c->fireDeep[s] * 1.4f * c->flicker;
    }
    if (unit(c) < often(c, c->busy)) for (int i = 0; i < POPS; i++) if (c->pops[i].level < 0.0002f) {
        float pan = between(c, 0.2f, 0.8f), loud = unit(c);
        Pop p = {0.06f + loud * loud * loud * 0.45f, expf(-1 / (between(c, 0.0008f, 0.009f) * RATE)), sqrtf(1 - pan), sqrtf(pan), {0, 0}, TAU * between(c, 700, 4500) / RATE};
        c->pops[i] = p;
        break;
    }
    for (int i = 0; i < POPS; i++) {
        Pop *p = &c->pops[i];
        if (p->level < 0.0002f) continue;
        float v = band(&p->f, white(c), p->cut, 0.6f) * p->level;
        p->level *= p->fall;
        x[0] += v * p->left, x[1] += v * p->right;
    }
    *l += x[0] * g, *r += x[1] * g;
}

static void noise(Calm *c, float g, float *l, float *r) {
    float x[2];
    for (int s = 0; s < 2; s++) {
        float n = pink(c, &c->pink[6 + s]);
        c->noiseLow[s] += (n - c->noiseLow[s]) * 0.099f; // 800 Гц
        c->noiseDeep[s] += (n - c->noiseDeep[s]) * 0.02f;
        x[s] = c->noiseLow[s] * 0.9f + c->noiseDeep[s] * 0.9f;
    }
    *l += x[0] * g, *r += x[1] * g;
}

/// Долгие ноты одного лада: в любом сочетании звучат мирно.
static void music(Calm *c, float g, float *l, float *r) {
    static const float scale[] = {0.5f, 0.75f, 1, 1.125f, 1.25f, 1.5f, 1.6666667f, 2, 2.25f, 2.5f, 3};
    static const float hum[] = {0.5f, 0.75f, 1};
    float root = octave(c->tone, 130);
    for (int i = 0; i < NOTES; i++) {
        Note *n = &c->notes[i];
        n->at += 1 / RATE;
        if (n->at < 0) continue;
        if (n->at >= n->length) {
            float k = i < 2 ? hum[roll(c) % 3] : scale[2 + roll(c) % 9];
            n->hz = root * k, n->length = between(c, 11, 19), n->pan = between(c, 0.25f, 0.75f);
            n->at = 0;
        }
        float e = sinf(TAU * 0.5f * n->at / n->length);
        e *= e;
        float low = 1 / (1 + n->hz / 500);
        float a = spin(&n->a, n->hz * 0.9988f), b = spin(&n->b, n->hz * 1.0012f), h = spin(&n->c, n->hz * 2.0007f) * 0.16f * low;
        *l += (a * 0.8f + b * 0.3f + h) * e * low * (1 - n->pan) * 0.30f * g;
        *r += (b * 0.8f + a * 0.3f + h) * e * low * n->pan * 0.30f * g;
    }
}

static void bowl(Calm *c, float g, float *l, float *r) {
    static const float part[PARTS] = {1, 2.71f, 5.12f, 8.1f}, size[PARTS] = {1, 0.42f, 0.14f, 0.04f};
    static const float fall[PARTS] = {0.99999675f, 0.99999479f, 0.9999895f, 0.99997f};
    c->bowlWait -= 1 / RATE;
    if (c->bowlWait <= 0) {
        c->bowlWait = rest(c, 9, 15);
        c->bowlTone = octave(c->tone, 160);
        float loud = between(c, 0.7f, 1);
        for (int i = 0; i < PARTS; i++) c->bowlLevel[i] += size[i] * loud;
    }
    float x[2] = {0, 0};
    for (int i = 0; i < PARTS; i++) {
        c->bowlLevel[i] = fminf(c->bowlLevel[i], 1.3f * size[i]) * fall[i];
        c->bowlHeard[i] += (c->bowlLevel[i] - c->bowlHeard[i]) * 0.0025f;
        float hz = c->bowlTone * part[i], slow = 0.35f + i * 0.4f; // две близкие ноты дают медленное биение
        float a = spin(&c->bowlPhase[i][0], hz), b = spin(&c->bowlPhase[i][1], hz + slow), k = c->bowlHeard[i] * 0.15f;
        x[0] += (a + b * 0.6f) * k, x[1] += (b + a * 0.6f) * k;
    }
    *l += x[0] * g, *r += x[1] * g;
}

static void beat(Calm *c, float g, float *l, float *r) {
    float hz = octave(c->tone, 110);
    *l += spin(&c->beatPhase[0], hz - c->beat / 2) * 0.22f * g;
    *r += spin(&c->beatPhase[1], hz + c->beat / 2) * 0.22f * g;
}

// MARK: ещё природа

static void thunder(Calm *c, float g, float *l, float *r) {
    c->thunderWait -= 1 / RATE;
    if (c->thunderWait <= 0) c->thunderWait = rest(c, 14, 34), c->thunderGoal = between(c, 0.45f, 1), c->thunderPan = between(c, 0.25f, 0.75f);
    // раскат: неровно нарастает и долго уходит
    if (unit(c) < 5 / RATE && c->thunderGoal > 0.02f) c->thunderGoal *= between(c, 0.45f, 1.15f);
    c->thunderGoal = fminf(c->thunderGoal, 1) * 0.999996f;
    c->thunder += (c->thunderGoal - c->thunder) * (c->thunderGoal > c->thunder ? 0.00012f : 0.00003f);
    for (int s = 0; s < 2; s++) {
        float n = white(c);
        c->thunderLow[s] += (n - c->thunderLow[s]) * (0.006f + 0.02f * c->thunder * c->thunder);
        c->thunderDeep[s] += (c->thunderLow[s] - c->thunderDeep[s]) * 0.02f;
        float x = (c->thunderLow[s] * 0.6f + c->thunderDeep[s] * 3.2f) * c->thunder * g * 2.2f * (s ? 0.5f + c->thunderPan : 1.5f - c->thunderPan);
        if (s) *r += x; else *l += x;
    }
}
static void drops(Calm *c, Drop *d, int count, float x[2]) {
    (void)c;
    for (int i = 0; i < count; i++) {
        if (d[i].level < 0.0001f) continue;
        float v = sinf(TAU * d[i].phase) * d[i].level;
        d[i].phase += d[i].step, d[i].level *= d[i].fall;
        if (d[i].phase > 1) d[i].phase -= 1;
        x[0] += v * d[i].left, x[1] += v * d[i].right;
    }
}
static void stream(Calm *c, float g, float *l, float *r) {
    float x[2];
    for (int s = 0; s < 2; s++) {
        float n = pink(c, &c->more[s]);
        c->streamHigh[s] += (n - c->streamHigh[s]) * 0.06f;
        c->streamLow[s] += (n - c->streamHigh[s] - c->streamLow[s]) * 0.25f;
        x[s] = c->streamLow[s] * 0.4f + c->streamHigh[s] * 0.12f;
    }
    // журчат пузырьки: тон каждого чуть поднимается
    if (unit(c) < often(c, 130)) for (int i = 0; i < DROPS; i++) if (c->bubbles[i].level < 0.0001f) {
        float hz = 350 * powf(6, unit(c)), pan = unit(c), k = unit(c);
        c->bubbles[i] = (Drop){0, hz / RATE, 0.012f + 0.06f * k * k * k, expf(-1 / (between(c, 5, 26) / hz * RATE)), sqrtf(1 - pan), sqrtf(pan)};
        break;
    }
    for (int i = 0; i < DROPS; i++) c->bubbles[i].step *= 1.00006f;
    drops(c, c->bubbles, DROPS, x);
    *l += x[0] * g, *r += x[1] * g;
}
static void leaves(Calm *c, float g, float *l, float *r) {
    if (unit(c) < often(c, 0.6f)) c->leafGoal = unit(c);
    c->leaf += (c->leafGoal - c->leaf) * 0.00002f;
    for (int s = 0; s < 2; s++) {
        float n = pink(c, &c->more[2 + s]);
        c->leafHigh[s] += (n - c->leafHigh[s]) * 0.16f;
        c->leafLow[s] += (n - c->leafHigh[s] - c->leafLow[s]) * (0.25f + 0.3f * c->leaf);
        float x = c->leafLow[s] * (0.12f + 1.25f * c->leaf * c->leaf) * g * 1.5f;
        if (s) *r += x; else *l += x;
    }
}
static void crickets(Calm *c, float g, float *l, float *r) {
    for (int i = 0; i < 4; i++) {
        float *on = &c->cricket[i].on, e = 0;
        c->cricket[i].wait -= 1 / RATE;
        if (c->cricket[i].wait <= 0) *on = !*on, c->cricket[i].wait = *on ? between(c, 0.5f, 2.2f) : rest(c, 0.4f, 2), c->cricket[i].clock = 0;
        if (*on > 0) {
            c->cricket[i].clock += c->cricket[i].rate / RATE;
            float k = c->cricket[i].clock - floorf(c->cricket[i].clock);
            e = k < 0.6f ? sinf(TAU * 0.5f * k / 0.6f) : 0;
        }
        float v = spin(&c->cricket[i].phase, c->cricket[i].hz) * e * e * 0.045f * g * (i % 2 ? 0.5f : 1);
        *l += v * (1 - c->cricket[i].pan), *r += v * c->cricket[i].pan;
    }
}
static void cave(Calm *c, float g, float *l, float *r) {
    float x[2] = {0, 0};
    c->caveWait -= 1 / RATE;
    if (c->caveWait <= 0) {
        c->caveWait = rest(c, 0.25f, 2.6f);
        for (int i = 0; i < 8; i++) if (c->cave[i].level < 0.0001f) {
            float hz = between(c, 650, 1900), pan = between(c, 0.1f, 0.9f);
            c->cave[i] = (Drop){0, hz / RATE, between(c, 0.08f, 0.3f), expf(-1 / (between(c, 0.012f, 0.04f) * RATE)), sqrtf(1 - pan), sqrtf(pan)};
            break;
        }
    }
    for (int i = 0; i < 8; i++) c->cave[i].step *= 1.00012f;
    drops(c, c->cave, 8, x);
    *l += x[0] * g, *r += x[1] * g;
}

// MARK: космос

/// Огромный низкий гул, в котором медленно открываются и закрываются обертоны.
static void space(Calm *c, float g, float *l, float *r) {
    static const float part[3] = {1, 1.5f, 3}, speed[3] = {0.021f, 0.034f, 0.055f};
    float root = octave(c->tone, 45), n[2] = {pink(c, &c->more[4]), pink(c, &c->more[5])}, x[2] = {0, 0};
    for (int i = 0; i < 3; i++) {
        float e = 0.55f + 0.45f * spin(&c->deepSweep[i], speed[i]);
        float a = spin(&c->hum[i * 2], root * part[i] * 0.997f), b = spin(&c->hum[i * 2 + 1], root * part[i] * 1.003f);
        float k = TAU * root * part[i] * (2 + 5 * e) / RATE;
        x[0] += a * e * 0.16f + band(&c->deep[0][i], n[0], k, 0.12f) * e * 0.20f;
        x[1] += b * e * 0.16f + band(&c->deep[1][i], n[1], k, 0.12f) * e * 0.20f;
    }
    *l += x[0] * g, *r += x[1] * g;
}
/// Ровный гул двигателей за переборкой.
static void ship(Calm *c, float g, float *l, float *r) {
    float slow = spin(&c->shipSlow, 0.07f), root = 52 + slow * 0.4f, h = sinf(TAU * c->pulseTone[1]);
    c->pulseTone[1] += root / RATE;
    if (c->pulseTone[1] >= 1) c->pulseTone[1] -= 1;
    float two = sinf(TAU * c->pulseTone[1] * 2) * 0.45f, three = sinf(TAU * c->pulseTone[1] * 3) * 0.18f;
    for (int s = 0; s < 2; s++) {
        c->shipLow[s] += (pink(c, &c->more[6 + s]) - c->shipLow[s]) * 0.028f;
        float x = ((h + two + three) * 0.13f + c->shipLow[s] * 1.5f * (1 + 0.2f * slow)) * g;
        if (s) *r += x; else *l += x;
    }
}
/// Солнечный ветер: узкие полосы шума плывут вверх и вниз.
static void solar(Calm *c, float g, float *l, float *r) {
    static const float speed[3] = {0.031f, 0.047f, 0.023f}, from[3] = {260, 620, 1300};
    float x[2] = {0, 0};
    for (int i = 0; i < 3; i++) {
        float w = spin(&c->solarSweep[i], speed[i]), k = TAU * from[i] * powf(2, w * 0.8f) / RATE, pan = 0.5f + 0.4f * w;
        float v = band(&c->solar[0][i], pink(c, &c->more[8 + i]), k, 0.05f) * (0.5f - 0.35f * w) * 0.36f;
        x[0] += v * (1 - pan), x[1] += v * pan;
    }
    *l += x[0] * g, *r += x[1] * g;
}
static void stardust(Calm *c, float g, float *l, float *r) {
    static const float scale[] = {4, 4.5f, 5, 6, 6.6666667f, 8, 9, 10, 12};
    if (unit(c) < often(c, 2.4f)) for (int i = 0; i < 14; i++) if (c->dust[i].goal < 0.0004f) {
        c->dust[i].hz = octave(c->tone, 130) * scale[roll(c) % 9], c->dust[i].goal = between(c, 0.02f, 0.075f), c->dust[i].pan = unit(c);
        c->dust[i].fall = expf(-1 / (between(c, 0.5f, 1.8f) * RATE)), c->dust[i].level = 0;
        break;
    }
    for (int i = 0; i < 14; i++) {
        if (c->dust[i].goal < 0.0004f) continue;
        c->dust[i].goal *= c->dust[i].fall;
        c->dust[i].level += (c->dust[i].goal - c->dust[i].level) * 0.0012f;
        float v = spin(&c->dust[i].phase, c->dust[i].hz) * c->dust[i].level * g;
        *l += v * (1 - c->dust[i].pan), *r += v * c->dust[i].pan;
    }
}
/// Мягкие удары далёкой звезды.
static void pulsar(Calm *c, float g, float *l, float *r) {
    c->pulse += 0.72f * powf(3, c->pace - 0.5f) / RATE;
    if (c->pulse >= 1) c->pulse -= 1;
    float t = c->pulse, e = t < 0.06f ? t / 0.06f : expf(-(t - 0.06f) * 7);
    e = e * e * (3 - 2 * e);
    float v = spin(&c->pulseTone[0], octave(c->tone, 55)) * 0.30f * e;
    for (int s = 0; s < 2; s++) {
        c->pulseNoise[s] += (white(c) - c->pulseNoise[s]) * 0.03f;
        float x = (v + c->pulseNoise[s] * 0.35f * e) * g;
        if (s) *r += x; else *l += x;
    }
}
/// Похоже на радиоголоса планет: плавные нисходящие свисты.
static void signals(Calm *c, float g, float *l, float *r) {
    for (int i = 0; i < 3; i++) {
        c->call[i].gone += 1 / RATE;
        if (c->call[i].gone < 0) continue;
        if (c->call[i].gone >= c->call[i].length) {
            if (c->call[i].length > 0) { c->call[i].length = 0, c->call[i].gone = -rest(c, 1, 7); continue; }
            c->call[i].gone = 0, c->call[i].length = between(c, 2.5f, 6), c->call[i].pan = unit(c);
            c->call[i].hz = between(c, 500, 1500), c->call[i].to = c->call[i].hz * between(c, 0.35f, 0.8f);
        }
        float t = c->call[i].gone / c->call[i].length, e = sinf(TAU * 0.5f * t);
        float hz = c->call[i].hz * powf(c->call[i].to / c->call[i].hz, t) * (1 + 0.012f * sinf(TAU * c->call[i].gone * 4.3f));
        float v = spin(&c->call[i].phase, hz) * e * e * 0.075f * g;
        *l += v * (1 - c->call[i].pan), *r += v * c->call[i].pan;
    }
}

// MARK: музыка и шумы

static void choir(Calm *c, float g, float *l, float *r) {
    static const float scale[] = {1, 1.25f, 1.5f, 2, 2.5f}, form[3] = {520, 900, 2500}, size[3] = {1, 0.6f, 0.16f};
    float raw[2] = {0, 0}, root = octave(c->tone, 110);
    for (int i = 0; i < 4; i++) {
        c->voice[i].at += 1 / RATE;
        if (c->voice[i].at < 0) continue;
        if (c->voice[i].at >= c->voice[i].length) c->voice[i].at = 0, c->voice[i].length = between(c, 9, 16), c->voice[i].hz = root * scale[roll(c) % 5], c->voice[i].pan = between(c, 0.15f, 0.85f);
        float e = sinf(TAU * 0.5f * c->voice[i].at / c->voice[i].length), v = 0;
        for (int k = 0; k < 3; k++) {
            // три чуть разных голоса с лёгким вибрато
            float hz = c->voice[i].hz * (1 + (k - 1) * 0.004f + 0.004f * sinf(TAU * c->voice[i].at * (4.6f + 0.4f * k)));
            c->voice[i].phase[k] += hz / RATE;
            if (c->voice[i].phase[k] >= 1) c->voice[i].phase[k] -= 1;
            float w = 0;
            for (int q = 1; q <= 10 && hz * q < 5000; q++) w += sinf(TAU * c->voice[i].phase[k] * q) / q;
            v += w;
        }
        raw[0] += v * e * e * (1 - c->voice[i].pan), raw[1] += v * e * e * c->voice[i].pan;
    }
    for (int s = 0; s < 2; s++) {
        float x = 0;
        for (int f = 0; f < 3; f++) x += band(&c->vowel[s][f], raw[s], TAU * form[f] / RATE, 0.16f) * 0.16f * size[f];
        if (s) *r += x * g * 0.36f; else *l += x * g * 0.36f;
    }
}
static void chimes(Calm *c, float g, float *l, float *r) {
    static const float scale[] = {1, 1.125f, 1.25f, 1.5f, 1.6666667f, 2, 2.25f, 2.5f}, part[3] = {1, 2.76f, 5.4f}, size[3] = {1, 0.35f, 0.1f};
    c->chimeWait -= 1 / RATE;
    if (c->chimeWait <= 0) {
        // порыв задевает несколько трубочек подряд, потом тишина
        c->chimeWind = c->chimeWind > 0 ? c->chimeWind - 1 : (float)(2 + roll(c) % 6);
        c->chimeWait = c->chimeWind > 0 ? between(c, 0.12f, 0.6f) : rest(c, 2.5f, 7);
        int i = (int)(roll(c) % 8);
        c->chime[i].hz = octave(c->tone, 520) * scale[i], c->chime[i].level = between(c, 0.3f, 1), c->chime[i].pan = (i + 0.5f) / 8;
    }
    for (int i = 0; i < 8; i++) {
        if (c->chime[i].level < 0.0005f) continue;
        c->chime[i].level *= 0.999985f;
        c->chime[i].heard += (c->chime[i].level - c->chime[i].heard) * 0.01f;
        float v = 0;
        for (int k = 0; k < 3; k++) v += spin(&c->chime[i].phase[k], c->chime[i].hz * part[k]) * size[k];
        v *= c->chime[i].heard * 0.075f * g;
        *l += v * (1 - c->chime[i].pan), *r += v * c->chime[i].pan;
    }
}
static void whole(Calm *c, float g, float *l, float *r) {
    for (int s = 0; s < 2; s++) {
        c->whiteLow[s] += (white(c) - c->whiteLow[s]) * 0.55f;
        if (s) *r += c->whiteLow[s] * 0.2f * g; else *l += c->whiteLow[s] * 0.2f * g;
    }
}
static void fan(Calm *c, float g, float *l, float *r) {
    float blade = 1 + 0.10f * spin(&c->fanPhase, 11.5f), hum = spin(&c->fanHum, 118) * 0.035f;
    for (int s = 0; s < 2; s++) {
        c->fanLow[s] += (pink(c, &c->more[11 + s]) - c->fanLow[s]) * 0.14f;
        float x = (c->fanLow[s] * 0.95f * blade + hum) * g;
        if (s) *r += x; else *l += x;
    }
}
static void plane(Calm *c, float g, float *l, float *r) {
    float h = spin(&c->planeHum[0], 87) * 0.05f + spin(&c->planeHum[1], 88.3f) * 0.05f;
    for (int s = 0; s < 2; s++) {
        float n = white(c);
        c->planeLow[s] += (n - c->planeLow[s]) * 0.045f;
        c->planeDeep[s] += (n - c->planeDeep[s]) * 0.012f;
        float x = (c->planeLow[s] * 0.55f + c->planeDeep[s] * 1.3f + h) * g;
        if (s) *r += x; else *l += x;
    }
}
/// Стук колёс на стыках: та-дам, та-дам.
static void train(Calm *c, float g, float *l, float *r) {
    static const float hit[4] = {0, 0.11f, 0.42f, 0.53f};
    float was = c->trainAt;
    c->trainAt += 0.62f * powf(3, c->pace - 0.5f) / RATE;
    for (int i = 0; i < 4; i++) if (was <= hit[i] && c->trainAt > hit[i]) c->trainHit = i % 2 ? 0.7f : 1;
    if (c->trainAt >= 1) c->trainAt -= 1, c->trainAt = c->trainAt > 0 ? c->trainAt : 0;
    c->trainHit *= 0.99955f;
    for (int s = 0; s < 2; s++) {
        float n = white(c);
        c->trainLow[s] += (n - c->trainLow[s]) * 0.018f;
        c->trainBody[s] += (n * c->trainHit * c->trainHit - c->trainBody[s]) * 0.035f;
        float x = (c->trainLow[s] * 1.1f + c->trainBody[s] * 1.5f) * g;
        if (s) *r += x; else *l += x;
    }
}

/// Мягкое эхо большого зала для музыки и чаши.
static float hall(Calm *c, int s, float x) {
    static const int length[COMBS] = {1687, 1801, 1931, 2039}, all[2] = {556, 341};
    float sum = 0;
    for (int i = 0; i < COMBS; i++) {
        int *at = &c->combAt[s][i];
        float *cell = &c->comb[s][i][*at], y = *cell;
        c->damp[s][i] += (y - c->damp[s][i]) * 0.35f;
        *cell = x + c->damp[s][i] * 0.88f + 1e-20f;
        if (++*at >= length[i] - s * 23) *at = 0;
        sum += y;
    }
    sum *= 0.25f;
    for (int i = 0; i < 2; i++) {
        int *at = &c->passAt[s][i];
        float *cell = &c->pass[s][i][*at], y = *cell - sum * 0.5f;
        *cell = sum + y * 0.5f;
        if (++*at >= all[i] + s * 17) *at = 0;
        sum = y;
    }
    return sum;
}

/// До половины громкости ничего не меняет, дальше мягко прижимает.
static float soft(float x) {
    float a = fabsf(x);
    if (a <= 0.5f) return x;
    a = 0.5f + 0.48f * tanhf((a - 0.5f) / 0.48f);
    return x < 0 ? -a : a;
}

void calm_render(Calm *c, float *out, int frames) {
    typedef void (*Sound)(Calm *, float, float *, float *);
    static const Sound sounds[CALM_COUNT] = {rain, sea, wind, fire, noise, music, bowl, beat, thunder, stream, leaves, crickets, cave, space, ship, solar, stardust, pulsar, signals, choir, chimes, whole, fan, plane, train};
    // сколько каждого уходит в эхо
    static const float far_[CALM_COUNT] = {[CALM_MUSIC] = 1, [CALM_BOWL] = 1, [CALM_CAVE] = 1, [CALM_SPACE] = 0.6f, [CALM_SOLAR] = 0.7f, [CALM_STARDUST] = 1, [CALM_PULSAR] = 0.5f, [CALM_SIGNALS] = 1, [CALM_CHOIR] = 0.9f, [CALM_CHIMES] = 0.8f, [CALM_CRICKETS] = 0.25f, [CALM_THUNDER] = 0.4f};
    // поровну на слух
    static const float even[CALM_COUNT] = {1.2f, 1.0f, 1.3f, 1.9f, 0.55f, 1.0f, 1.0f, 0.55f, 2.0f, 2.2f, 1.7f, 3.5f, 2.8f, 0.7f, 0.4f, 1.2f, 2.2f, 1.3f, 2.0f, 0.55f, 3.5f, 1.2f, 0.7f, 0.9f, 1.4f};
    float want[CALM_COUNT], master = get(&c->wantMaster), slow = 1 - expf(-1 / (0.25f * RATE));
    float beatTo = get(&c->wantBeat), toneTo = get(&c->wantTone);
    for (int i = 0; i < CALM_COUNT; i++) want[i] = get(&c->want[i]) * get(&c->want[i]) * even[i];
    float shape[4];
    for (int i = 0; i < 4; i++) shape[i] = get(&c->wantShape[i]);
    // яркость: среднее положение ничего не меняет, влево срез опускается до 700 Гц
    for (int f = 0; f < frames; f++) {
        float dry[2] = {0, 0}, wet[2] = {0, 0};
        c->beat += (beatTo - c->beat) * slow, c->tone += (toneTo - c->tone) * slow;
        c->bright += (shape[0] - c->bright) * slow, c->space += (shape[1] - c->space) * slow;
        c->pace += (shape[2] - c->pace) * slow, c->drift += (shape[3] - c->drift) * slow;
        for (int i = 0; i < CALM_COUNT; i++) {
            c->now[i] += (want[i] - c->now[i]) * slow;
            if (c->now[i] < 1e-5f) { if (want[i] == 0) c->now[i] = 0; if (c->now[i] == 0) continue; }
            // звуки сами становятся то тише, то громче, каждый в своё время
            float breath = 1 - c->drift * 0.45f * (1 + spin(&c->breath[i], 0.011f + 0.0017f * (i % 7)));
            float x[2] = {0, 0}, k = far_[i];
            sounds[i](c, c->now[i] * breath, &x[0], &x[1]);
            for (int s = 0; s < 2; s++) dry[s] += x[s] * (1 - k * 0.25f), wet[s] += x[s] * k;
        }
        c->master += (master - c->master) * slow;
        // половина ползунка: треть секунды эха, край: огромный зал для всего
        float echo = c->space * 1.8f, all = c->space > 0.5f ? (c->space - 0.5f) * 0.7f : 0;
        float dark = c->bright < 0.5f ? 0.09f * powf(10, c->bright * 2.09f) : 1, shine = c->bright > 0.5f ? (c->bright - 0.5f) * 1.6f : 0;
        for (int s = 0; s < 2; s++) {
            float v = dry[s] + hall(c, s, wet[s] + dry[s] * all) * echo;
            c->bit[s] += (v - c->bit[s]) * (dark < 1 ? dark : 0.35f);
            v = dark < 1 ? c->bit[s] : v + (v - c->bit[s]) * shine;
            out[2 * f + s] = soft(v * c->master);
        }
    }
}
