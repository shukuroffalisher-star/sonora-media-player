// Фоновые звуки Ambient mode. Музыка и шумы считаются на ходу, природе можно дать настоящую запись.
// Обычный C без системных вызовов: подойдёт и для Windows.
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

enum {
    CALM_RAIN, CALM_SEA, CALM_WIND, CALM_FIRE, CALM_NOISE, CALM_MUSIC, CALM_BOWL, CALM_BEAT,
    CALM_THUNDER, CALM_STREAM, CALM_LEAVES, CALM_CRICKETS, CALM_CAVE,
    CALM_SPACE, CALM_SHIP, CALM_SOLAR, CALM_STARDUST, CALM_PULSAR, CALM_SIGNALS,
    CALM_CHOIR, CALM_CHIMES, CALM_WHITE, CALM_FAN, CALM_PLANE, CALM_TRAIN, CALM_ICE,
    CALM_COUNT
};
typedef struct Calm Calm;

Calm *calm_new(unsigned seed); // NULL, если нет памяти
void calm_free(Calm *c);
/// Из любого потока. Громкость от 0 до 1, новое значение приходит плавно.
void calm_volume(Calm *c, int sound, float volume);
void calm_master(Calm *c, float volume);
/// Ритм в герцах: разница между левым и правым ухом.
void calm_beat(Calm *c, float hz);
/// Тон музыки, чаши и ритма, Гц.
void calm_tone(Calm *c, float hz);
/// Всё от 0 до 1, посередине обычное звучание. Яркость: глуше или звонче. Простор: сколько эха.
/// Темп: как часто что-то происходит. Дыхание: насколько громкость звуков сама плавает.
void calm_shape(Calm *c, float bright, float space, float pace, float drift);
/// Настоящая запись вместо рассчитанного звука: стерео 48 кГц вперемежку, `frames` кадров, от 10 секунд.
/// Крутится по кругу, конец сам перетекает в начало. Память должна жить дольше, чем `c`.
void calm_record(Calm *c, int sound, const short *pcm, int frames);
/// Стерео 48 кГц вперемежку. Только из одного потока.
void calm_render(Calm *c, float *out, int frames);

#ifdef __cplusplus
}
#endif
