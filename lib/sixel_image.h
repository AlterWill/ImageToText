#ifndef SIXEL_IMAGE_H
#define SIXEL_IMAGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Sixel_Context Sixel_Context;

enum Sixel_Color_Mode {
    SIXEL_COLOR_ADAPTIVE_256 = 0,
    SIXEL_COLOR_XTERM_256 = 1,
    SIXEL_COLOR_XTERM_16 = 2,
    SIXEL_COLOR_GRAYSCALE = 3
};

Sixel_Context *sixel_context_new(void);
void sixel_context_free(Sixel_Context *ctx);

/* Encodes one image into a reusable double-buffered result.
 * channels must be 1 (gray8) or 3 (rgb24).
 * Returns 1 on success. The returned pointer stays valid until the same
 * buffer is reused two encodes later. */
int sixel_image_encode(
    Sixel_Context *ctx,
    const uint8_t *pixels,
    int width,
    int height,
    int channels,
    int color_mode,
    const uint8_t **out_data,
    int *out_len
);

const char *sixel_last_error(void);

#ifdef __cplusplus
}
#endif

#endif /* SIXEL_IMAGE_H */
