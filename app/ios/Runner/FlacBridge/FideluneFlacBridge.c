#include "FideluneFlacBridge.h"

#include <FLAC/metadata.h>
#include <FLAC/stream_decoder.h>
#include <FLAC/stream_encoder.h>

#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void set_err(char *buf, size_t cap, const char *fmt, ...) {
  if (!buf || cap == 0) return;
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, cap, fmt, ap);
  va_end(ap);
}

static bool ascii_ieq_prefix(const char *entry, size_t len, const char *key_eq) {
  size_t klen = strlen(key_eq);
  if (len < klen) return false;
  for (size_t i = 0; i < klen; i++) {
    if (tolower((unsigned char)entry[i]) != tolower((unsigned char)key_eq[i])) {
      return false;
    }
  }
  return true;
}

static void copy_tag_value(char *dst, size_t dst_cap, const char *entry, size_t entry_len, size_t key_len) {
  if (dst_cap == 0 || entry_len <= key_len) return;
  size_t val_len = entry_len - key_len;
  if (val_len >= dst_cap) val_len = dst_cap - 1;
  memcpy(dst, entry + key_len, val_len);
  dst[val_len] = '\0';
}

static size_t bytes_per_sample(uint32_t bit_depth) {
  if (bit_depth <= 8) return 1;
  if (bit_depth <= 16) return 2;
  if (bit_depth <= 24) return 3;
  return 4;
}

static void pack_sample_le(int32_t sample, uint32_t bit_depth, uint8_t *out) {
  uint32_t u = (uint32_t)sample;
  if (bit_depth <= 8) {
    out[0] = (uint8_t)(u & 0xFF);
  } else if (bit_depth <= 16) {
    out[0] = (uint8_t)(u & 0xFF);
    out[1] = (uint8_t)((u >> 8) & 0xFF);
  } else if (bit_depth <= 24) {
    out[0] = (uint8_t)(u & 0xFF);
    out[1] = (uint8_t)((u >> 8) & 0xFF);
    out[2] = (uint8_t)((u >> 16) & 0xFF);
  } else {
    out[0] = (uint8_t)(u & 0xFF);
    out[1] = (uint8_t)((u >> 8) & 0xFF);
    out[2] = (uint8_t)((u >> 16) & 0xFF);
    out[3] = (uint8_t)((u >> 24) & 0xFF);
  }
}

static int32_t unpack_sample_le(const uint8_t *in, uint32_t bit_depth) {
  if (bit_depth <= 8) {
    return (int32_t)(int8_t)in[0];
  } else if (bit_depth <= 16) {
    uint16_t u = (uint16_t)in[0] | ((uint16_t)in[1] << 8);
    return (int32_t)(int16_t)u;
  } else if (bit_depth <= 24) {
    uint32_t u = (uint32_t)in[0] | ((uint32_t)in[1] << 8) | ((uint32_t)in[2] << 16);
    if (u & 0x800000U) {
      u |= 0xFF000000U;
    }
    return (int32_t)u;
  } else {
    uint32_t u = (uint32_t)in[0] | ((uint32_t)in[1] << 8) | ((uint32_t)in[2] << 16) | ((uint32_t)in[3] << 24);
    return (int32_t)u;
  }
}

int fidelune_flac_probe(
    const char *path,
    FideluneFlacInfo *out_info,
    char *err_buf,
    size_t err_cap) {
  if (!path || !out_info) {
    set_err(err_buf, err_cap, "invalid arguments");
    return -1;
  }
  memset(out_info, 0, sizeof(*out_info));

  FLAC__Metadata_Chain *chain = FLAC__metadata_chain_new();
  if (!chain) {
    set_err(err_buf, err_cap, "failed to allocate FLAC metadata chain");
    return -2;
  }
  if (!FLAC__metadata_chain_read(chain, path)) {
    FLAC__Metadata_ChainStatus st = FLAC__metadata_chain_status(chain);
    set_err(err_buf, err_cap, "FLAC metadata read failed: %s", FLAC__Metadata_ChainStatusString[st]);
    FLAC__metadata_chain_delete(chain);
    return -3;
  }

  FLAC__Metadata_Iterator *it = FLAC__metadata_iterator_new();
  if (!it) {
    FLAC__metadata_chain_delete(chain);
    set_err(err_buf, err_cap, "failed to allocate FLAC metadata iterator");
    return -4;
  }
  FLAC__metadata_iterator_init(it, chain);
  bool found_streaminfo = false;
  do {
    FLAC__StreamMetadata *block = FLAC__metadata_iterator_get_block(it);
    if (!block) continue;
    if (block->type == FLAC__METADATA_TYPE_STREAMINFO) {
      found_streaminfo = true;
      out_info->sample_rate = block->data.stream_info.sample_rate;
      out_info->bit_depth = block->data.stream_info.bits_per_sample;
      out_info->channels = block->data.stream_info.channels;
      out_info->total_samples = block->data.stream_info.total_samples;
      memcpy(out_info->md5sum, block->data.stream_info.md5sum, 16);
    } else if (block->type == FLAC__METADATA_TYPE_VORBIS_COMMENT) {
      const FLAC__StreamMetadata_VorbisComment *vc = &block->data.vorbis_comment;
      for (uint32_t i = 0; i < vc->num_comments; i++) {
        const char *entry = (const char *)vc->comments[i].entry;
        size_t len = vc->comments[i].length;
        if (!entry) continue;
        if (ascii_ieq_prefix(entry, len, "TITLE=")) {
          copy_tag_value(out_info->title, sizeof(out_info->title), entry, len, 6);
        } else if (ascii_ieq_prefix(entry, len, "ARTIST=")) {
          copy_tag_value(out_info->artist, sizeof(out_info->artist), entry, len, 7);
        } else if (ascii_ieq_prefix(entry, len, "ALBUM=")) {
          copy_tag_value(out_info->album, sizeof(out_info->album), entry, len, 6);
        } else if (ascii_ieq_prefix(entry, len, "TRACKNUMBER=")) {
          copy_tag_value(out_info->track_number, sizeof(out_info->track_number), entry, len, 12);
        }
      }
    } else if (block->type == FLAC__METADATA_TYPE_PICTURE) {
      if (!out_info->has_picture && block->data.picture.data_length > 0) {
        out_info->has_picture = true;
        out_info->picture_bytes = block->data.picture.data_length;
      }
    }
  } while (FLAC__metadata_iterator_next(it));

  FLAC__metadata_iterator_delete(it);
  FLAC__metadata_chain_delete(chain);

  if (!found_streaminfo || out_info->sample_rate == 0 || out_info->channels == 0) {
    set_err(err_buf, err_cap, "missing or invalid FLAC STREAMINFO");
    return -5;
  }
  return 0;
}

int fidelune_flac_extract_picture(
    const char *path,
    uint8_t **out_data,
    size_t *out_size,
    char *err_buf,
    size_t err_cap) {
  if (!path || !out_data || !out_size) {
    set_err(err_buf, err_cap, "invalid arguments");
    return -1;
  }
  *out_data = NULL;
  *out_size = 0;

  FLAC__Metadata_Chain *chain = FLAC__metadata_chain_new();
  if (!chain) {
    set_err(err_buf, err_cap, "failed to allocate FLAC metadata chain");
    return -2;
  }
  if (!FLAC__metadata_chain_read(chain, path)) {
    FLAC__Metadata_ChainStatus st = FLAC__metadata_chain_status(chain);
    set_err(err_buf, err_cap, "FLAC metadata read failed: %s", FLAC__Metadata_ChainStatusString[st]);
    FLAC__metadata_chain_delete(chain);
    return -3;
  }

  FLAC__Metadata_Iterator *it = FLAC__metadata_iterator_new();
  if (!it) {
    FLAC__metadata_chain_delete(chain);
    return -4;
  }
  FLAC__metadata_iterator_init(it, chain);
  int rc = 1; /* 1 = no picture */
  do {
    FLAC__StreamMetadata *block = FLAC__metadata_iterator_get_block(it);
    if (block && block->type == FLAC__METADATA_TYPE_PICTURE && block->data.picture.data_length > 0) {
      size_t sz = (size_t)block->data.picture.data_length;
      uint8_t *copy = (uint8_t *)malloc(sz);
      if (!copy) {
        set_err(err_buf, err_cap, "out of memory extracting FLAC picture");
        rc = -5;
        break;
      }
      memcpy(copy, block->data.picture.data, sz);
      *out_data = copy;
      *out_size = sz;
      rc = 0;
      break;
    }
  } while (FLAC__metadata_iterator_next(it));

  FLAC__metadata_iterator_delete(it);
  FLAC__metadata_chain_delete(chain);
  return rc;
}

void fidelune_flac_free(void *ptr) {
  free(ptr);
}

/* ---- Streaming PCM Decode ---- */

typedef struct {
  uint64_t start_frame;
  uint64_t end_frame; /* 0 means decode to EOF */
  uint64_t cursor_frame;
  uint64_t emitted_frames;
  FidelunePcmBytesCallback cb;
  void *cb_ctx;
  FideluneFlacInfo info;
  bool has_info;
  uint8_t *scratch;
  size_t scratch_cap;
  bool aborted;
  char *err_buf;
  size_t err_cap;
} DecodeStreamState;

static void decode_meta_cb(
    const FLAC__StreamDecoder *decoder,
    const FLAC__StreamMetadata *metadata,
    void *client_data) {
  (void)decoder;
  DecodeStreamState *st = (DecodeStreamState *)client_data;
  if (metadata->type == FLAC__METADATA_TYPE_STREAMINFO) {
    st->has_info = true;
    st->info.sample_rate = metadata->data.stream_info.sample_rate;
    st->info.bit_depth = metadata->data.stream_info.bits_per_sample;
    st->info.channels = metadata->data.stream_info.channels;
    st->info.total_samples = metadata->data.stream_info.total_samples;
    memcpy(st->info.md5sum, metadata->data.stream_info.md5sum, 16);
  }
}

static FLAC__StreamDecoderWriteStatus decode_write_cb(
    const FLAC__StreamDecoder *decoder,
    const FLAC__Frame *frame,
    const FLAC__int32 *const buffer[],
    void *client_data) {
  (void)decoder;
  DecodeStreamState *st = (DecodeStreamState *)client_data;
  uint32_t blocksize = frame->header.blocksize;
  uint32_t channels = frame->header.channels;
  uint32_t bit_depth = frame->header.bits_per_sample;
  if (!st->has_info) {
    st->has_info = true;
    st->info.sample_rate = frame->header.sample_rate;
    st->info.bit_depth = bit_depth;
    st->info.channels = channels;
  }

  uint64_t block_start = st->cursor_frame;
  uint64_t block_end = block_start + (uint64_t)blocksize;
  st->cursor_frame = block_end;

  uint64_t req_start = st->start_frame;
  uint64_t req_end = st->end_frame;

  if (block_end <= req_start) {
    return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
  }
  if (req_end > 0 && block_start >= req_end) {
    return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
  }

  uint64_t slice_start = block_start < req_start ? (req_start - block_start) : 0;
  uint64_t slice_end = (req_end > 0 && block_end > req_end) ? (req_end - block_start) : (uint64_t)blocksize;
  if (slice_end <= slice_start) {
    return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
  }
  uint64_t slice_frames = slice_end - slice_start;
  size_t bps = bytes_per_sample(bit_depth);
  size_t needed = (size_t)slice_frames * (size_t)channels * bps;

  if (needed > st->scratch_cap) {
    uint8_t *grown = (uint8_t *)realloc(st->scratch, needed);
    if (!grown) {
      st->aborted = true;
      set_err(st->err_buf, st->err_cap, "out of memory during FLAC decode");
      return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
    }
    st->scratch = grown;
    st->scratch_cap = needed;
  }

  uint8_t *dst = st->scratch;
  for (uint64_t i = slice_start; i < slice_end; i++) {
    for (uint32_t ch = 0; ch < channels; ch++) {
      pack_sample_le(buffer[ch][i], bit_depth, dst);
      dst += bps;
    }
  }

  st->emitted_frames += slice_frames;
  if (st->cb && !st->cb(st->scratch, needed, slice_frames, st->cb_ctx)) {
    st->aborted = true;
    set_err(st->err_buf, st->err_cap, "PCM callback aborted decoding");
    return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
  }
  return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
}

static void decode_error_cb(
    const FLAC__StreamDecoder *decoder,
    FLAC__StreamDecoderErrorStatus status,
    void *client_data) {
  (void)decoder;
  DecodeStreamState *st = (DecodeStreamState *)client_data;
  st->aborted = true;
  set_err(st->err_buf, st->err_cap, "FLAC decoder error: %s", FLAC__StreamDecoderErrorStatusString[status]);
}

int fidelune_flac_decode_pcm_stream(
    const char *path,
    uint64_t start_frame,
    uint64_t end_frame,
    FidelunePcmBytesCallback callback,
    void *context,
    FideluneFlacInfo *out_info,
    uint64_t *out_decoded_frames,
    char *err_buf,
    size_t err_cap) {
  if (!path) {
    set_err(err_buf, err_cap, "null path");
    return -1;
  }

  FLAC__StreamDecoder *dec = FLAC__stream_decoder_new();
  if (!dec) {
    set_err(err_buf, err_cap, "failed to allocate FLAC decoder");
    return -2;
  }
  FLAC__stream_decoder_set_md5_checking(dec, true);

  DecodeStreamState st;
  memset(&st, 0, sizeof(st));
  st.start_frame = start_frame;
  st.end_frame = end_frame;
  st.cb = callback;
  st.cb_ctx = context;
  st.err_buf = err_buf;
  st.err_cap = err_cap;

  FLAC__StreamDecoderInitStatus init_st = FLAC__stream_decoder_init_file(
      dec, path, decode_write_cb, decode_meta_cb, decode_error_cb, &st);
  if (init_st != FLAC__STREAM_DECODER_INIT_STATUS_OK) {
    set_err(err_buf, err_cap, "FLAC decoder init failed: %s", FLAC__StreamDecoderInitStatusString[init_st]);
    FLAC__stream_decoder_delete(dec);
    return -3;
  }

  FLAC__bool ok = FLAC__stream_decoder_process_until_end_of_stream(dec);
  FLAC__bool fin_ok = FLAC__stream_decoder_finish(dec);
  FLAC__stream_decoder_delete(dec);
  free(st.scratch);

  if (!ok || !fin_ok || st.aborted) {
    if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
      set_err(err_buf, err_cap, "FLAC stream decode or MD5 check failed");
    }
    return -4;
  }

  if (out_info) *out_info = st.info;
  if (out_decoded_frames) *out_decoded_frames = st.emitted_frames;
  return 0;
}

/* ---- Single-Pass Streaming FLAC Split ---- */

static FLAC__StreamMetadata *make_vorbis_comment(
    const char *title,
    const char *album,
    const char *artist,
    uint32_t track_number) {
  FLAC__StreamMetadata *vc = FLAC__metadata_object_new(FLAC__METADATA_TYPE_VORBIS_COMMENT);
  if (!vc) return NULL;
  FLAC__StreamMetadata_VorbisComment_Entry entry;
  if (title && title[0]) {
    if (FLAC__metadata_object_vorbiscomment_entry_from_name_value_pair(&entry, "TITLE", title)) {
      FLAC__metadata_object_vorbiscomment_append_comment(vc, entry, false);
    }
  }
  if (album && album[0]) {
    if (FLAC__metadata_object_vorbiscomment_entry_from_name_value_pair(&entry, "ALBUM", album)) {
      FLAC__metadata_object_vorbiscomment_append_comment(vc, entry, false);
    }
  }
  if (artist && artist[0]) {
    if (FLAC__metadata_object_vorbiscomment_entry_from_name_value_pair(&entry, "ARTIST", artist)) {
      FLAC__metadata_object_vorbiscomment_append_comment(vc, entry, false);
    }
  }
  if (track_number > 0) {
    char num_buf[32];
    snprintf(num_buf, sizeof(num_buf), "%u", track_number);
    if (FLAC__metadata_object_vorbiscomment_entry_from_name_value_pair(&entry, "TRACKNUMBER", num_buf)) {
      FLAC__metadata_object_vorbiscomment_append_comment(vc, entry, false);
    }
  }
  return vc;
}

typedef struct {
  const FideluneFlacSplitSpec *specs;
  size_t spec_count;
  size_t current_idx;
  FLAC__StreamEncoder *active_enc;
  FLAC__StreamMetadata *active_vc;
  uint64_t active_written;
  uint32_t sample_rate;
  uint32_t bit_depth;
  uint32_t channels;
  uint64_t cursor_frame;
  int32_t *interleaved_buf;
  size_t interleaved_cap;
  bool aborted;
  char *err_buf;
  size_t err_cap;
} SplitState;

static bool split_close_active_encoder(SplitState *st) {
  if (!st->active_enc) return true;
  FLAC__bool ok = FLAC__stream_encoder_finish(st->active_enc);
  FLAC__stream_encoder_delete(st->active_enc);
  st->active_enc = NULL;
  if (st->active_vc) {
    FLAC__metadata_object_delete(st->active_vc);
    st->active_vc = NULL;
  }
  if (!ok) {
    st->aborted = true;
    set_err(st->err_buf, st->err_cap, "FLAC encoder finish/verify failed for split track %zu", st->current_idx + 1);
    return false;
  }
  return true;
}

static bool split_open_encoder(SplitState *st, size_t idx) {
  const FideluneFlacSplitSpec *sp = &st->specs[idx];
  FLAC__StreamEncoder *enc = FLAC__stream_encoder_new();
  if (!enc) {
    st->aborted = true;
    set_err(st->err_buf, st->err_cap, "failed to allocate FLAC encoder");
    return false;
  }
  FLAC__stream_encoder_set_verify(enc, true);
  FLAC__stream_encoder_set_compression_level(enc, 5);
  FLAC__stream_encoder_set_channels(enc, st->channels);
  FLAC__stream_encoder_set_bits_per_sample(enc, st->bit_depth);
  FLAC__stream_encoder_set_sample_rate(enc, st->sample_rate);
  if (sp->end_frame > sp->start_frame) {
    FLAC__stream_encoder_set_total_samples_estimate(enc, sp->end_frame - sp->start_frame);
  }
  FLAC__StreamMetadata *vc = make_vorbis_comment(sp->title, sp->album, sp->artist, sp->track_number);
  if (vc) {
    FLAC__StreamMetadata *meta_arr[1] = { vc };
    FLAC__stream_encoder_set_metadata(enc, meta_arr, 1);
  }
  FLAC__StreamEncoderInitStatus ist = FLAC__stream_encoder_init_file(enc, sp->output_path, NULL, NULL);
  if (ist != FLAC__STREAM_ENCODER_INIT_STATUS_OK) {
    set_err(st->err_buf, st->err_cap, "FLAC encoder init failed (%s): %s",
            sp->output_path ? sp->output_path : "(null)",
            FLAC__StreamEncoderInitStatusString[ist]);
    FLAC__stream_encoder_delete(enc);
    if (vc) FLAC__metadata_object_delete(vc);
    st->aborted = true;
    return false;
  }
  st->active_enc = enc;
  st->active_vc = vc;
  st->active_written = 0;
  return true;
}

static FLAC__StreamDecoderWriteStatus split_write_cb(
    const FLAC__StreamDecoder *decoder,
    const FLAC__Frame *frame,
    const FLAC__int32 *const buffer[],
    void *client_data) {
  (void)decoder;
  SplitState *st = (SplitState *)client_data;
  uint32_t blocksize = frame->header.blocksize;
  uint32_t channels = frame->header.channels;
  st->sample_rate = frame->header.sample_rate;
  st->bit_depth = frame->header.bits_per_sample;
  st->channels = channels;

  uint64_t block_start = st->cursor_frame;
  uint64_t block_end = block_start + (uint64_t)blocksize;
  st->cursor_frame = block_end;

  while (st->current_idx < st->spec_count) {
    const FideluneFlacSplitSpec *sp = &st->specs[st->current_idx];
    if (block_end <= sp->start_frame) {
      break;
    }
    if (block_start >= sp->end_frame) {
      if (!split_close_active_encoder(st)) {
        return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
      }
      st->current_idx++;
      continue;
    }

    if (!st->active_enc) {
      if (!split_open_encoder(st, st->current_idx)) {
        return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
      }
    }

    uint64_t s_start = block_start < sp->start_frame ? (sp->start_frame - block_start) : 0;
    uint64_t s_end = block_end > sp->end_frame ? (sp->end_frame - block_start) : (uint64_t)blocksize;
    uint32_t count = (uint32_t)(s_end - s_start);
    size_t needed_samples = (size_t)count * (size_t)channels;
    if (needed_samples > st->interleaved_cap) {
      int32_t *grown = (int32_t *)realloc(st->interleaved_buf, needed_samples * sizeof(int32_t));
      if (!grown) {
        st->aborted = true;
        set_err(st->err_buf, st->err_cap, "out of memory interleaving FLAC split");
        return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
      }
      st->interleaved_buf = grown;
      st->interleaved_cap = needed_samples;
    }

    size_t pos = 0;
    for (uint64_t f = s_start; f < s_end; f++) {
      for (uint32_t ch = 0; ch < channels; ch++) {
        st->interleaved_buf[pos++] = buffer[ch][f];
      }
    }

    if (!FLAC__stream_encoder_process_interleaved(st->active_enc, st->interleaved_buf, count)) {
      st->aborted = true;
      set_err(st->err_buf, st->err_cap, "FLAC encoder process_interleaved failed on track %zu", st->current_idx + 1);
      return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
    }
    st->active_written += count;

    if (block_end >= sp->end_frame) {
      if (!split_close_active_encoder(st)) {
        return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
      }
      st->current_idx++;
    } else {
      break;
    }
  }

  return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
}

static void split_error_cb(
    const FLAC__StreamDecoder *decoder,
    FLAC__StreamDecoderErrorStatus status,
    void *client_data) {
  (void)decoder;
  SplitState *st = (SplitState *)client_data;
  st->aborted = true;
  set_err(st->err_buf, st->err_cap, "FLAC decode error during split: %s", FLAC__StreamDecoderErrorStatusString[status]);
}

int fidelune_flac_split_tracks(
    const char *input_path,
    const FideluneFlacSplitSpec *specs,
    size_t spec_count,
    uint64_t *out_input_total_frames,
    char *err_buf,
    size_t err_cap) {
  if (!input_path || !specs || spec_count == 0) {
    set_err(err_buf, err_cap, "invalid split arguments");
    return -1;
  }

  FLAC__StreamDecoder *dec = FLAC__stream_decoder_new();
  if (!dec) {
    set_err(err_buf, err_cap, "failed to allocate FLAC decoder");
    return -2;
  }
  FLAC__stream_decoder_set_md5_checking(dec, true);

  SplitState st;
  memset(&st, 0, sizeof(st));
  st.specs = specs;
  st.spec_count = spec_count;
  st.err_buf = err_buf;
  st.err_cap = err_cap;

  FLAC__StreamDecoderInitStatus init_st = FLAC__stream_decoder_init_file(
      dec, input_path, split_write_cb, NULL, split_error_cb, &st);
  if (init_st != FLAC__STREAM_DECODER_INIT_STATUS_OK) {
    set_err(err_buf, err_cap, "FLAC split decoder init failed: %s", FLAC__StreamDecoderInitStatusString[init_st]);
    FLAC__stream_decoder_delete(dec);
    return -3;
  }

  FLAC__bool ok = FLAC__stream_decoder_process_until_end_of_stream(dec);
  FLAC__bool fin_ok = FLAC__stream_decoder_finish(dec);
  FLAC__stream_decoder_delete(dec);

  if (st.active_enc) {
    if (!split_close_active_encoder(&st)) {
      ok = false;
    } else {
      st.current_idx++;
    }
  }
  free(st.interleaved_buf);

  if (!ok || !fin_ok || st.aborted) {
    if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
      set_err(err_buf, err_cap, "FLAC split failed");
    }
    return -4;
  }

  if (st.current_idx != spec_count) {
    set_err(err_buf, err_cap, "FLAC split produced %zu/%zu tracks", st.current_idx, spec_count);
    return -5;
  }

  if (out_input_total_frames) {
    *out_input_total_frames = st.cursor_frame;
  }
  return 0;
}

/* ---- Streaming FLAC Merge ---- */

typedef struct {
  FLAC__StreamEncoder *enc;
  uint32_t expected_sr;
  uint32_t expected_bd;
  uint32_t expected_ch;
  uint64_t track_frames;
  int32_t *interleaved_buf;
  size_t interleaved_cap;
  bool aborted;
  char *err_buf;
  size_t err_cap;
} MergeState;

static FLAC__StreamDecoderWriteStatus merge_write_cb(
    const FLAC__StreamDecoder *decoder,
    const FLAC__Frame *frame,
    const FLAC__int32 *const buffer[],
    void *client_data) {
  (void)decoder;
  MergeState *st = (MergeState *)client_data;
  if (frame->header.sample_rate != st->expected_sr ||
      frame->header.bits_per_sample != st->expected_bd ||
      frame->header.channels != st->expected_ch) {
    st->aborted = true;
    set_err(st->err_buf, st->err_cap,
            "audio format mismatch during merge: got %uHz/%ubit/%uch, expected %uHz/%ubit/%uch",
            frame->header.sample_rate, frame->header.bits_per_sample, frame->header.channels,
            st->expected_sr, st->expected_bd, st->expected_ch);
    return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
  }

  uint32_t count = frame->header.blocksize;
  uint32_t channels = frame->header.channels;
  size_t needed = (size_t)count * (size_t)channels;
  if (needed > st->interleaved_cap) {
    int32_t *grown = (int32_t *)realloc(st->interleaved_buf, needed * sizeof(int32_t));
    if (!grown) {
      st->aborted = true;
      set_err(st->err_buf, st->err_cap, "out of memory interleaving FLAC merge");
      return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
    }
    st->interleaved_buf = grown;
    st->interleaved_cap = needed;
  }

  size_t pos = 0;
  for (uint32_t f = 0; f < count; f++) {
    for (uint32_t ch = 0; ch < channels; ch++) {
      st->interleaved_buf[pos++] = buffer[ch][f];
    }
  }

  if (!FLAC__stream_encoder_process_interleaved(st->enc, st->interleaved_buf, count)) {
    st->aborted = true;
    set_err(st->err_buf, st->err_cap, "FLAC merge encoder process_interleaved failed");
    return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
  }
  st->track_frames += count;
  return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
}

static void merge_error_cb(
    const FLAC__StreamDecoder *decoder,
    FLAC__StreamDecoderErrorStatus status,
    void *client_data) {
  (void)decoder;
  MergeState *st = (MergeState *)client_data;
  st->aborted = true;
  set_err(st->err_buf, st->err_cap, "FLAC decode error during merge: %s", FLAC__StreamDecoderErrorStatusString[status]);
}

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
    size_t err_cap) {
  if (!input_paths || input_count == 0 || !output_path) {
    set_err(err_buf, err_cap, "invalid merge arguments");
    return -1;
  }

  FLAC__StreamEncoder *enc = FLAC__stream_encoder_new();
  if (!enc) {
    set_err(err_buf, err_cap, "failed to allocate FLAC merge encoder");
    return -2;
  }
  FLAC__stream_encoder_set_verify(enc, true);
  FLAC__stream_encoder_set_compression_level(enc, 5);
  FLAC__stream_encoder_set_channels(enc, expected_channels);
  FLAC__stream_encoder_set_bits_per_sample(enc, expected_bit_depth);
  FLAC__stream_encoder_set_sample_rate(enc, expected_sample_rate);

  FLAC__StreamMetadata *vc = make_vorbis_comment(album_title, album_title, album_artist, 0);
  if (vc) {
    FLAC__StreamMetadata *meta_arr[1] = { vc };
    FLAC__stream_encoder_set_metadata(enc, meta_arr, 1);
  }

  FLAC__StreamEncoderInitStatus ist = FLAC__stream_encoder_init_file(enc, output_path, NULL, NULL);
  if (ist != FLAC__STREAM_ENCODER_INIT_STATUS_OK) {
    set_err(err_buf, err_cap, "FLAC merge encoder init failed: %s", FLAC__StreamEncoderInitStatusString[ist]);
    FLAC__stream_encoder_delete(enc);
    if (vc) FLAC__metadata_object_delete(vc);
    return -3;
  }

  MergeState st;
  memset(&st, 0, sizeof(st));
  st.enc = enc;
  st.expected_sr = expected_sample_rate;
  st.expected_bd = expected_bit_depth;
  st.expected_ch = expected_channels;
  st.err_buf = err_buf;
  st.err_cap = err_cap;

  uint64_t total_frames = 0;
  int rc = 0;

  for (size_t i = 0; i < input_count; i++) {
    st.track_frames = 0;
    st.aborted = false;
    FLAC__StreamDecoder *dec = FLAC__stream_decoder_new();
    if (!dec) {
      set_err(err_buf, err_cap, "failed to allocate FLAC decoder for merge track %zu", i + 1);
      rc = -4;
      break;
    }
    FLAC__stream_decoder_set_md5_checking(dec, true);
    FLAC__StreamDecoderInitStatus dst = FLAC__stream_decoder_init_file(
        dec, input_paths[i], merge_write_cb, NULL, merge_error_cb, &st);
    if (dst != FLAC__STREAM_DECODER_INIT_STATUS_OK) {
      set_err(err_buf, err_cap, "FLAC merge decoder init failed (%zu): %s", i + 1, FLAC__StreamDecoderInitStatusString[dst]);
      FLAC__stream_decoder_delete(dec);
      rc = -5;
      break;
    }
    FLAC__bool dok = FLAC__stream_decoder_process_until_end_of_stream(dec);
    FLAC__bool dfin = FLAC__stream_decoder_finish(dec);
    FLAC__stream_decoder_delete(dec);
    if (!dok || !dfin || st.aborted) {
      rc = -6;
      break;
    }
    if (out_track_frames) {
      out_track_frames[i] = st.track_frames;
    }
    total_frames += st.track_frames;
  }

  FLAC__bool efin = FLAC__stream_encoder_finish(enc);
  FLAC__stream_encoder_delete(enc);
  if (vc) FLAC__metadata_object_delete(vc);
  free(st.interleaved_buf);

  if (rc != 0 || !efin) {
    if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
      set_err(err_buf, err_cap, "FLAC merge finish/verify failed");
    }
    return rc != 0 ? rc : -7;
  }

  if (out_total_frames) {
    *out_total_frames = total_frames;
  }
  return 0;
}

/* ---- Direct PCM-to-FLAC Encoder (for deterministic in-app & XCTest fixtures) ---- */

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
    size_t err_cap) {
  if (!output_path || !pcm_bytes || sample_rate == 0 || channels == 0) {
    set_err(err_buf, err_cap, "invalid encode arguments");
    return -1;
  }
  size_t bps = bytes_per_sample(bit_depth);
  size_t frame_bytes = bps * (size_t)channels;
  if (frame_bytes == 0 || (pcm_byte_count % frame_bytes) != 0) {
    set_err(err_buf, err_cap, "pcm_byte_count not aligned to frame size");
    return -2;
  }
  uint64_t total_frames = (uint64_t)(pcm_byte_count / frame_bytes);

  FLAC__StreamEncoder *enc = FLAC__stream_encoder_new();
  if (!enc) {
    set_err(err_buf, err_cap, "failed to allocate FLAC encoder");
    return -3;
  }
  FLAC__stream_encoder_set_verify(enc, true);
  FLAC__stream_encoder_set_compression_level(enc, 5);
  FLAC__stream_encoder_set_channels(enc, channels);
  FLAC__stream_encoder_set_bits_per_sample(enc, bit_depth);
  FLAC__stream_encoder_set_sample_rate(enc, sample_rate);
  FLAC__stream_encoder_set_total_samples_estimate(enc, total_frames);

  FLAC__StreamMetadata *meta_arr[2];
  unsigned meta_count = 0;
  FLAC__StreamMetadata *vc = make_vorbis_comment(title, album, artist, 0);
  if (vc) meta_arr[meta_count++] = vc;

  FLAC__StreamMetadata *pic = NULL;
  if (picture_bytes && picture_size > 0) {
    pic = FLAC__metadata_object_new(FLAC__METADATA_TYPE_PICTURE);
    if (pic) {
      pic->data.picture.type = FLAC__STREAM_METADATA_PICTURE_TYPE_FRONT_COVER;
      FLAC__metadata_object_picture_set_mime_type(
          pic, (char *)(picture_mime ? picture_mime : "image/jpeg"), true);
      FLAC__metadata_object_picture_set_data(pic, (FLAC__byte *)picture_bytes, (FLAC__uint32)picture_size, true);
      meta_arr[meta_count++] = pic;
    }
  }
  if (meta_count > 0) {
    FLAC__stream_encoder_set_metadata(enc, meta_arr, meta_count);
  }

  FLAC__StreamEncoderInitStatus ist = FLAC__stream_encoder_init_file(enc, output_path, NULL, NULL);
  if (ist != FLAC__STREAM_ENCODER_INIT_STATUS_OK) {
    set_err(err_buf, err_cap, "FLAC encode init failed: %s", FLAC__StreamEncoderInitStatusString[ist]);
    FLAC__stream_encoder_delete(enc);
    if (vc) FLAC__metadata_object_delete(vc);
    if (pic) FLAC__metadata_object_delete(pic);
    return -4;
  }

  const uint32_t chunk_frames = 4096;
  int32_t *chunk = (int32_t *)malloc((size_t)chunk_frames * (size_t)channels * sizeof(int32_t));
  if (!chunk) {
    FLAC__stream_encoder_delete(enc);
    if (vc) FLAC__metadata_object_delete(vc);
    if (pic) FLAC__metadata_object_delete(pic);
    set_err(err_buf, err_cap, "out of memory encoding FLAC");
    return -5;
  }

  bool ok = true;
  uint64_t done = 0;
  while (done < total_frames) {
    uint32_t n = (uint32_t)((total_frames - done) > chunk_frames ? chunk_frames : (total_frames - done));
    const uint8_t *src = pcm_bytes + (size_t)done * frame_bytes;
    size_t idx = 0;
    for (uint32_t f = 0; f < n; f++) {
      for (uint32_t ch = 0; ch < channels; ch++) {
        chunk[idx++] = unpack_sample_le(src, bit_depth);
        src += bps;
      }
    }
    if (!FLAC__stream_encoder_process_interleaved(enc, chunk, n)) {
      set_err(err_buf, err_cap, "FLAC encode process_interleaved failed");
      ok = false;
      break;
    }
    done += n;
  }

  free(chunk);
  FLAC__bool fin = FLAC__stream_encoder_finish(enc);
  FLAC__stream_encoder_delete(enc);
  if (vc) FLAC__metadata_object_delete(vc);
  if (pic) FLAC__metadata_object_delete(pic);

  if (!ok || !fin) {
    if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
      set_err(err_buf, err_cap, "FLAC encode finish failed");
    }
    return -6;
  }
  return 0;
}
