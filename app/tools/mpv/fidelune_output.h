#ifndef FIDELUNE_OUTPUT_H
#define FIDELUNE_OUTPUT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    FIDELUNE_MUTE = 0,
    FIDELUNE_FADE_IN = 1,
    FIDELUNE_FADE_OUT = 2,
    FIDELUNE_UNITY = 3,
};

enum {
    FIDELUNE_SAMPLE_S16,
    FIDELUNE_SAMPLE_S32,
    FIDELUNE_SAMPLE_FLOAT,
    FIDELUNE_SAMPLE_DOUBLE,
};

/* Base track info struct — ABI frozen for fidelune_probe_track compatibility. */
typedef struct {
    int rate;
    int channels;
    int bits;
    int floating;
    int dsd;
    uint64_t layout;
    double duration;
    char codec[64];
} FideluneTrackInfo;

/* Extended track info struct with exact PCM frame count, bitrate, and lossless flag. */
typedef struct {
    FideluneTrackInfo base;
    int64_t total_pcm_frames;
    int32_t bitrate_kbps;
    int32_t is_lossless;
} FideluneTrackInfoEx;

uint32_t fidelune_output_request(int mode);
int fidelune_output_acknowledged(uint32_t request);
uint32_t fidelune_output_rendered_blocks(void);
uint32_t fidelune_output_route_epoch(void);
void fidelune_output_invalidate_route(void);
void fidelune_output_allow_route(uint32_t epoch);
void fidelune_output_allow_gapless(int allow);
unsigned fidelune_output_unexpected_silence_count(void);
int fidelune_output_carrier_rejected(void);
void fidelune_output_reset_carrier(void);
int fidelune_probe_track(const char *path, FideluneTrackInfo *info);
int fidelune_probe_track_ex(const char *path, FideluneTrackInfoEx *info);
int fidelune_compute_audio_digest_v1(const char *path, char out_hex[65], int64_t *out_frames);
const char *fidelune_ffmpeg_license(void);

#ifdef FIDELUNE_RENDER
#include <stdbool.h>

struct fidelune_envelope {
    uint32_t request;
    unsigned position;
    int gain;
    int from;
    int to;
    unsigned carrier_run;
    unsigned carrier_marker;
};

bool fidelune_output_is_blocked(void);
bool fidelune_output_is_gapless(void);
bool fidelune_output_is_transitioning(void);
void fidelune_output_note_unexpected_silence(void);
void fidelune_output_apply(struct fidelune_envelope *env, void **planes,
                           unsigned plane_count, unsigned samples_per_frame,
                           unsigned frames, unsigned valid, unsigned rate,
                           int format, bool final_block);
#endif

#ifdef __cplusplus
}
#endif

#endif
