#ifndef FIDELUNE_METADATA_BRIDGE_H
#define FIDELUNE_METADATA_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__) || defined(__clang__)
#define FIDELUNE_META_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#else
#define FIDELUNE_META_EXPORT
#endif

#define FIDELUNE_META_ABI_VERSION 1u

typedef struct {
    int32_t ok;                  /* 1 on success, 0 on failure */
    int32_t error_code;          /* 0 on success, negative on error */
    char *error_message;         /* NULL or heap-allocated UTF-8 diagnostic */

    /* Core tags (heap-allocated UTF-8 strings; NULL if absent) */
    char *title;
    char *artist;
    char *album;
    char *album_artist;
    char *composer;
    char *genre;
    char *release_date;
    char *record_label;
    char *copyright_text;
    char *description;
    char *embedded_lyrics;
    char *raw_tags_json;         /* UTF-8 JSON object: { "KEY": ["v1", ...], ... } */

    /* Parsed numeric fields (0 if absent) */
    int32_t year;
    int32_t disc_number;
    int32_t disc_total;
    int32_t track_number;
    int32_t track_total;

    /* Advisory TagLib audio properties (FFmpeg probe is authoritative) */
    int32_t duration_ms;
    int32_t bitrate_kbps;
    int32_t sample_rate;
    int32_t channels;

    /* Embedded artwork and lyrics presence (artwork raw bytes fetched separately) */
    int32_t has_artwork;         /* 1 if embedded artwork exists, 0 otherwise */
    int32_t has_embedded_lyrics; /* 1 if embedded lyrics exist, 0 otherwise */
    uint64_t artwork_bytes;      /* byte length of selected primary cover */
    char *artwork_mime;          /* heap-allocated MIME string or NULL */
    char artwork_sha256[65];     /* lowercase hex SHA-256 of raw cover bytes, or "" */
} FideluneMetaResult;

/*
 * Read-only metadata probe using TagLib 2.3.2.
 * Returns 0 on success (out_result->ok == 1), negative error code on failure.
 * Caller must release heap fields via fidelune_meta_free_result(out_result).
 */
FIDELUNE_META_EXPORT int32_t fidelune_meta_probe_file(
    const char *path,
    FideluneMetaResult *out_result);

/*
 * Allocator-side cleanup for all heap buffers inside FideluneMetaResult.
 * Safe to call on zeroed or partially populated structs.
 */
FIDELUNE_META_EXPORT void fidelune_meta_free_result(FideluneMetaResult *result);

/*
 * Extracts primary embedded artwork raw bytes from an audio file.
 * Returns:
 *   0  -> artwork extracted; *out_bytes allocated and must be freed with fidelune_meta_free_buffer
 *   1  -> file opened cleanly, no embedded artwork present (*out_bytes == NULL, *out_len == 0)
 *  <0  -> error opening or reading file
 */
FIDELUNE_META_EXPORT int32_t fidelune_meta_extract_artwork(
    const char *path,
    uint8_t **out_bytes,
    size_t *out_len);

/*
 * Allocator-side free for buffers returned by fidelune_meta_extract_artwork.
 */
FIDELUNE_META_EXPORT void fidelune_meta_free_buffer(void *ptr);

/*
 * Thread-safe charset detection using uchardet 0.0.8 (per-call detector instance).
 * Returns:
 *   0  -> non-empty charset written to out_charset
 *   1  -> charset could not be determined (out_charset set to "")
 *  <0  -> invalid arguments or allocation failure
 */
FIDELUNE_META_EXPORT int32_t fidelune_detect_charset(
    const uint8_t *bytes,
    size_t len,
    char *out_charset,
    size_t out_cap);

/*
 * Linker anchor called from Swift AppDelegate so Release dead-stripping never removes
 * dart:ffi metadata/charset symbols. Returns FIDELUNE_META_ABI_VERSION.
 */
FIDELUNE_META_EXPORT uint32_t fidelune_meta_bridge_anchor(void);

#ifdef __cplusplus
}
#endif

#endif /* FIDELUNE_METADATA_BRIDGE_H */
