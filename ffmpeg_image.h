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

#ifdef __cplusplus
}
#endif

#endif /* FFMPEG_IMAGE_H */
