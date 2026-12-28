#include "sixel_image.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <sixel.h>

typedef struct Sixel_Buffer {
    uint8_t *data;
    size_t len;
    size_t cap;
} Sixel_Buffer;

struct Sixel_Context {
    Sixel_Buffer buffers[2];
    int write_index;
    uint8_t *gray_buf;
    size_t gray_cap;
};

static char g_sixel_error[256] = {0};

static void set_sixel_error(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    vsnprintf(g_sixel_error, sizeof(g_sixel_error), fmt, args);
    va_end(args);
}

static int buffer_reserve(Sixel_Buffer *buf, size_t extra) {
    if (extra > (size_t)-1 - buf->len) {
        return 0;
    }
    size_t need = buf->len + extra;
    if (need <= buf->cap) {
        return 1;
    }

    size_t cap = buf->cap > 0 ? buf->cap : 16384;
    while (cap < need) {
        if (cap > (size_t)-1 / 2) {
            cap = need;
            break;
        }
        cap *= 2;
    }

    uint8_t *next = (uint8_t *)realloc(buf->data, cap);
    if (next == NULL) {
        return 0;
    }
    buf->data = next;
    buf->cap = cap;
    return 1;
}

static int sixel_write_cb(char *data, int size, void *priv) {
    if (size < 0) {
        return -1;
    }
    Sixel_Buffer *buf = (Sixel_Buffer *)priv;
    if (!buffer_reserve(buf, (size_t)size)) {
        set_sixel_error("failed to grow sixel output buffer");
        return -1;
    }
    if (size > 0) {
        memcpy(buf->data + buf->len, data, (size_t)size);
        buf->len += (size_t)size;
    }
    return 0;
}

static int ensure_gray_buffer(Sixel_Context *ctx, size_t count) {
    if (count <= ctx->gray_cap) {
        return 1;
    }
    uint8_t *next = (uint8_t *)realloc(ctx->gray_buf, count);
    if (next == NULL) {
        set_sixel_error("failed to allocate grayscale scratch buffer");
        return 0;
    }
    ctx->gray_buf = next;
    ctx->gray_cap = count;
    return 1;
}

Sixel_Context *sixel_context_new(void) {
    Sixel_Context *ctx = (Sixel_Context *)calloc(1, sizeof(Sixel_Context));
    if (ctx == NULL) {
        set_sixel_error("failed to allocate sixel context");
        return NULL;
    }
    g_sixel_error[0] = '\0';
    return ctx;
}

void sixel_context_free(Sixel_Context *ctx) {
    if (ctx == NULL) {
        return;
    }
    free(ctx->buffers[0].data);
    free(ctx->buffers[1].data);
    free(ctx->gray_buf);
    free(ctx);
}

const char *sixel_last_error(void) {
    return g_sixel_error;
}

int sixel_image_encode(
    Sixel_Context *ctx,
    const uint8_t *pixels,
    int width,
    int height,
    int channels,
    int color_mode,
    const uint8_t **out_data,
    int *out_len
) {
    if (ctx == NULL || pixels == NULL || out_data == NULL || out_len == NULL) {
        set_sixel_error("invalid sixel encode arguments");
        return 0;
    }
    if (width <= 0 || height <= 0) {
        set_sixel_error("invalid sixel image dimensions");
        return 0;
    }
    if (channels != 1 && channels != 3) {
        set_sixel_error("unsupported sixel input channel count: %d", channels);
        return 0;
    }

    const uint8_t *input = pixels;
    int input_channels = channels;
    if (color_mode == SIXEL_COLOR_GRAYSCALE && channels == 3) {
        size_t count = (size_t)width * (size_t)height;
        if (!ensure_gray_buffer(ctx, count)) {
            return 0;
        }
        for (size_t i = 0; i < count; i += 1) {
            int r = pixels[i * 3 + 0];
            int g = pixels[i * 3 + 1];
            int b = pixels[i * 3 + 2];
            ctx->gray_buf[i] = (uint8_t)((r * 77 + g * 150 + b * 29) >> 8);
        }
        input = ctx->gray_buf;
        input_channels = 1;
    }

    int pixel_format = input_channels == 1 ? SIXEL_PIXELFORMAT_G8 : SIXEL_PIXELFORMAT_RGB888;

    sixel_dither_t *dither = NULL;
    SIXELSTATUS status = SIXEL_OK;
    int destroy_dither = 0;

    switch (color_mode) {
    case SIXEL_COLOR_ADAPTIVE_256:
        status = sixel_dither_new(&dither, 256, NULL);
        if (SIXEL_FAILED(status) || dither == NULL) {
            set_sixel_error("sixel_dither_new failed: %s", sixel_helper_format_error(status));
            return 0;
        }
        destroy_dither = 1;
        status = sixel_dither_initialize(
            dither,
            (unsigned char *)input,
            width,
            height,
            pixel_format,
            SIXEL_LARGE_AUTO,
            SIXEL_REP_AUTO,
            SIXEL_QUALITY_HIGH
        );
        if (SIXEL_FAILED(status)) {
            set_sixel_error("sixel_dither_initialize failed: %s", sixel_helper_format_error(status));
            sixel_dither_unref(dither);
            return 0;
        }
        sixel_dither_set_pixelformat(dither, pixel_format);
        break;

    case SIXEL_COLOR_XTERM_256:
        dither = sixel_dither_get(SIXEL_BUILTIN_XTERM256);
        if (dither == NULL) {
            set_sixel_error("failed to get libsixel xterm256 dither");
            return 0;
        }
        sixel_dither_set_pixelformat(dither, pixel_format);
        break;

    case SIXEL_COLOR_XTERM_16:
        dither = sixel_dither_get(SIXEL_BUILTIN_XTERM16);
        if (dither == NULL) {
            set_sixel_error("failed to get libsixel xterm16 dither");
            return 0;
        }
        sixel_dither_set_pixelformat(dither, pixel_format);
        break;

    case SIXEL_COLOR_GRAYSCALE:
        dither = sixel_dither_get(SIXEL_BUILTIN_G8);
        if (dither == NULL) {
            set_sixel_error("failed to get libsixel grayscale dither");
            return 0;
        }
        sixel_dither_set_pixelformat(dither, SIXEL_PIXELFORMAT_G8);
        break;

    default:
        set_sixel_error("unknown sixel color mode: %d", color_mode);
        return 0;
    }

    Sixel_Buffer *buf = &ctx->buffers[ctx->write_index];
    buf->len = 0;

    sixel_output_t *output = NULL;
    status = sixel_output_new(&output, sixel_write_cb, buf, NULL);
    if (SIXEL_FAILED(status) || output == NULL) {
        set_sixel_error("sixel_output_new failed: %s", sixel_helper_format_error(status));
        if (destroy_dither) {
            sixel_dither_unref(dither);
        }
        return 0;
    }
    sixel_output_set_encode_policy(output, SIXEL_ENCODEPOLICY_AUTO);

    status = sixel_encode(
        (unsigned char *)input,
        width,
        height,
        3,
        dither,
        output
    );
    if (SIXEL_FAILED(status)) {
        set_sixel_error("sixel encode failed: %s", sixel_helper_format_error(status));
        sixel_output_unref(output);
        if (destroy_dither) {
            sixel_dither_unref(dither);
        }
        return 0;
    }

    sixel_output_unref(output);
    if (destroy_dither) {
        sixel_dither_unref(dither);
    }

    *out_data = buf->data;
    *out_len = (int)buf->len;
    ctx->write_index ^= 1;
    g_sixel_error[0] = '\0';
    return 1;
}
