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
    return c;
}
void calm_free(Calm *c) { free(c); }
void calm_volume(Calm *c, int i, float v) { if (i >= 0 && i < CALM_COUNT) put(&c->want[i], hold(v, 0, 1)); }
void calm_master(Calm *c, float v) { put(&c->wantMaster, hold(v, 0, 1)); }
void calm_beat(Calm *c, float hz) { put(&c->wantBeat, hold(hz, 0.5f, 40)); }
void calm_tone(Calm *c, float hz) { put(&c->wantTone, hold(hz, 60, 2000)); }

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
    if (unit(c) < 0.5f / RATE) c->busy = between(c, 6, 28);
    c->busy += (3 - c->busy) * 0.00003f;
    for (int s = 0; s < 2; s++) {
        float n = white(c);
        c->fireLow[s] += (n - c->fireLow[s]) * 0.028f;
        c->fireDeep[s] += (c->fireLow[s] - c->fireDeep[s]) * 0.012f;
        x[s] = c->fireLow[s] * 0.22f * c->flicker + c->fireDeep[s] * 1.4f * c->flicker;
    }
    if (unit(c) < c->busy / RATE) for (int i = 0; i < POPS; i++) if (c->pops[i].level < 0.0002f) {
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
        c->bowlWait = between(c, 9, 15);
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
    static const Sound sounds[CALM_COUNT] = {rain, sea, wind, fire, noise, music, bowl, beat};
    // поровну на слух
    static const float even[CALM_COUNT] = {1.2f, 1.0f, 1.3f, 1.9f, 0.55f, 1.0f, 1.1f, 0.55f};
    float want[CALM_COUNT], master = get(&c->wantMaster), slow = 1 - expf(-1 / (0.25f * RATE));
    float beatTo = get(&c->wantBeat), toneTo = get(&c->wantTone);
    for (int i = 0; i < CALM_COUNT; i++) want[i] = get(&c->want[i]) * get(&c->want[i]) * even[i];
    for (int f = 0; f < frames; f++) {
        float dry[2] = {0, 0}, wet[2] = {0, 0};
        c->beat += (beatTo - c->beat) * slow, c->tone += (toneTo - c->tone) * slow;
        for (int i = 0; i < CALM_COUNT; i++) {
            c->now[i] += (want[i] - c->now[i]) * slow;
            if (c->now[i] < 1e-5f) { if (want[i] == 0) c->now[i] = 0; if (c->now[i] == 0) continue; }
            float *to = i == CALM_MUSIC || i == CALM_BOWL ? wet : dry;
            sounds[i](c, c->now[i], &to[0], &to[1]);
        }
        c->master += (master - c->master) * slow;
        for (int s = 0; s < 2; s++) out[2 * f + s] = soft((dry[s] + wet[s] * 0.75f + hall(c, s, wet[s]) * 0.9f) * c->master);
    }
}
