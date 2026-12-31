// Reading and writing video files, for the Windows app: FFmpeg's libraries behind a
// plain C interface. Built without them (no EVS_FFMPEG), every call says that video is
// not part of this build, and the rest of the app works without it.
#ifndef EVSMEDIA_H
#define EVSMEDIA_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 1 when this build can read and write video.
int evs_media_available(void);
// Which FFmpeg this was built with, as UTF-8, for the app's notes about itself.
void evs_media_describe(char *text, int size);

// MARK: Reading

typedef struct EVSMovie EVSMovie;

typedef struct {
    int32_t hasVideo;
    // As stored in the file, before any turn.
    int32_t width, height;
    // Clockwise quarter turns to show the picture upright.
    int32_t quarterTurns;
    // Seconds; 0 when the file does not say.
    double duration;
    // Frames a second as a fraction; 0/1 when the file does not say.
    int32_t rateNumerator, rateDenominator;
    // Of the luma samples as coded.
    int32_t bitDepth;
    int32_t fullRange;
    // As coded in the file, in the numbering of ITU-T H.273 (2 is "not said").
    int32_t matrix, primaries, transfer;
    // 1 when the chroma samples sit on the left edge of their luma pair (the usual
    // case for video), 0 when they sit in the middle.
    int32_t chromaLeft;
    int32_t hasAudio;
    int32_t audioRate, audioChannels;
    char codec[32];
    char make[64];
    char model[64];
} EVSMovieInfo;

// A frame of video as two planes of 16-bit samples with the value in the top bits:
// luma, and Cb and Cr side by side at half the size each way. The planes belong to the
// movie and are good until its next call.
typedef struct {
    const uint16_t *luma;
    const uint16_t *chroma;
    // In samples: a row of luma has `width` of them, a row of chroma `chromaWidth` pairs.
    int32_t width, height;
    int32_t chromaWidth, chromaHeight;
    // 8 or 10: how many of the top bits hold the value.
    int32_t bitDepth;
    // Seconds from the start of the movie, and how long the frame is shown.
    double time;
    double duration;
} EVSMovieFrame;

// `path` is UTF-8. On failure NULL, with the reason in `message`.
EVSMovie *evs_movie_open(const char *path, char *message, int messageSize);
void evs_movie_close(EVSMovie *movie);
void evs_movie_info(EVSMovie *movie, EVSMovieInfo *info);

// Moves to the frame that is on screen at `time`: the next frame read is that one.
// 1 when it worked.
int evs_movie_seek(EVSMovie *movie, double time);
// The next frame: 1 with a frame, 0 at the end of the movie, -1 when it cannot be read.
int evs_movie_next_frame(EVSMovie *movie, EVSMovieFrame *frame);

// Sound, as 32-bit floats with the channels side by side, at the rate and number of
// channels asked for (the same for every call between two seeks).
int evs_movie_seek_audio(EVSMovie *movie, double time);
// Up to `frames` moments of sound into `samples`. Returns how many, 0 at the end,
// -1 when it cannot be read; `time` is when the first of them plays.
int evs_movie_read_audio(EVSMovie *movie, float *samples, int frames, int rate, int channels, double *time);

// MARK: Writing

typedef struct EVSMovieWriter EVSMovieWriter;

typedef enum {
    EVSCodecH264 = 0,
    EVSCodecHEVC10 = 1,
    EVSCodecProRes422HQ = 2
} EVSCodec;

typedef struct {
    int32_t codec;
    int32_t width, height;
    int32_t rateNumerator, rateDenominator;
    // Bits a second for H.264 and HEVC; ProRes has its own.
    int64_t bitRate;
    // 0 for no sound.
    int32_t audioRate, audioChannels;
} EVSMovieWriterSettings;

// 1 when this PC can write the codec at this size. H.264 is written by Windows' own
// encoder and HEVC with ten bits by the graphics card's, which not every PC has;
// ProRes is written by FFmpeg itself, everywhere.
int evs_writer_available(int codec, int width, int height);
// `path` is UTF-8; its ending (.mov or .mp4) chooses the kind of file.
EVSMovieWriter *evs_writer_open(const char *path, const EVSMovieWriterSettings *settings, char *message, int messageSize);
// The name of the encoder in use, for the app's notes.
void evs_writer_describe(EVSMovieWriter *writer, char *text, int size);
// The next frame: R′G′B′A, 16 bits each, `stride` bytes a row, for display (Rec.709).
// 1 when it worked.
int evs_writer_video(EVSMovieWriter *writer, const uint16_t *pixels, int stride);
// How many bits a sample the encoder takes: 8 or 10.
int evs_writer_bit_depth(EVSMovieWriter *writer);
// The next frame as the reader gives frames: luma, and Cb and Cr side by side at half
// the size each way, as 16-bit samples with the value in the top bits, of as many bits
// as the encoder takes (BT.709, limited range). Strides in bytes. 1 when it worked.
int evs_writer_planes(EVSMovieWriter *writer, const uint16_t *luma, int lumaStride, const uint16_t *chroma, int chromaStride);
// More sound, as for reading. 1 when it worked.
int evs_writer_audio(EVSMovieWriter *writer, const float *samples, int frames);
// Finishes the file. 1 when it is whole; otherwise the reason in `message`.
int evs_writer_close(EVSMovieWriter *writer, char *message, int messageSize);

#ifdef __cplusplus
}
#endif

#endif
