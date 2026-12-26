// Фоновые звуки Ambient mode. Считаются на ходу, поэтому не повторяются и не щёлкают на стыке.
// Обычный C без системных вызовов: подойдёт и для Windows.
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { CALM_RAIN, CALM_SEA, CALM_WIND, CALM_FIRE, CALM_NOISE, CALM_MUSIC, CALM_BOWL, CALM_BEAT, CALM_COUNT };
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
/// Стерео 48 кГц вперемежку. Только из одного потока.
void calm_render(Calm *c, float *out, int frames);

#ifdef __cplusplus
}
#endif
