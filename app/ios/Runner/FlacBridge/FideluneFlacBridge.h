#ifndef FIDELUNE_FLAC_BRIDGE_H
#define FIDELUNE_FLAC_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  uint32_t sample_rate;
  uint32_t bit_depth;
  uint32_t channels;
  uint64_t total_samples;
  uint8_t md5sum[16];
  bool has_picture;
  uint32_t picture_bytes;
  char title[256];
  char artist[256];
  char album[256];
  char track_number[32];
} FideluneFlacInfo;

typedef struct {
  const char *output_path;
  uint64_t start_frame;
  uint64_t end_frame;
  const char *title;
  const char *album;
  const char *artist;
  uint32_t track_number;
} FideluneFlacSplitSpec;

typedef bool (*FidelunePcmBytesCallback)(
    const uint8_t *pcm_bytes,
    size_t byte_count,
    uint64_t frame_count,
    void *context);

int fidelune_flac_probe(
    const char *path,
    FideluneFlacInfo *out_info,
    char *err_buf,
    size_t err_cap);

int fidelune_flac_extract_picture(
    const char *path,
    uint8_t **out_data,
    size_t *out_size,
    char *err_buf,
    size_t err_cap);

void fidelune_flac_free(void *ptr);

int fidelune_flac_decode_pcm_stream(
    const char *path,
    uint64_t start_frame,
    uint64_t end_frame,
    FidelunePcmBytesCallback callback,
    void *context,
    FideluneFlacInfo *out_info,
    uint64_t *out_decoded_frames,
    char *err_buf,
    size_t err_cap);

int fidelune_flac_split_tracks(
    const char *input_path,
    const FideluneFlacSplitSpec *specs,
    size_t spec_count,
    uint64_t *out_input_total_frames,
    char *err_buf,
    size_t err_cap);

int fidelune_flac_merge_tracks(
    const char *const *input_paths,
    size_t input_count,
    const char *output_path,
    uint32_t expected_sample_rate,
    uint32_t expected_bit_depth,
    uint32_t expected_channels,
    const char *album_title,
    const char *album_artist,
    uint64_t *out_track_frames,
    uint64_t *out_total_frames,
    char *err_buf,
    size_t err_cap);

int fidelune_flac_encode_pcm_bytes(
    const char *output_path,
    const uint8_t *pcm_bytes,
    size_t pcm_byte_count,
    uint32_t sample_rate,
    uint32_t bit_depth,
    uint32_t channels,
    const char *title,
    const char *album,
    const char *artist,
    const uint8_t *picture_bytes,
    size_t picture_size,
    const char *picture_mime,
    char *err_buf,
    size_t err_cap);

#ifdef __cplusplus
}
#endif

#endif /* FIDELUNE_FLAC_BRIDGE_H */
