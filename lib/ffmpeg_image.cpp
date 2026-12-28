#include "ffmpeg_image.h"

#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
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

namespace {

constexpr int kLinearToSrgbLutSize = 4096;

float g_srgb_to_linear[256];
uint8_t g_linear_to_srgb[kLinearToSrgbLutSize + 1];
bool g_color_luts_ready = false;

double srgb_decode_exact(double v) {
    if (v <= 0.04045) {
        return v / 12.92;
    }
    return pow((v + 0.055) / 1.055, 2.4);
}

double srgb_encode_exact(double v) {
    if (v <= 0.0031308) {
        return 12.92 * v;
    }
    return 1.055 * pow(v, 1.0 / 2.4) - 0.055;
}

void init_color_luts() {
    if (g_color_luts_ready) {
        return;
    }
    for (int i = 0; i < 256; i += 1) {
        g_srgb_to_linear[i] = (float)srgb_decode_exact((double)i / 255.0);
    }
    for (int i = 0; i <= kLinearToSrgbLutSize; i += 1) {
        double v = srgb_encode_exact((double)i / (double)kLinearToSrgbLutSize);
        long encoded = lround(v * 255.0);
        if (encoded < 0) encoded = 0;
        if (encoded > 255) encoded = 255;
        g_linear_to_srgb[i] = (uint8_t)encoded;
    }
    g_color_luts_ready = true;
}

inline float clamp01(float v) {
    if (v <= 0.0f) return 0.0f;
    if (v >= 1.0f) return 1.0f;
    return v;
}

inline uint8_t encode_linear(float v) {
    if (v <= 0.0f) return 0;
    if (v >= 1.0f) return 255;
    int idx = (int)(v * (float)kLinearToSrgbLutSize + 0.5f);
    if (idx < 0) idx = 0;
    if (idx > kLinearToSrgbLutSize) idx = kLinearToSrgbLutSize;
    return g_linear_to_srgb[idx];
}

inline void decode_pixel(const uint8_t *row, int x, int channels, float out[4]) {
    const uint8_t *p = row + (size_t)x * (size_t)channels;
    switch (channels) {
    case 1: {
        float v = g_srgb_to_linear[p[0]];
        out[0] = out[1] = out[2] = v;
        out[3] = 1.0f;
        break;
    }
    case 2: {
        float v = g_srgb_to_linear[p[0]];
        out[0] = out[1] = out[2] = v;
        out[3] = (float)p[1] / 255.0f;
        break;
    }
    case 3: {
        out[0] = g_srgb_to_linear[p[0]];
        out[1] = g_srgb_to_linear[p[1]];
        out[2] = g_srgb_to_linear[p[2]];
        out[3] = 1.0f;
        break;
    }
    case 4: {
        out[0] = g_srgb_to_linear[p[0]];
        out[1] = g_srgb_to_linear[p[1]];
        out[2] = g_srgb_to_linear[p[2]];
        out[3] = (float)p[3] / 255.0f;
        break;
    }
    default:
        out[0] = out[1] = out[2] = 0.0f;
        out[3] = 1.0f;
        break;
    }
}

inline void store_pixel(uint8_t *row, int x, int channels, const float in[4]) {
    float r = clamp01(in[0]);
    float g = clamp01(in[1]);
    float b = clamp01(in[2]);
    float a = clamp01(in[3]);
    uint8_t *p = row + (size_t)x * (size_t)channels;
    switch (channels) {
    case 1:
        p[0] = encode_linear(0.2126f * r + 0.7152f * g + 0.0722f * b);
        break;
    case 2: {
        p[0] = encode_linear(0.2126f * r + 0.7152f * g + 0.0722f * b);
        long av = lround((double)a * 255.0);
        p[1] = (uint8_t)(av < 0 ? 0 : (av > 255 ? 255 : av));
        break;
    }
    case 3:
        p[0] = encode_linear(r);
        p[1] = encode_linear(g);
        p[2] = encode_linear(b);
        break;
    case 4: {
        p[0] = encode_linear(r);
        p[1] = encode_linear(g);
        p[2] = encode_linear(b);
        long av = lround((double)a * 255.0);
        p[3] = (uint8_t)(av < 0 ? 0 : (av > 255 ? 255 : av));
        break;
    }
    default:
        break;
    }
}

struct Axis_Filter {
    int dst_len;
    int *offsets;
    int *indices;
    float *weights;
};

void free_axis_filter(Axis_Filter *f) {
    free(f->offsets);
    free(f->indices);
    free(f->weights);
    memset(f, 0, sizeof(*f));
}

int build_axis_filter(int src_len, int dst_len, Axis_Filter *f) {
    memset(f, 0, sizeof(*f));
    f->dst_len = dst_len;
    f->offsets = (int *)calloc((size_t)dst_len + 1, sizeof(int));
    int capacity = (dst_len <= src_len)
        ? (src_len + 2 * dst_len + 8)
        : (2 * dst_len + 2);
    f->indices = (int *)malloc((size_t)capacity * sizeof(int));
    f->weights = (float *)malloc((size_t)capacity * sizeof(float));
    if (f->offsets == NULL || f->indices == NULL || f->weights == NULL) {
        free_axis_filter(f);
        return 0;
    }

    int count = 0;
    for (int i = 0; i < dst_len; i += 1) {
        f->offsets[i] = count;
        if (dst_len <= src_len) {
            double scale = (double)src_len / (double)dst_len;
            double start = (double)i * scale;
            double end = (double)(i + 1) * scale;
            int j0 = (int)floor(start);
            int j1 = (int)ceil(end);
            if (j0 < 0) j0 = 0;
            if (j1 > src_len) j1 = src_len;
            for (int j = j0; j < j1; j += 1) {
                double lo = start > (double)j ? start : (double)j;
                double hi = end < (double)(j + 1) ? end : (double)(j + 1);
                if (hi <= lo) {
                    continue;
                }
                if (count >= capacity) {
                    free_axis_filter(f);
                    return 0;
                }
                f->indices[count] = j;
                f->weights[count] = (float)((hi - lo) / scale);
                count += 1;
            }
        } else {
            double pos = ((double)i + 0.5) * (double)src_len / (double)dst_len - 0.5;
            if (pos < 0.0) pos = 0.0;
            double max_pos = (double)(src_len - 1);
            if (pos > max_pos) pos = max_pos;
            int j0 = (int)floor(pos);
            double frac = pos - (double)j0;
            int j1 = (j0 + 1 < src_len) ? (j0 + 1) : j0;
            if (j0 == j1) {
                f->indices[count] = j0;
                f->weights[count] = 1.0f;
                count += 1;
            } else {
                f->indices[count] = j0;
                f->weights[count] = (float)(1.0 - frac);
                count += 1;
                f->indices[count] = j1;
                f->weights[count] = (float)frac;
                count += 1;
            }
        }
    }
    f->offsets[dst_len] = count;
    return 1;
}

} // namespace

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
    if (src_channels < 1 || src_channels > 4) {
        set_error("unsupported source channel count: %d", src_channels);
        return 0;
    }
    if (dst_channels < 1 || dst_channels > 4) {
        set_error("unsupported destination channel count: %d", dst_channels);
        return 0;
    }

    init_color_luts();

    Axis_Filter fx, fy;
    if (!build_axis_filter(src_w, dst_w, &fx) || !build_axis_filter(src_h, dst_h, &fy)) {
        free_axis_filter(&fx);
        free_axis_filter(&fy);
        set_error("failed to build linear-light resampling filters");
        return 0;
    }

    float *inter = (float *)malloc(
        (size_t)src_h * (size_t)dst_w * 4 * sizeof(float)
    );
    float *src_lin = (float *)malloc((size_t)src_w * 4 * sizeof(float));
    float *out_lin = (float *)malloc((size_t)dst_w * 4 * sizeof(float));
    if (inter == NULL || src_lin == NULL || out_lin == NULL) {
        free(inter);
        free(src_lin);
        free(out_lin);
        free_axis_filter(&fx);
        free_axis_filter(&fy);
        set_error("out of memory during linear-light resampling");
        return 0;
    }

    // Horizontal pass: source rows -> intermediate rows (linear light).
    for (int y = 0; y < src_h; y += 1) {
        const uint8_t *src_row = src + (size_t)y * (size_t)src_w * (size_t)src_channels;
        for (int x = 0; x < src_w; x += 1) {
            decode_pixel(src_row, x, src_channels, src_lin + (size_t)x * 4);
        }
        float *dst_row = inter + (size_t)y * (size_t)dst_w * 4;
        for (int dx = 0; dx < dst_w; dx += 1) {
            float r = 0.0f, g = 0.0f, b = 0.0f, a = 0.0f;
            int begin = fx.offsets[dx];
            int end = fx.offsets[dx + 1];
            for (int k = begin; k < end; k += 1) {
                const float *p = src_lin + (size_t)fx.indices[k] * 4;
                float w = fx.weights[k];
                r += p[0] * w;
                g += p[1] * w;
                b += p[2] * w;
                a += p[3] * w;
            }
            float *o = dst_row + (size_t)dx * 4;
            o[0] = r;
            o[1] = g;
            o[2] = b;
            o[3] = a;
        }
    }

    // Vertical pass: intermediate rows -> destination rows.
    for (int dy = 0; dy < dst_h; dy += 1) {
        memset(out_lin, 0, (size_t)dst_w * 4 * sizeof(float));
        int begin = fy.offsets[dy];
        int end = fy.offsets[dy + 1];
        for (int k = begin; k < end; k += 1) {
            const float *src_row = inter + (size_t)fy.indices[k] * (size_t)dst_w * 4;
            float w = fy.weights[k];
            for (int x = 0; x < dst_w; x += 1) {
                const float *p = src_row + (size_t)x * 4;
                float *o = out_lin + (size_t)x * 4;
                o[0] += p[0] * w;
                o[1] += p[1] * w;
                o[2] += p[2] * w;
                o[3] += p[3] * w;
            }
        }
        uint8_t *dst_row = dst + (size_t)dy * (size_t)dst_w * (size_t)dst_channels;
        for (int x = 0; x < dst_w; x += 1) {
            store_pixel(dst_row, x, dst_channels, out_lin + (size_t)x * 4);
        }
    }

    free(inter);
    free(src_lin);
    free(out_lin);
    free_axis_filter(&fx);
    free_axis_filter(&fy);

    g_last_error[0] = '\0';
    return 1;
}

typedef struct VideoState {
    AVFormatContext *fmt_ctx;
    AVCodecContext *dec_ctx;
    AVPacket *pkt;
    AVFrame *frame;
    struct SwsContext *sws_ctx;
    int stream_index;
    int src_w;
    int src_h;
    int out_w;
    int out_h;
    int out_channels;
    int flushed;
} VideoState;

static enum AVPixelFormat output_format_for_channels(int channels) {
    switch (channels) {
    case 1:
        return AV_PIX_FMT_GRAY8;
    case 3:
        return AV_PIX_FMT_RGB24;
    default:
        return AV_PIX_FMT_NONE;
    }
}

extern "C" void *video_open(
    const char *path,
    int *out_width,
    int *out_height,
    double *out_fps
) {
    if (path == NULL) {
        set_error("video path must not be null");
        return NULL;
    }

    VideoState *s = (VideoState *)calloc(1, sizeof(VideoState));
    if (s == NULL) {
        set_error("failed to allocate video state");
        return NULL;
    }
    s->stream_index = -1;

    if (avformat_open_input(&s->fmt_ctx, path, NULL, NULL) < 0) {
        set_error("failed to open video: %s", path);
        free(s);
        return NULL;
    }
    if (avformat_find_stream_info(s->fmt_ctx, NULL) < 0) {
        set_error("failed to find stream info for video: %s", path);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }

    const AVCodec *decoder = NULL;
    int idx = av_find_best_stream(s->fmt_ctx, AVMEDIA_TYPE_VIDEO, -1, -1, &decoder, 0);
    if (idx < 0 || decoder == NULL) {
        set_error("no video stream found in: %s", path);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }
    s->stream_index = idx;

    AVStream *stream = s->fmt_ctx->streams[idx];
    s->dec_ctx = avcodec_alloc_context3(decoder);
    if (s->dec_ctx == NULL || avcodec_parameters_to_context(s->dec_ctx, stream->codecpar) < 0) {
        set_error("failed to configure video decoder");
        avcodec_free_context(&s->dec_ctx);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }
    s->dec_ctx->thread_count = 0;

    if (avcodec_open2(s->dec_ctx, decoder, NULL) < 0) {
        set_error("failed to open video decoder");
        avcodec_free_context(&s->dec_ctx);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }

    s->src_w = s->dec_ctx->width;
    s->src_h = s->dec_ctx->height;
    if (s->src_w <= 0 || s->src_h <= 0) {
        set_error("invalid video dimensions");
        avcodec_free_context(&s->dec_ctx);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }

    s->pkt = av_packet_alloc();
    s->frame = av_frame_alloc();
    if (s->pkt == NULL || s->frame == NULL) {
        set_error("failed to allocate video frame buffers");
        av_frame_free(&s->frame);
        av_packet_free(&s->pkt);
        avcodec_free_context(&s->dec_ctx);
        avformat_close_input(&s->fmt_ctx);
        free(s);
        return NULL;
    }

    if (out_width != NULL) *out_width = s->src_w;
    if (out_height != NULL) *out_height = s->src_h;
    if (out_fps != NULL) {
        double fps = av_q2d(stream->avg_frame_rate);
        if (!(fps > 0.0)) {
            fps = av_q2d(stream->r_frame_rate);
        }
        *out_fps = fps > 0.0 ? fps : 30.0;
    }

    g_last_error[0] = '\0';
    return s;
}

static int ensure_video_sws(VideoState *s, int dst_w, int dst_h, int dst_channels) {
    enum AVPixelFormat dst_fmt = output_format_for_channels(dst_channels);
    if (dst_fmt == AV_PIX_FMT_NONE) {
        set_error("unsupported video output channel count: %d", dst_channels);
        return 0;
    }

    if (s->sws_ctx != NULL &&
        s->out_w == dst_w &&
        s->out_h == dst_h &&
        s->out_channels == dst_channels) {
        return 1;
    }

    int flags = SWS_BILINEAR;
    if (dst_w < s->src_w || dst_h < s->src_h) {
        flags = SWS_AREA;
    }

    struct SwsContext *next = sws_getCachedContext(
        s->sws_ctx,
        s->src_w,
        s->src_h,
        s->dec_ctx->pix_fmt,
        dst_w,
        dst_h,
        dst_fmt,
        flags,
        NULL,
        NULL,
        NULL
    );
    if (next == NULL) {
        set_error("failed to create video scaler context");
        return 0;
    }

    s->sws_ctx = next;
    s->out_w = dst_w;
    s->out_h = dst_h;
    s->out_channels = dst_channels;
    return 1;
}

extern "C" int video_read_frame(
    void *ctx,
    uint8_t *dst,
    int dst_w,
    int dst_h,
    int dst_channels
) {
    VideoState *s = (VideoState *)ctx;
    if (s == NULL || dst == NULL) {
        set_error("invalid video read arguments");
        return 0;
    }
    if (dst_w <= 0 || dst_h <= 0) {
        set_error("invalid video output dimensions");
        return 0;
    }
    if (!ensure_video_sws(s, dst_w, dst_h, dst_channels)) {
        return 0;
    }

    for (;;) {
        int r = avcodec_receive_frame(s->dec_ctx, s->frame);
        if (r == 0) {
            uint8_t *dst_data[4] = { dst, NULL, NULL, NULL };
            int dst_linesize[4] = { dst_w * dst_channels, 0, 0, 0 };
            int rows = sws_scale(
                s->sws_ctx,
                (const uint8_t *const *)s->frame->data,
                s->frame->linesize,
                0,
                s->src_h,
                dst_data,
                dst_linesize
            );
            av_frame_unref(s->frame);
            if (rows != dst_h) {
                set_error("video scaler produced %d rows, expected %d", rows, dst_h);
                return 0;
            }
            return 1;
        }
        if (r == AVERROR_EOF) {
            return 0;
        }
        if (r != AVERROR(EAGAIN)) {
            set_error("failed to decode video frame");
            return 0;
        }

        int got_packet = 0;
        while (av_read_frame(s->fmt_ctx, s->pkt) >= 0) {
            if (s->pkt->stream_index == s->stream_index) {
                int send_ret = avcodec_send_packet(s->dec_ctx, s->pkt);
                av_packet_unref(s->pkt);
                if (send_ret < 0 && send_ret != AVERROR(EAGAIN)) {
                    set_error("failed to send video packet to decoder");
                    return 0;
                }
                got_packet = 1;
                break;
            }
            av_packet_unref(s->pkt);
        }

        if (!got_packet) {
            if (!s->flushed) {
                int send_ret = avcodec_send_packet(s->dec_ctx, NULL);
                s->flushed = 1;
                if (send_ret < 0 && send_ret != AVERROR_EOF) {
                    set_error("failed to flush video decoder");
                    return 0;
                }
            }
        }
    }
}

extern "C" void video_close(void *ctx) {
    VideoState *s = (VideoState *)ctx;
    if (s == NULL) {
        return;
    }
    if (s->sws_ctx != NULL) {
        sws_freeContext(s->sws_ctx);
    }
    av_frame_free(&s->frame);
    av_packet_free(&s->pkt);
    avcodec_free_context(&s->dec_ctx);
    avformat_close_input(&s->fmt_ctx);
    free(s);
}
