#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Voca Voca;
Voca *voca_open(const char *path);
void voca_close(Voca *model);
// Returns the number of mono samples written, or zero on failure.
size_t voca_render(Voca *model, const int64_t *tokens, const int64_t *stress,
                   size_t count, int64_t voice, float speed, int16_t *pcm, size_t capacity);

#ifdef __cplusplus
}
#endif
