// Reading and writing video files with FFmpeg's libraries. See evsmedia.h.
#include "evsmedia.h"

#include <stdio.h>
#include <string.h>

static void say(char *message, int size, const char *text) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s", text);
    }
}

#ifdef EVS_FFMPEG

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include <stdlib.h>

// Not the C++ standard library: Visual Studio's refuses compilers other than the one
// it was written for, and what is used of it here is little.

static inline int atLeast(int value, int least) { return value < least ? least : value; }
static inline int atMost(int value, int most) { return value > most ? most : value; }
static inline size_t lesser(size_t a, size_t b) { return a < b ? a : b; }

// Samples in a row, which grows as needed and keeps its room when it is emptied.
template <typename T>
struct Row {
    T *items = nullptr;
    size_t count = 0;
    size_t room = 0;

    Row() = default;
    Row(const Row &) = delete;
    Row &operator=(const Row &) = delete;
    ~Row() { free(items); }

    T *data() { return items; }
    size_t size() const { return count; }
    void clear() { count = 0; }

    // False when there is no memory for it: the row is then as it was.
    bool resize(size_t wanted) {
        if (wanted > room) {
            size_t more = room * 2 > wanted ? room * 2 : wanted;
            T *grown = (T *)realloc(items, more * sizeof(T));
            if (!grown) {
                return false;
            }
            items = grown;
            room = more;
        }
        count = wanted;
        return true;
    }

    bool append(const T *more, size_t howMany) {
        size_t at = count;
        if (!resize(at + howMany)) {
            return false;
        }
        memcpy(items + at, more, howMany * sizeof(T));
        return true;
    }

    // Lets go of the first `howMany`.
    void dropFirst(size_t howMany) {
        if (howMany >= count) {
            count = 0;
            return;
        }
        memmove(items, items + howMany, (count - howMany) * sizeof(T));
        count -= howMany;
    }
};

static void sayError(char *message, int size, const char *what, int code) {
    if (message && size > 0) {
        char reason[128] = {};
        av_strerror(code, reason, sizeof(reason));
        snprintf(message, (size_t)size, "%s: %s", what, reason);
    }
}

int evs_media_available(void) {
    return 1;
}

void evs_media_describe(char *text, int size) {
    if (text && size > 0) {
        snprintf(text, (size_t)size, "FFmpeg %s (%s)", av_version_info(), avcodec_license());
    }
}

// MARK: Reading

struct EVSMovie {
    AVFormatContext *format = nullptr;
    int videoIndex = -1, audioIndex = -1;
    AVCodecContext *video = nullptr, *audio = nullptr;
    AVPacket *packet = nullptr;
    AVFrame *frame = nullptr, *scaled = nullptr;
    EVSMovieInfo info = {};
    double startTime = 0;

    // Video.
    SwsContext *scaler = nullptr;
    int scalerFormat = -1, scalerWidth = 0, scalerHeight = 0;
    Row<uint16_t> luma, chroma;
    double skipUntil = -1;
    bool videoEnded = false, videoDraining = false;

    // Sound.
    SwrContext *resampler = nullptr;
    int outRate = 0, outChannels = 0;
    Row<float> pending;
    size_t pendingAt = 0;
    double pendingTime = 0;
    bool pendingTimed = false;
    double audioSkipUntil = -1;
    bool audioEnded = false, audioDraining = false;
};

static AVCodecContext *openDecoder(AVFormatContext *format, int index, bool threads, int *error) {
    AVStream *stream = format->streams[index];
    const AVCodec *codec = avcodec_find_decoder(stream->codecpar->codec_id);
    if (!codec) {
        *error = AVERROR_DECODER_NOT_FOUND;
        return nullptr;
    }
    AVCodecContext *context = avcodec_alloc_context3(codec);
    if (!context) {
        *error = AVERROR(ENOMEM);
        return nullptr;
    }
    *error = avcodec_parameters_to_context(context, stream->codecpar);
    if (*error >= 0) {
        context->pkt_timebase = stream->time_base;
        if (threads) {
            context->thread_count = 0;
            context->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
        }
        *error = avcodec_open2(context, codec, nullptr);
    }
    if (*error < 0) {
        avcodec_free_context(&context);
        return nullptr;
    }
    return context;
}

static void copyTag(AVDictionary *from, const char *key, char *to, size_t size) {
    if (to[0]) {
        return;
    }
    const AVDictionaryEntry *entry = av_dict_get(from, key, nullptr, 0);
    if (entry && entry->value) {
        snprintf(to, size, "%s", entry->value);
    }
}

// The libraries say what goes wrong, and keep what they merely notice to themselves:
// an app with a window has nowhere to put it.
static void quiet() {
    static bool done = false;
    if (!done) {
        done = true;
        av_log_set_level(AV_LOG_ERROR);
    }
}

EVSMovie *evs_movie_open(const char *path, char *message, int messageSize) {
    quiet();
    say(message, messageSize, "");
    if (!path) {
        return nullptr;
    }
    EVSMovie *movie = new EVSMovie();
    int error = avformat_open_input(&movie->format, path, nullptr, nullptr);
    if (error < 0) {
        sayError(message, messageSize, "the file could not be opened", error);
        delete movie;
        return nullptr;
    }
    error = avformat_find_stream_info(movie->format, nullptr);
    if (error < 0) {
        sayError(message, messageSize, "the file could not be read", error);
        evs_movie_close(movie);
        return nullptr;
    }
    movie->videoIndex = av_find_best_stream(movie->format, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    movie->audioIndex = av_find_best_stream(movie->format, AVMEDIA_TYPE_AUDIO, -1, movie->videoIndex, nullptr, 0);
    movie->packet = av_packet_alloc();
    movie->frame = av_frame_alloc();
    movie->scaled = av_frame_alloc();
    if (!movie->packet || !movie->frame || !movie->scaled) {
        say(message, messageSize, "out of memory");
        evs_movie_close(movie);
        return nullptr;
    }

    EVSMovieInfo &info = movie->info;
    if (movie->format->duration != AV_NOPTS_VALUE) {
        info.duration = (double)movie->format->duration / AV_TIME_BASE;
    }
    if (movie->format->start_time != AV_NOPTS_VALUE) {
        movie->startTime = (double)movie->format->start_time / AV_TIME_BASE;
    }
    info.rateDenominator = 1;
    if (movie->videoIndex >= 0) {
        AVStream *stream = movie->format->streams[movie->videoIndex];
        const AVCodecParameters *coded = stream->codecpar;
        info.hasVideo = 1;
        info.width = coded->width;
        info.height = coded->height;
        const AVPixFmtDescriptor *layout = av_pix_fmt_desc_get((AVPixelFormat)coded->format);
        info.bitDepth = layout ? layout->comp[0].depth : 8;
        info.fullRange = coded->color_range == AVCOL_RANGE_JPEG || coded->format == AV_PIX_FMT_YUVJ420P
            || coded->format == AV_PIX_FMT_YUVJ422P || coded->format == AV_PIX_FMT_YUVJ444P;
        info.matrix = coded->color_space;
        info.primaries = coded->color_primaries;
        info.transfer = coded->color_trc;
        info.chromaLeft = coded->chroma_location != AVCHROMA_LOC_CENTER;
        AVRational rate = av_guess_frame_rate(movie->format, stream, nullptr);
        if (rate.num > 0 && rate.den > 0) {
            info.rateNumerator = rate.num;
            info.rateDenominator = rate.den;
        }
        if (info.duration <= 0 && stream->duration != AV_NOPTS_VALUE) {
            info.duration = (double)stream->duration * av_q2d(stream->time_base);
        }
        snprintf(info.codec, sizeof(info.codec), "%s", avcodec_get_name(coded->codec_id));
        // How the camera was held.
        const AVPacketSideData *turn = av_packet_side_data_get(coded->coded_side_data, coded->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
        if (turn && turn->size >= 9 * sizeof(int32_t)) {
            double counterClockwise = av_display_rotation_get((const int32_t *)turn->data);
            if (counterClockwise == counterClockwise) {
                int quarters = (int)(-counterClockwise / 90.0 + (counterClockwise < 0 ? 0.5 : -0.5));
                info.quarterTurns = ((quarters % 4) + 4) % 4;
            }
        }
        copyTag(stream->metadata, "make", info.make, sizeof(info.make));
        copyTag(stream->metadata, "model", info.model, sizeof(info.model));
    }
    if (movie->audioIndex >= 0) {
        const AVCodecParameters *coded = movie->format->streams[movie->audioIndex]->codecpar;
        info.hasAudio = 1;
        info.audioRate = coded->sample_rate;
        info.audioChannels = coded->ch_layout.nb_channels;
    }
    copyTag(movie->format->metadata, "make", info.make, sizeof(info.make));
    copyTag(movie->format->metadata, "com.apple.quicktime.make", info.make, sizeof(info.make));
    copyTag(movie->format->metadata, "model", info.model, sizeof(info.model));
    copyTag(movie->format->metadata, "com.apple.quicktime.model", info.model, sizeof(info.model));
    return movie;
}

void evs_movie_close(EVSMovie *movie) {
    if (!movie) {
        return;
    }
    sws_freeContext(movie->scaler);
    swr_free(&movie->resampler);
    avcodec_free_context(&movie->video);
    avcodec_free_context(&movie->audio);
    av_frame_free(&movie->frame);
    av_frame_free(&movie->scaled);
    av_packet_free(&movie->packet);
    avformat_close_input(&movie->format);
    delete movie;
}

void evs_movie_info(EVSMovie *movie, EVSMovieInfo *info) {
    if (movie && info) {
        *info = movie->info;
    }
}

static double frameTime(const EVSMovie *movie, const AVFrame *frame, int index) {
    int64_t stamp = frame->best_effort_timestamp != AV_NOPTS_VALUE ? frame->best_effort_timestamp : frame->pts;
    if (stamp == AV_NOPTS_VALUE) {
        return 0;
    }
    return (double)stamp * av_q2d(movie->format->streams[index]->time_base) - movie->startTime;
}

static bool seekStream(EVSMovie *movie, int index, double time) {
    AVStream *stream = movie->format->streams[index];
    int64_t stamp = (int64_t)((time + movie->startTime) / av_q2d(stream->time_base));
    if (av_seek_frame(movie->format, index, stamp, AVSEEK_FLAG_BACKWARD) < 0) {
        // Some files only go back to their very start.
        if (av_seek_frame(movie->format, -1, 0, AVSEEK_FLAG_BACKWARD) < 0) {
            return false;
        }
    }
    return true;
}

int evs_movie_seek(EVSMovie *movie, double time) {
    if (!movie || movie->videoIndex < 0) {
        return 0;
    }
    if (!seekStream(movie, movie->videoIndex, time < 0 ? 0 : time)) {
        return 0;
    }
    if (movie->video) {
        avcodec_flush_buffers(movie->video);
    }
    movie->skipUntil = time;
    movie->videoEnded = false;
    movie->videoDraining = false;
    return 1;
}

/// Puts the decoded frame into the two planes the app draws from.
static bool store(EVSMovie *movie, const AVFrame *decoded, EVSMovieFrame *out) {
    const AVFrame *frame = decoded;
    AVPixelFormat format = (AVPixelFormat)frame->format;
    const AVPixFmtDescriptor *layout = av_pix_fmt_desc_get(format);
    if (!layout) {
        return false;
    }
    bool direct = format == AV_PIX_FMT_YUV420P || format == AV_PIX_FMT_YUVJ420P || format == AV_PIX_FMT_YUV420P10LE
        || format == AV_PIX_FMT_NV12 || format == AV_PIX_FMT_P010LE;
    if (!direct) {
        // Anything else is first brought to 4:2:0, keeping its values as they are.
        AVPixelFormat wanted = layout->comp[0].depth > 8 ? AV_PIX_FMT_YUV420P10LE : AV_PIX_FMT_YUV420P;
        if (!movie->scaler || movie->scalerFormat != frame->format || movie->scalerWidth != frame->width || movie->scalerHeight != frame->height) {
            sws_freeContext(movie->scaler);
            movie->scaler = sws_getContext(frame->width, frame->height, format, frame->width, frame->height, wanted, SWS_BILINEAR,
                                           nullptr, nullptr, nullptr);
            if (!movie->scaler) {
                return false;
            }
            int full = movie->info.fullRange;
            const int *table = sws_getCoefficients(SWS_CS_ITU709);
            sws_setColorspaceDetails(movie->scaler, table, full, table, full, 0, 1 << 16, 1 << 16);
            movie->scalerFormat = frame->format;
            movie->scalerWidth = frame->width;
            movie->scalerHeight = frame->height;
            av_frame_unref(movie->scaled);
            movie->scaled->format = wanted;
            movie->scaled->width = frame->width;
            movie->scaled->height = frame->height;
            if (av_frame_get_buffer(movie->scaled, 0) < 0) {
                return false;
            }
        }
        sws_scale(movie->scaler, frame->data, frame->linesize, 0, frame->height, movie->scaled->data, movie->scaled->linesize);
        frame = movie->scaled;
        format = (AVPixelFormat)frame->format;
    }

    int width = frame->width, height = frame->height;
    int chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2;
    if (!movie->luma.resize((size_t)width * (size_t)height) || !movie->chroma.resize((size_t)chromaWidth * (size_t)chromaHeight * 2)) {
        return false;
    }
    uint16_t *luma = movie->luma.data(), *chroma = movie->chroma.data();
    int depth = 8;
    switch (format) {
    case AV_PIX_FMT_YUV420P:
    case AV_PIX_FMT_YUVJ420P:
        for (int y = 0; y < height; y++) {
            const uint8_t *from = frame->data[0] + (ptrdiff_t)y * frame->linesize[0];
            uint16_t *to = luma + (size_t)y * (size_t)width;
            for (int x = 0; x < width; x++) {
                to[x] = (uint16_t)(from[x] << 8);
            }
        }
        for (int y = 0; y < chromaHeight; y++) {
            const uint8_t *cb = frame->data[1] + (ptrdiff_t)y * frame->linesize[1];
            const uint8_t *cr = frame->data[2] + (ptrdiff_t)y * frame->linesize[2];
            uint16_t *to = chroma + (size_t)y * (size_t)chromaWidth * 2;
            for (int x = 0; x < chromaWidth; x++) {
                to[x * 2] = (uint16_t)(cb[x] << 8);
                to[x * 2 + 1] = (uint16_t)(cr[x] << 8);
            }
        }
        break;
    case AV_PIX_FMT_YUV420P10LE:
        depth = 10;
        for (int y = 0; y < height; y++) {
            const uint16_t *from = (const uint16_t *)(frame->data[0] + (ptrdiff_t)y * frame->linesize[0]);
            uint16_t *to = luma + (size_t)y * (size_t)width;
            for (int x = 0; x < width; x++) {
                to[x] = (uint16_t)(from[x] << 6);
            }
        }
        for (int y = 0; y < chromaHeight; y++) {
            const uint16_t *cb = (const uint16_t *)(frame->data[1] + (ptrdiff_t)y * frame->linesize[1]);
            const uint16_t *cr = (const uint16_t *)(frame->data[2] + (ptrdiff_t)y * frame->linesize[2]);
            uint16_t *to = chroma + (size_t)y * (size_t)chromaWidth * 2;
            for (int x = 0; x < chromaWidth; x++) {
                to[x * 2] = (uint16_t)(cb[x] << 6);
                to[x * 2 + 1] = (uint16_t)(cr[x] << 6);
            }
        }
        break;
    case AV_PIX_FMT_NV12:
        for (int y = 0; y < height; y++) {
            const uint8_t *from = frame->data[0] + (ptrdiff_t)y * frame->linesize[0];
            uint16_t *to = luma + (size_t)y * (size_t)width;
            for (int x = 0; x < width; x++) {
                to[x] = (uint16_t)(from[x] << 8);
            }
        }
        for (int y = 0; y < chromaHeight; y++) {
            const uint8_t *from = frame->data[1] + (ptrdiff_t)y * frame->linesize[1];
            uint16_t *to = chroma + (size_t)y * (size_t)chromaWidth * 2;
            for (int x = 0; x < chromaWidth * 2; x++) {
                to[x] = (uint16_t)(from[x] << 8);
            }
        }
        break;
    case AV_PIX_FMT_P010LE:
        depth = 10;
        for (int y = 0; y < height; y++) {
            memcpy(luma + (size_t)y * (size_t)width, frame->data[0] + (ptrdiff_t)y * frame->linesize[0], (size_t)width * 2);
        }
        for (int y = 0; y < chromaHeight; y++) {
            memcpy(chroma + (size_t)y * (size_t)chromaWidth * 2, frame->data[1] + (ptrdiff_t)y * frame->linesize[1], (size_t)chromaWidth * 4);
        }
        break;
    default:
        return false;
    }
    out->luma = luma;
    out->chroma = chroma;
    out->width = width;
    out->height = height;
    out->chromaWidth = chromaWidth;
    out->chromaHeight = chromaHeight;
    out->bitDepth = depth;
    return true;
}

int evs_movie_next_frame(EVSMovie *movie, EVSMovieFrame *out) {
    if (!movie || !out || movie->videoIndex < 0) {
        return -1;
    }
    if (!movie->video) {
        int error = 0;
        movie->video = openDecoder(movie->format, movie->videoIndex, true, &error);
        if (!movie->video) {
            return -1;
        }
    }
    if (movie->videoEnded) {
        return 0;
    }
    const EVSMovieInfo &info = movie->info;
    double usual = info.rateNumerator > 0 ? (double)info.rateDenominator / info.rateNumerator : 0;
    for (;;) {
        int got = avcodec_receive_frame(movie->video, movie->frame);
        if (got == 0) {
            double time = frameTime(movie, movie->frame, movie->videoIndex);
            double length = movie->frame->duration > 0
                ? (double)movie->frame->duration * av_q2d(movie->format->streams[movie->videoIndex]->time_base) : usual;
            // After a seek the decoder starts at a frame that stands by itself: those
            // up to the one asked for are passed over.
            if (movie->skipUntil >= 0 && time + length <= movie->skipUntil + 1e-6) {
                av_frame_unref(movie->frame);
                continue;
            }
            movie->skipUntil = -1;
            bool stored = store(movie, movie->frame, out);
            out->time = time;
            out->duration = length;
            av_frame_unref(movie->frame);
            return stored ? 1 : -1;
        }
        if (got == AVERROR_EOF) {
            movie->videoEnded = true;
            return 0;
        }
        if (got != AVERROR(EAGAIN)) {
            return -1;
        }
        // The decoder wants more of the file.
        if (movie->videoDraining) {
            movie->videoEnded = true;
            return 0;
        }
        for (;;) {
            int read = av_read_frame(movie->format, movie->packet);
            if (read < 0) {
                avcodec_send_packet(movie->video, nullptr);
                movie->videoDraining = true;
                break;
            }
            if (movie->packet->stream_index == movie->videoIndex) {
                int sent = avcodec_send_packet(movie->video, movie->packet);
                av_packet_unref(movie->packet);
                if (sent < 0 && sent != AVERROR(EAGAIN) && sent != AVERROR_INVALIDDATA) {
                    return -1;
                }
                break;
            }
            av_packet_unref(movie->packet);
        }
    }
}

// MARK: Sound

int evs_movie_seek_audio(EVSMovie *movie, double time) {
    if (!movie || movie->audioIndex < 0) {
        return 0;
    }
    if (!seekStream(movie, movie->audioIndex, time < 0 ? 0 : time)) {
        return 0;
    }
    if (movie->audio) {
        avcodec_flush_buffers(movie->audio);
    }
    // What the resampler still holds belongs to where the movie was.
    swr_free(&movie->resampler);
    movie->pending.clear();
    movie->pendingAt = 0;
    movie->pendingTimed = false;
    movie->audioSkipUntil = time;
    movie->audioEnded = false;
    movie->audioDraining = false;
    return 1;
}

/// Decodes a stretch of sound into `pending`: 1 with more (possibly nothing of it kept),
/// 0 at the end, -1 when it cannot be read.
static int moreSound(EVSMovie *movie) {
    int rate = movie->outRate, channels = movie->outChannels;
    for (;;) {
        int got = avcodec_receive_frame(movie->audio, movie->frame);
        if (got == 0) {
            AVFrame *frame = movie->frame;
            double time = frameTime(movie, frame, movie->audioIndex);
            if (!movie->resampler) {
                AVChannelLayout out = {}, in = {};
                av_channel_layout_default(&out, channels);
                if (frame->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) {
                    av_channel_layout_default(&in, frame->ch_layout.nb_channels);
                } else {
                    av_channel_layout_copy(&in, &frame->ch_layout);
                }
                int made = swr_alloc_set_opts2(&movie->resampler, &out, AV_SAMPLE_FMT_FLT, rate, &in, (AVSampleFormat)frame->format,
                                               frame->sample_rate, 0, nullptr);
                av_channel_layout_uninit(&in);
                av_channel_layout_uninit(&out);
                if (made < 0 || swr_init(movie->resampler) < 0) {
                    swr_free(&movie->resampler);
                    av_frame_unref(frame);
                    return -1;
                }
            }
            int room = swr_get_out_samples(movie->resampler, frame->nb_samples);
            if (room < 0) {
                av_frame_unref(frame);
                return -1;
            }
            size_t at = movie->pending.size();
            if (!movie->pending.resize(at + (size_t)room * (size_t)channels)) {
                av_frame_unref(frame);
                return -1;
            }
            uint8_t *to[1] = { (uint8_t *)(movie->pending.data() + at) };
            int made = swr_convert(movie->resampler, to, room, (const uint8_t **)frame->extended_data, frame->nb_samples);
            av_frame_unref(frame);
            if (made < 0) {
                movie->pending.resize(at);
                return -1;
            }
            movie->pending.resize(at + (size_t)made * (size_t)channels);
            if (!movie->pendingTimed) {
                // The first sound after a seek: what lies before the moment asked for goes.
                double start = time;
                if (movie->audioSkipUntil > time) {
                    size_t drop = (size_t)((movie->audioSkipUntil - time) * rate + 0.5);
                    if (drop >= (size_t)made) {
                        movie->pending.resize(at);
                        return 1;
                    }
                    movie->pendingAt = at + drop * (size_t)channels;
                    start = time + (double)drop / rate;
                }
                movie->audioSkipUntil = -1;
                movie->pendingTime = start;
                movie->pendingTimed = true;
            }
            return 1;
        }
        if (got == AVERROR_EOF) {
            return 0;
        }
        if (got != AVERROR(EAGAIN)) {
            return -1;
        }
        if (movie->audioDraining) {
            return 0;
        }
        for (;;) {
            int read = av_read_frame(movie->format, movie->packet);
            if (read < 0) {
                avcodec_send_packet(movie->audio, nullptr);
                movie->audioDraining = true;
                break;
            }
            if (movie->packet->stream_index == movie->audioIndex) {
                int sent = avcodec_send_packet(movie->audio, movie->packet);
                av_packet_unref(movie->packet);
                if (sent < 0 && sent != AVERROR(EAGAIN) && sent != AVERROR_INVALIDDATA) {
                    return -1;
                }
                break;
            }
            av_packet_unref(movie->packet);
        }
    }
}

int evs_movie_read_audio(EVSMovie *movie, float *samples, int frames, int rate, int channels, double *time) {
    if (!movie || !samples || frames < 1 || rate < 1 || channels < 1 || movie->audioIndex < 0) {
        return -1;
    }
    if (!movie->audio) {
        int error = 0;
        movie->audio = openDecoder(movie->format, movie->audioIndex, false, &error);
        if (!movie->audio) {
            return -1;
        }
    }
    if (rate != movie->outRate || channels != movie->outChannels) {
        swr_free(&movie->resampler);
        movie->pending.clear();
        movie->pendingAt = 0;
        movie->outRate = rate;
        movie->outChannels = channels;
    }
    int written = 0;
    while (written < frames) {
        size_t have = (movie->pending.size() - movie->pendingAt) / (size_t)channels;
        if (have == 0) {
            movie->pending.clear();
            movie->pendingAt = 0;
            if (movie->audioEnded) {
                break;
            }
            int more = moreSound(movie);
            if (more < 0) {
                return written > 0 ? written : -1;
            }
            if (more == 0) {
                movie->audioEnded = true;
            }
            continue;
        }
        if (written == 0 && time) {
            *time = movie->pendingTime;
        }
        size_t take = lesser(have, (size_t)(frames - written));
        memcpy(samples + (size_t)written * (size_t)channels, movie->pending.data() + movie->pendingAt, take * (size_t)channels * sizeof(float));
        movie->pendingAt += take * (size_t)channels;
        movie->pendingTime += (double)take / rate;
        written += (int)take;
    }
    return written;
}

// MARK: Writing

struct EVSMovieWriter {
    AVFormatContext *format = nullptr;
    AVStream *videoStream = nullptr, *audioStream = nullptr;
    AVCodecContext *video = nullptr, *audio = nullptr;
    AVFrame *videoFrame = nullptr, *audioFrame = nullptr;
    AVPacket *packet = nullptr;
    SwsContext *scaler = nullptr;
    char encoder[64] = {};
    Row<float> sound;
    int64_t videoFrames = 0, audioSamples = 0;
    int channels = 0;
    bool headerWritten = false;
    int failed = 0;
};

static const char *const *encodersFor(int codec) {
    // FFmpeg as the app is given out has no H.264 or HEVC encoder of its own (those it
    // could have are under the GPL): it hands the frames to an encoder of the PC's.
    // H.264 is written by Windows itself, which every PC can do, and failing that by the
    // graphics card. Windows' own encoders take eight bits a sample only, so HEVC with
    // ten is written by the graphics card's encoder (NVIDIA, AMD or Intel), where there
    // is one. The last names are for builds of FFmpeg that have them.
    static const char *const h264[] = { "h264_mf", "h264_nvenc", "h264_amf", "h264_qsv", "libx264", "libopenh264", nullptr };
    static const char *const hevc[] = { "hevc_nvenc", "hevc_amf", "hevc_qsv", "libx265", nullptr };
    static const char *const prores[] = { "prores_ks", nullptr };
    switch (codec) {
    case EVSCodecH264: return h264;
    case EVSCodecHEVC10: return hevc;
    default: return prores;
    }
}

static bool endsWith(const char *text, const char *ending) {
    size_t length = strlen(text), tail = strlen(ending);
    return length >= tail && !strcmp(text + length - tail, ending);
}

static bool isOfTheGraphicsCard(const char *encoder) {
    return endsWith(encoder, "_nvenc") || endsWith(encoder, "_amf") || endsWith(encoder, "_qsv");
}

static AVPixelFormat inputOf(const char *encoder, int codec) {
    if (endsWith(encoder, "_mf")) {
        return AV_PIX_FMT_NV12;
    }
    if (isOfTheGraphicsCard(encoder)) {
        return codec == EVSCodecHEVC10 ? AV_PIX_FMT_P010LE : AV_PIX_FMT_NV12;
    }
    if (!strcmp(encoder, "libx265")) {
        return AV_PIX_FMT_YUV420P10LE;
    }
    if (!strcmp(encoder, "prores_ks")) {
        return AV_PIX_FMT_YUV422P10LE;
    }
    return AV_PIX_FMT_YUV420P;
}

static AVCodecContext *openEncoder(int codec, int width, int height, AVRational rate, int64_t bitRate, bool globalHeader, char *name, size_t nameSize) {
    for (const char *const *candidate = encodersFor(codec); *candidate; candidate++) {
        const AVCodec *encoder = avcodec_find_encoder_by_name(*candidate);
        if (!encoder) {
            continue;
        }
        AVCodecContext *context = avcodec_alloc_context3(encoder);
        if (!context) {
            continue;
        }
        context->width = width;
        context->height = height;
        context->time_base = av_inv_q(rate);
        context->framerate = rate;
        context->pix_fmt = inputOf(*candidate, codec);
        context->color_range = AVCOL_RANGE_MPEG;
        context->colorspace = AVCOL_SPC_BT709;
        context->color_primaries = AVCOL_PRI_BT709;
        context->color_trc = AVCOL_TRC_BT709;
        if (codec != EVSCodecProRes422HQ) {
            context->bit_rate = bitRate;
            // A frame that stands by itself about every second, for scrubbing.
            context->gop_size = (int)(av_q2d(rate) + 0.5);
        }
        if (globalHeader) {
            context->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        }
        AVDictionary *options = nullptr;
        if (!strcmp(*candidate, "prores_ks")) {
            av_dict_set(&options, "profile", "3", 0);
            av_dict_set(&options, "vendor", "apl0", 0);
        } else if (endsWith(*candidate, "_mf")) {
            // The number of bits is what the whole file should come to, not a limit
            // that every second has to keep.
            av_dict_set(&options, "rate_control", "u_vbr", 0);
            context->max_b_frames = 0;
        }
        int opened = avcodec_open2(context, encoder, &options);
        av_dict_free(&options);
        if (opened == 0) {
            if (name) {
                snprintf(name, nameSize, "%s", *candidate);
            }
            return context;
        }
        avcodec_free_context(&context);
    }
    return nullptr;
}

int evs_writer_available(int codec, int width, int height) {
    quiet();
    // An encoder that is not there says so at length; the answer is all that is wanted.
    int level = av_log_get_level();
    av_log_set_level(AV_LOG_QUIET);
    AVCodecContext *context = openEncoder(codec, width & ~1, height & ~1, AVRational{ 30, 1 }, 8000000, true, nullptr, 0);
    av_log_set_level(level);
    if (!context) {
        return 0;
    }
    avcodec_free_context(&context);
    return 1;
}

static void freeWriter(EVSMovieWriter *writer) {
    if (!writer) {
        return;
    }
    sws_freeContext(writer->scaler);
    avcodec_free_context(&writer->video);
    avcodec_free_context(&writer->audio);
    av_frame_free(&writer->videoFrame);
    av_frame_free(&writer->audioFrame);
    av_packet_free(&writer->packet);
    if (writer->format) {
        if (writer->format->pb) {
            avio_closep(&writer->format->pb);
        }
        avformat_free_context(writer->format);
    }
    delete writer;
}

EVSMovieWriter *evs_writer_open(const char *path, const EVSMovieWriterSettings *settings, char *message, int messageSize) {
    say(message, messageSize, "");
    if (!path || !settings || settings->width < 2 || settings->height < 2 || (settings->width & 1) || (settings->height & 1)
        || settings->rateNumerator < 1 || settings->rateDenominator < 1) {
        say(message, messageSize, "a movie needs an even width and height and a frame rate");
        return nullptr;
    }
    EVSMovieWriter *writer = new EVSMovieWriter();
    int error = avformat_alloc_output_context2(&writer->format, nullptr, nullptr, path);
    if (error < 0 || !writer->format) {
        sayError(message, messageSize, "this kind of file cannot be written", error);
        freeWriter(writer);
        return nullptr;
    }
    bool globalHeader = (writer->format->oformat->flags & AVFMT_GLOBALHEADER) != 0;
    AVRational rate = { settings->rateNumerator, settings->rateDenominator };
    writer->video = openEncoder(settings->codec, settings->width, settings->height, rate, settings->bitRate, globalHeader, writer->encoder, sizeof(writer->encoder));
    if (!writer->video) {
        say(message, messageSize, "this PC has no encoder for that kind of video");
        freeWriter(writer);
        return nullptr;
    }
    writer->videoStream = avformat_new_stream(writer->format, nullptr);
    writer->packet = av_packet_alloc();
    writer->videoFrame = av_frame_alloc();
    if (!writer->videoStream || !writer->packet || !writer->videoFrame) {
        say(message, messageSize, "out of memory");
        freeWriter(writer);
        return nullptr;
    }
    avcodec_parameters_from_context(writer->videoStream->codecpar, writer->video);
    writer->videoStream->time_base = writer->video->time_base;
    writer->videoStream->avg_frame_rate = rate;
    if (settings->codec == EVSCodecHEVC10) {
        // The name Apple's players know HEVC by.
        writer->videoStream->codecpar->codec_tag = MKTAG('h', 'v', 'c', '1');
    }
    writer->videoFrame->format = writer->video->pix_fmt;
    writer->videoFrame->width = settings->width;
    writer->videoFrame->height = settings->height;
    writer->videoFrame->color_range = AVCOL_RANGE_MPEG;
    writer->videoFrame->colorspace = AVCOL_SPC_BT709;
    writer->videoFrame->color_primaries = AVCOL_PRI_BT709;
    writer->videoFrame->color_trc = AVCOL_TRC_BT709;
    if (av_frame_get_buffer(writer->videoFrame, 0) < 0) {
        say(message, messageSize, "out of memory");
        freeWriter(writer);
        return nullptr;
    }
    writer->scaler = sws_getContext(settings->width, settings->height, AV_PIX_FMT_RGBA64LE, settings->width, settings->height,
                                    writer->video->pix_fmt, SWS_BICUBIC | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INP, nullptr, nullptr, nullptr);
    if (!writer->scaler) {
        say(message, messageSize, "the picture cannot be brought into the encoder's form");
        freeWriter(writer);
        return nullptr;
    }
    const int *table = sws_getCoefficients(SWS_CS_ITU709);
    sws_setColorspaceDetails(writer->scaler, table, 1, table, 0, 0, 1 << 16, 1 << 16);

    if (settings->audioRate > 0 && settings->audioChannels > 0) {
        const AVCodec *encoder = avcodec_find_encoder(AV_CODEC_ID_AAC);
        writer->audio = encoder ? avcodec_alloc_context3(encoder) : nullptr;
        if (!writer->audio) {
            say(message, messageSize, "no encoder for the sound");
            freeWriter(writer);
            return nullptr;
        }
        writer->channels = settings->audioChannels;
        writer->audio->sample_fmt = AV_SAMPLE_FMT_FLTP;
        writer->audio->sample_rate = settings->audioRate;
        av_channel_layout_default(&writer->audio->ch_layout, settings->audioChannels);
        writer->audio->bit_rate = 96000 * (int64_t)settings->audioChannels;
        writer->audio->time_base = AVRational{ 1, settings->audioRate };
        if (globalHeader) {
            writer->audio->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        }
        error = avcodec_open2(writer->audio, encoder, nullptr);
        writer->audioStream = error == 0 ? avformat_new_stream(writer->format, nullptr) : nullptr;
        writer->audioFrame = av_frame_alloc();
        if (!writer->audioStream || !writer->audioFrame) {
            sayError(message, messageSize, "the sound cannot be written", error);
            freeWriter(writer);
            return nullptr;
        }
        avcodec_parameters_from_context(writer->audioStream->codecpar, writer->audio);
        writer->audioStream->time_base = writer->audio->time_base;
    }

    error = avio_open(&writer->format->pb, path, AVIO_FLAG_WRITE);
    if (error < 0) {
        sayError(message, messageSize, "the file could not be made", error);
        freeWriter(writer);
        return nullptr;
    }
    AVDictionary *options = nullptr;
    if (!strcmp(writer->format->oformat->name, "mp4") || !strcmp(writer->format->oformat->name, "mov")) {
        // What a player needs first goes to the front of the file.
        av_dict_set(&options, "movflags", "faststart", 0);
    }
    error = avformat_write_header(writer->format, &options);
    av_dict_free(&options);
    if (error < 0) {
        sayError(message, messageSize, "the file could not be started", error);
        freeWriter(writer);
        return nullptr;
    }
    writer->headerWritten = true;
    return writer;
}

void evs_writer_describe(EVSMovieWriter *writer, char *text, int size) {
    if (writer && text && size > 0) {
        snprintf(text, (size_t)size, "%s", writer->encoder);
    }
}

/// Hands a frame (or the end, with NULL) to an encoder and writes what comes out.
static int encode(EVSMovieWriter *writer, AVCodecContext *context, AVStream *stream, AVFrame *frame) {
    int sent = avcodec_send_frame(context, frame);
    if (sent < 0 && sent != AVERROR_EOF) {
        return sent;
    }
    for (;;) {
        int got = avcodec_receive_packet(context, writer->packet);
        if (got == AVERROR(EAGAIN) || got == AVERROR_EOF) {
            return 0;
        }
        if (got < 0) {
            return got;
        }
        av_packet_rescale_ts(writer->packet, context->time_base, stream->time_base);
        writer->packet->stream_index = stream->index;
        int written = av_interleaved_write_frame(writer->format, writer->packet);
        av_packet_unref(writer->packet);
        if (written < 0) {
            return written;
        }
    }
}

int evs_writer_video(EVSMovieWriter *writer, const uint16_t *pixels, int stride) {
    if (!writer || !pixels || writer->failed) {
        return 0;
    }
    if (av_frame_make_writable(writer->videoFrame) < 0) {
        writer->failed = AVERROR(ENOMEM);
        return 0;
    }
    const uint8_t *from[4] = { (const uint8_t *)pixels, nullptr, nullptr, nullptr };
    int strides[4] = { stride, 0, 0, 0 };
    sws_scale(writer->scaler, from, strides, 0, writer->videoFrame->height, writer->videoFrame->data, writer->videoFrame->linesize);
    writer->videoFrame->pts = writer->videoFrames++;
    int error = encode(writer, writer->video, writer->videoStream, writer->videoFrame);
    if (error < 0) {
        writer->failed = error;
        return 0;
    }
    return 1;
}

int evs_writer_bit_depth(EVSMovieWriter *writer) {
    if (!writer) {
        return 0;
    }
    const AVPixFmtDescriptor *form = av_pix_fmt_desc_get(writer->video->pix_fmt);
    return form ? form->comp[0].depth : 8;
}

int evs_writer_planes(EVSMovieWriter *writer, const uint16_t *luma, int lumaStride, const uint16_t *chroma, int chromaStride) {
    if (!writer || !luma || !chroma || writer->failed) {
        return 0;
    }
    AVFrame *frame = writer->videoFrame;
    if (av_frame_make_writable(frame) < 0) {
        writer->failed = AVERROR(ENOMEM);
        return 0;
    }
    const int width = frame->width, height = frame->height;
    const int chromaWidth = width / 2, chromaHeight = height / 2;
    const AVPixelFormat format = (AVPixelFormat)frame->format;
    const bool ten = format == AV_PIX_FMT_P010LE || format == AV_PIX_FMT_YUV420P10LE || format == AV_PIX_FMT_YUV422P10LE;
    // The samples have the value in their top bits: here it comes down to the bits the
    // encoder takes, rounded.
    const int shift = ten ? 6 : 8, half = ten ? 32 : 128, top = ten ? 1023 : 255;
    // P010 keeps its ten bits at the top of sixteen.
    const int lift = format == AV_PIX_FMT_P010LE ? 6 : 0;
    auto code = [=](int value) {
        int coded = (value + half) >> shift;
        return coded > top ? top : coded;
    };
    auto lumaRow = [=](int y) { return (const uint16_t *)((const uint8_t *)luma + (ptrdiff_t)y * lumaStride); };
    auto chromaRow = [=](int y) {
        return (const uint16_t *)((const uint8_t *)chroma + (ptrdiff_t)atMost(atLeast(y, 0), chromaHeight - 1) * chromaStride);
    };

    for (int y = 0; y < height; y++) {
        const uint16_t *from = lumaRow(y);
        if (ten) {
            uint16_t *to = (uint16_t *)(frame->data[0] + (ptrdiff_t)y * frame->linesize[0]);
            for (int x = 0; x < width; x++) {
                to[x] = (uint16_t)(code(from[x]) << lift);
            }
        } else {
            uint8_t *to = frame->data[0] + (ptrdiff_t)y * frame->linesize[0];
            for (int x = 0; x < width; x++) {
                to[x] = (uint8_t)code(from[x]);
            }
        }
    }
    switch (format) {
    case AV_PIX_FMT_NV12:
        for (int y = 0; y < chromaHeight; y++) {
            const uint16_t *from = chromaRow(y);
            uint8_t *to = frame->data[1] + (ptrdiff_t)y * frame->linesize[1];
            for (int x = 0; x < chromaWidth * 2; x++) {
                to[x] = (uint8_t)code(from[x]);
            }
        }
        break;
    case AV_PIX_FMT_P010LE:
        for (int y = 0; y < chromaHeight; y++) {
            const uint16_t *from = chromaRow(y);
            uint16_t *to = (uint16_t *)(frame->data[1] + (ptrdiff_t)y * frame->linesize[1]);
            for (int x = 0; x < chromaWidth * 2; x++) {
                to[x] = (uint16_t)(code(from[x]) << 6);
            }
        }
        break;
    case AV_PIX_FMT_YUV420P:
        for (int y = 0; y < chromaHeight; y++) {
            const uint16_t *from = chromaRow(y);
            uint8_t *cb = frame->data[1] + (ptrdiff_t)y * frame->linesize[1];
            uint8_t *cr = frame->data[2] + (ptrdiff_t)y * frame->linesize[2];
            for (int x = 0; x < chromaWidth; x++) {
                cb[x] = (uint8_t)code(from[2 * x]);
                cr[x] = (uint8_t)code(from[2 * x + 1]);
            }
        }
        break;
    case AV_PIX_FMT_YUV420P10LE:
        for (int y = 0; y < chromaHeight; y++) {
            const uint16_t *from = chromaRow(y);
            uint16_t *cb = (uint16_t *)(frame->data[1] + (ptrdiff_t)y * frame->linesize[1]);
            uint16_t *cr = (uint16_t *)(frame->data[2] + (ptrdiff_t)y * frame->linesize[2]);
            for (int x = 0; x < chromaWidth; x++) {
                cb[x] = (uint16_t)code(from[2 * x]);
                cr[x] = (uint16_t)code(from[2 * x + 1]);
            }
        }
        break;
    case AV_PIX_FMT_YUV422P10LE:
        // A row of chroma for every row of the picture. The rows that came in lie
        // between two rows of the picture each, so each row here is three parts the
        // nearer of them and one part the next.
        for (int y = 0; y < height; y++) {
            const uint16_t *near = chromaRow(y / 2);
            const uint16_t *next = chromaRow(y % 2 == 0 ? y / 2 - 1 : y / 2 + 1);
            uint16_t *cb = (uint16_t *)(frame->data[1] + (ptrdiff_t)y * frame->linesize[1]);
            uint16_t *cr = (uint16_t *)(frame->data[2] + (ptrdiff_t)y * frame->linesize[2]);
            for (int x = 0; x < chromaWidth; x++) {
                cb[x] = (uint16_t)code((3 * near[2 * x] + next[2 * x] + 2) >> 2);
                cr[x] = (uint16_t)code((3 * near[2 * x + 1] + next[2 * x + 1] + 2) >> 2);
            }
        }
        break;
    default:
        writer->failed = AVERROR(EINVAL);
        return 0;
    }
    frame->pts = writer->videoFrames++;
    int error = encode(writer, writer->video, writer->videoStream, frame);
    if (error < 0) {
        writer->failed = error;
        return 0;
    }
    return 1;
}

/// Sends the sound that has been collected, a frame of the encoder's size at a time;
/// with `all`, what is left over too.
static int sendSound(EVSMovieWriter *writer, bool all) {
    int size = writer->audio->frame_size > 0 ? writer->audio->frame_size : 1024;
    size_t channels = (size_t)writer->channels;
    size_t at = 0;
    for (;;) {
        size_t have = (writer->sound.size() - at) / channels;
        if (have == 0 || (have < (size_t)size && !all)) {
            break;
        }
        int count = (int)lesser(have, (size_t)size);
        AVFrame *frame = writer->audioFrame;
        av_frame_unref(frame);
        frame->format = AV_SAMPLE_FMT_FLTP;
        frame->sample_rate = writer->audio->sample_rate;
        frame->nb_samples = count;
        av_channel_layout_copy(&frame->ch_layout, &writer->audio->ch_layout);
        if (av_frame_get_buffer(frame, 0) < 0) {
            return AVERROR(ENOMEM);
        }
        for (size_t channel = 0; channel < channels; channel++) {
            float *to = (float *)frame->extended_data[channel];
            const float *source = writer->sound.data() + at + channel;
            for (int i = 0; i < count; i++) {
                to[i] = source[(size_t)i * channels];
            }
        }
        frame->pts = writer->audioSamples;
        writer->audioSamples += count;
        at += (size_t)count * channels;
        int error = encode(writer, writer->audio, writer->audioStream, frame);
        if (error < 0) {
            return error;
        }
    }
    writer->sound.dropFirst(at);
    return 0;
}

int evs_writer_audio(EVSMovieWriter *writer, const float *samples, int frames) {
    if (!writer || !writer->audio || !samples || frames < 1 || writer->failed) {
        return 0;
    }
    if (!writer->sound.append(samples, (size_t)frames * (size_t)writer->channels)) {
        writer->failed = AVERROR(ENOMEM);
        return 0;
    }
    int error = sendSound(writer, false);
    if (error < 0) {
        writer->failed = error;
        return 0;
    }
    return 1;
}

int evs_writer_close(EVSMovieWriter *writer, char *message, int messageSize) {
    say(message, messageSize, "");
    if (!writer) {
        return 0;
    }
    int error = writer->failed;
    if (error == 0) {
        error = encode(writer, writer->video, writer->videoStream, nullptr);
    }
    if (error == 0 && writer->audio) {
        error = sendSound(writer, true);
        if (error == 0) {
            error = encode(writer, writer->audio, writer->audioStream, nullptr);
        }
    }
    if (writer->headerWritten) {
        int trailer = av_write_trailer(writer->format);
        if (error == 0) {
            error = trailer;
        }
    }
    if (error < 0) {
        sayError(message, messageSize, "the movie could not be written", error);
    }
    freeWriter(writer);
    return error >= 0 ? 1 : 0;
}

#else

// MARK: Without FFmpeg

static const char kMissing[] = "video is not part of this build";

int evs_media_available(void) {
    return 0;
}
void evs_media_describe(char *text, int size) {
    say(text, size, "no FFmpeg");
}
EVSMovie *evs_movie_open(const char *, char *message, int messageSize) {
    say(message, messageSize, kMissing);
    return nullptr;
}
void evs_movie_close(EVSMovie *) {}
void evs_movie_info(EVSMovie *, EVSMovieInfo *info) {
    if (info) {
        memset(info, 0, sizeof(*info));
    }
}
int evs_movie_seek(EVSMovie *, double) { return 0; }
int evs_movie_next_frame(EVSMovie *, EVSMovieFrame *) { return -1; }
int evs_movie_seek_audio(EVSMovie *, double) { return 0; }
int evs_movie_read_audio(EVSMovie *, float *, int, int, int, double *) { return -1; }
int evs_writer_available(int, int, int) { return 0; }
EVSMovieWriter *evs_writer_open(const char *, const EVSMovieWriterSettings *, char *message, int messageSize) {
    say(message, messageSize, kMissing);
    return nullptr;
}
void evs_writer_describe(EVSMovieWriter *, char *text, int size) {
    say(text, size, "");
}
int evs_writer_video(EVSMovieWriter *, const uint16_t *, int) { return 0; }
int evs_writer_bit_depth(EVSMovieWriter *) { return 0; }
int evs_writer_planes(EVSMovieWriter *, const uint16_t *, int, const uint16_t *, int) { return 0; }
int evs_writer_audio(EVSMovieWriter *, const float *, int) { return 0; }
int evs_writer_close(EVSMovieWriter *, char *message, int messageSize) {
    say(message, messageSize, kMissing);
    return 0;
}

#endif
