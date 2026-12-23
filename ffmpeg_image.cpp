#include "ffmpeg_image.h"

#include <stdarg.h>
#include <stdio.h>

extern "C" {
#include <libavutil/pixfmt.h>
#include <libswscale/swscale.h>
}

static char g_last_error[256] = {0};

static void set_error(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    vsnprintf(g_last_error, sizeof(g_last_error), fmt, args);
    va_end(args);
}

extern "C" const char *ffmpeg_last_error(void) {
    return g_last_error;
}

/* Map the channel layout used by core:image to an FFmpeg packed pixel format. */
static enum AVPixelFormat format_for_channels(int channels) {
    switch (channels) {
    case 1:
        return AV_PIX_FMT_GRAY8;
    case 2:
        return AV_PIX_FMT_YA8;
    case 3:
        return AV_PIX_FMT_RGB24;
    case 4:
        return AV_PIX_FMT_RGBA;
    default:
        return AV_PIX_FMT_NONE;
    }
}

extern "C" int ffmpeg_downscale_image(
    const uint8_t *src,
    int src_w,
    int src_h,
    int src_channels,
    uint8_t *dst,
    int dst_w,
    int dst_h,
    int dst_channels
) {
    if (src == NULL || dst == NULL) {
        set_error("source and destination buffers must not be null");
        return 0;
    }
    if (src_w <= 0 || src_h <= 0 || dst_w <= 0 || dst_h <= 0) {
        set_error("image dimensions must be positive");
        return 0;
    }

    enum AVPixelFormat src_fmt = format_for_channels(src_channels);
    if (src_fmt == AV_PIX_FMT_NONE) {
        set_error("unsupported source channel count: %d", src_channels);
        return 0;
    }

    enum AVPixelFormat dst_fmt = format_for_channels(dst_channels);
    if (dst_fmt == AV_PIX_FMT_NONE) {
        set_error("unsupported destination channel count: %d", dst_channels);
        return 0;
    }

    /*
     * SWS_AREA averages all source pixels that contribute to a destination
     * pixel, which is what we want when shrinking. SWS_BILINEAR is used when
     * the target is larger than the source instead.
     */
    int flags = (dst_w <= src_w && dst_h <= src_h) ? SWS_AREA : SWS_BILINEAR;

    SwsContext *ctx = sws_getContext(
        src_w, src_h, src_fmt,
        dst_w, dst_h, dst_fmt,
        flags, NULL, NULL, NULL
    );
    if (ctx == NULL) {
        set_error("failed to create swscale context");
        return 0;
    }

    /*
     * core:image stores tightly packed rows (no per-row padding), so a single
     * plane with stride = width * channels is all FFmpeg needs.
     */
    const uint8_t *src_slice[4] = { src, NULL, NULL, NULL };
    int src_stride[4] = { src_w * src_channels, 0, 0, 0 };

    uint8_t *dst_slice[4] = { dst, NULL, NULL, NULL };
    int dst_stride[4] = { dst_w * dst_channels, 0, 0, 0 };

    int scaled_rows = sws_scale(
        ctx,
        src_slice, src_stride,
        0, src_h,
        dst_slice, dst_stride
    );

    sws_freeContext(ctx);

    if (scaled_rows != dst_h) {
        set_error("sws_scale produced %d rows, expected %d", scaled_rows, dst_h);
        return 0;
    }

    g_last_error[0] = '\0';
    return 1;
}
