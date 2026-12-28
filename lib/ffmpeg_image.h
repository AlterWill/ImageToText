#ifndef FFMPEG_IMAGE_H
#define FFMPEG_IMAGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns 1 on success, 0 on failure. Check ffmpeg_last_error() on failure. */
int ffmpeg_downscale_image(
    const uint8_t *src,
    int src_w,
    int src_h,
    int src_channels,
    uint8_t *dst,
    int dst_w,
    int dst_h,
    int dst_channels
);

const char *ffmpeg_last_error(void);

/* Video decoding helpers. Returns an opaque stream handle on success, NULL on failure. */
void *video_open(const char *path, int *out_width, int *out_height, double *out_fps);

/* Reads and scales the next video frame. dst_channels must be 1 (GRAY8) or 3 (RGB24). Returns 1 on success, 0 at EOF/error. */
int video_read_frame(void *ctx, uint8_t *dst, int dst_w, int dst_h, int dst_channels);

void video_close(void *ctx);

#ifdef __cplusplus
}
#endif

#endif /* FFMPEG_IMAGE_H */
