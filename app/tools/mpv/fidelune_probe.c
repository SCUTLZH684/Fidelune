#include "fidelune_output.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/mathematics.h>
#include <libavutil/mem.h>
#include <libavutil/samplefmt.h>
#include <libavutil/sha.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PUBLIC __attribute__((visibility("default"))) __attribute__((used))

static const char FIDELUNE_ALLOWED_FORMATS[] =
    "aac,aiff,ape,asf,dsf,iff,flac,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,wav,wv";

static void write_le32(uint8_t out[4], uint32_t value)
{
    out[0] = (uint8_t)(value & 0xFFu);
    out[1] = (uint8_t)((value >> 8) & 0xFFu);
    out[2] = (uint8_t)((value >> 16) & 0xFFu);
    out[3] = (uint8_t)((value >> 24) & 0xFFu);
}

static void write_le64(uint8_t out[8], uint64_t value)
{
    out[0] = (uint8_t)(value & 0xFFu);
    out[1] = (uint8_t)((value >> 8) & 0xFFu);
    out[2] = (uint8_t)((value >> 16) & 0xFFu);
    out[3] = (uint8_t)((value >> 24) & 0xFFu);
    out[4] = (uint8_t)((value >> 32) & 0xFFu);
    out[5] = (uint8_t)((value >> 40) & 0xFFu);
    out[6] = (uint8_t)((value >> 48) & 0xFFu);
    out[7] = (uint8_t)((value >> 56) & 0xFFu);
}

static int32_t arshift32(int32_t value, unsigned shift)
{
    if (shift == 0)
        return value;
    if (shift >= 32)
        return value < 0 ? -1 : 0;
    if (value < 0)
        return (int32_t)(~((~(uint32_t)value) >> shift));
    return (int32_t)((uint32_t)value >> shift);
}

static void pack_signed_le(int32_t sample, unsigned bytes_per_sample, uint8_t *dst)
{
    uint32_t u = (uint32_t)sample;
    for (unsigned b = 0; b < bytes_per_sample; b++)
        dst[b] = (uint8_t)((u >> (b * 8u)) & 0xFFu);
}

static uint64_t resolve_channel_layout_mask(const AVChannelLayout *ch_layout)
{
    if (!ch_layout || ch_layout->nb_channels <= 0)
        return 0;
    if (ch_layout->order == AV_CHANNEL_ORDER_NATIVE && ch_layout->u.mask != 0)
        return ch_layout->u.mask;
    if (ch_layout->nb_channels == 1 || ch_layout->nb_channels == 2) {
        AVChannelLayout def_layout;
        memset(&def_layout, 0, sizeof(def_layout));
        av_channel_layout_default(&def_layout, ch_layout->nb_channels);
        uint64_t mask = def_layout.u.mask;
        av_channel_layout_uninit(&def_layout);
        return mask;
    }
    return 0;
}

PUBLIC const char *fidelune_ffmpeg_license(void) { return avcodec_license(); }

PUBLIC int fidelune_probe_track_ex(const char *path, FideluneTrackInfoEx *info)
{
    if (!path || !info)
        return AVERROR(EINVAL);

    AVFormatContext *context = NULL;
    AVDictionary *options = NULL;
    memset(info, 0, sizeof(*info));

    av_dict_set(&options, "protocol_whitelist", "file", 0);
    av_dict_set(&options, "format_whitelist", FIDELUNE_ALLOWED_FORMATS, 0);
    int result = avformat_open_input(&context, path, NULL, &options);
    av_dict_free(&options);
    if (result < 0)
        return result;

    result = avformat_find_stream_info(context, NULL);
    if (result < 0)
        goto done;

    result = av_find_best_stream(context, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (result < 0)
        goto done;

    AVStream *stream = context->streams[result];
    const AVCodecParameters *codec = stream->codecpar;
    FideluneTrackInfo *base = &info->base;

    base->rate = codec->sample_rate;
    base->channels = codec->ch_layout.nb_channels;
    base->layout = resolve_channel_layout_mask(&codec->ch_layout);

    base->bits = codec->bits_per_raw_sample;
    const AVCodecDescriptor *descriptor = avcodec_descriptor_get(codec->codec_id);
    int lossless_prop = (descriptor && (descriptor->props & AV_CODEC_PROP_LOSSLESS)) ? 1 : 0;
    if (!base->bits && lossless_prop)
        base->bits = av_get_exact_bits_per_sample(codec->codec_id);

    const char *name = avcodec_get_name(codec->codec_id);
    if (!name)
        name = "unknown";
    base->dsd = strncmp(name, "dsd_", 4) == 0 ? 1 : 0;
    base->floating = strncmp(name, "pcm_f", 5) == 0 ? 1 : 0;
    base->duration = context->duration > 0 ? context->duration / (double)AV_TIME_BASE : 0.0;
    snprintf(base->codec, sizeof(base->codec), "%s", name);

    info->is_lossless = (lossless_prop && !base->dsd) ? 1 : 0;

    int64_t bitrate = codec->bit_rate > 0 ? codec->bit_rate : context->bit_rate;
    if (bitrate > 0)
        info->bitrate_kbps = (int32_t)((bitrate + 500) / 1000);

    /* Exact container sample frame count (never fabricated from float duration * rate). */
    if (base->rate > 0 && stream->duration != AV_NOPTS_VALUE && stream->duration > 0) {
        if (stream->time_base.num == 1 && stream->time_base.den == base->rate) {
            info->total_pcm_frames = stream->duration;
        } else if (stream->time_base.num > 0 && stream->time_base.den > 0) {
            AVRational sample_tb = {1, base->rate};
            int64_t rescaled = av_rescale_q(stream->duration, stream->time_base, sample_tb);
            if (rescaled > 0)
                info->total_pcm_frames = rescaled;
        }
    }

    if (base->rate <= 0 || base->channels <= 0 || base->channels > 8)
        result = AVERROR_INVALIDDATA;
    else
        result = 0;

done:
    avformat_close_input(&context);
    return result;
}

PUBLIC int fidelune_probe_track(const char *path, FideluneTrackInfo *info)
{
    if (!path || !info)
        return AVERROR(EINVAL);

    FideluneTrackInfoEx ex;
    int result = fidelune_probe_track_ex(path, &ex);
    *info = ex.base;
    return result;
}

static int hash_decoded_frame(struct AVSHA *sha, const AVFrame *frame,
                              int expected_rate, int expected_channels,
                              enum AVSampleFormat expected_fmt, int effective_bits,
                              uint8_t **scratch, size_t *scratch_cap)
{
    if (frame->nb_samples <= 0)
        return 0;
    if (frame->sample_rate != expected_rate ||
        frame->ch_layout.nb_channels != expected_channels ||
        frame->format != expected_fmt)
        return AVERROR_INVALIDDATA;

    unsigned bps = (unsigned)((effective_bits + 7) / 8);
    if (bps == 0 || bps > 4)
        return AVERROR(ENOTSUP);

    size_t frames = (size_t)frame->nb_samples;
    size_t channels = (size_t)expected_channels;
    size_t needed = frames * channels * bps;
    if (needed > *scratch_cap) {
        uint8_t *grown = (uint8_t *)realloc(*scratch, needed);
        if (!grown)
            return AVERROR(ENOMEM);
        *scratch = grown;
        *scratch_cap = needed;
    }

    uint8_t *dst = *scratch;
    int is_planar = av_sample_fmt_is_planar(expected_fmt);
    enum AVSampleFormat packed_fmt = av_get_packed_sample_fmt(expected_fmt);
    unsigned s32_shift = (packed_fmt == AV_SAMPLE_FMT_S32 && effective_bits > 0 && effective_bits < 32)
                             ? (unsigned)(32 - effective_bits)
                             : 0u;

    for (size_t f = 0; f < frames; f++) {
        for (size_t ch = 0; ch < channels; ch++) {
            int32_t sample = 0;
            switch (packed_fmt) {
            case AV_SAMPLE_FMT_U8: {
                uint8_t raw = is_planar
                                  ? frame->extended_data[ch][f]
                                  : frame->extended_data[0][f * channels + ch];
                sample = (int32_t)raw - 128;
                break;
            }
            case AV_SAMPLE_FMT_S16: {
                const int16_t *plane = is_planar
                                           ? (const int16_t *)frame->extended_data[ch]
                                           : (const int16_t *)frame->extended_data[0];
                sample = is_planar ? (int32_t)plane[f] : (int32_t)plane[f * channels + ch];
                break;
            }
            case AV_SAMPLE_FMT_S32: {
                const int32_t *plane = is_planar
                                           ? (const int32_t *)frame->extended_data[ch]
                                           : (const int32_t *)frame->extended_data[0];
                int32_t raw = is_planar ? plane[f] : plane[f * channels + ch];
                sample = arshift32(raw, s32_shift);
                break;
            }
            default:
                return AVERROR(ENOTSUP);
            }
            pack_signed_le(sample, bps, dst);
            dst += bps;
        }
    }

    av_sha_update(sha, *scratch, needed);
    return 0;
}

/*
 * Computes Fidelune audio_digest_v1:
 * Streaming SHA-256 over canonical lossless PCM representation:
 *   "fidelune.audio_digest_v1\0"
 *   + le32(sample_rate)
 *   + le32(effective_bit_depth)
 *   + le32(channels)
 *   + le64(channel_layout)
 *   + interleaved signed little-endian effective PCM samples (no resampling, no downmixing)
 *   + "fidelune.audio_digest_v1.end\0"
 *   + le64(exact_decoded_frames)
 */
PUBLIC int fidelune_compute_audio_digest_v1(const char *path, char out_hex[65],
                                            int64_t *out_frames)
{
    if (!path || !out_hex)
        return AVERROR(EINVAL);

    out_hex[0] = '\0';
    if (out_frames)
        *out_frames = 0;

    AVFormatContext *fmt_ctx = NULL;
    AVCodecContext *dec_ctx = NULL;
    AVPacket *pkt = NULL;
    AVFrame *frame = NULL;
    struct AVSHA *sha = NULL;
    uint8_t *scratch = NULL;
    size_t scratch_cap = 0;
    AVDictionary *options = NULL;
    int result = 0;

    av_dict_set(&options, "protocol_whitelist", "file", 0);
    av_dict_set(&options, "format_whitelist", FIDELUNE_ALLOWED_FORMATS, 0);
    result = avformat_open_input(&fmt_ctx, path, NULL, &options);
    av_dict_free(&options);
    if (result < 0)
        return result;

    result = avformat_find_stream_info(fmt_ctx, NULL);
    if (result < 0)
        goto cleanup;

    int stream_index = av_find_best_stream(fmt_ctx, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (stream_index < 0) {
        result = stream_index;
        goto cleanup;
    }

    AVStream *stream = fmt_ctx->streams[stream_index];
    const AVCodecParameters *par = stream->codecpar;
    const AVCodecDescriptor *desc = avcodec_descriptor_get(par->codec_id);
    const char *codec_name = avcodec_get_name(par->codec_id);
    if (!desc || !(desc->props & AV_CODEC_PROP_LOSSLESS) ||
        (codec_name && strncmp(codec_name, "dsd_", 4) == 0) ||
        (codec_name && strncmp(codec_name, "pcm_f", 5) == 0)) {
        result = AVERROR(ENOTSUP);
        goto cleanup;
    }

    const AVCodec *decoder = avcodec_find_decoder(par->codec_id);
    if (!decoder) {
        result = AVERROR_DECODER_NOT_FOUND;
        goto cleanup;
    }

    dec_ctx = avcodec_alloc_context3(decoder);
    if (!dec_ctx) {
        result = AVERROR(ENOMEM);
        goto cleanup;
    }

    result = avcodec_parameters_to_context(dec_ctx, par);
    if (result < 0)
        goto cleanup;

    /* Single-threaded deterministic decode without any channel downmixing or resampling. */
    dec_ctx->thread_count = 1;
    result = avcodec_open2(dec_ctx, decoder, NULL);
    if (result < 0)
        goto cleanup;

    int sample_rate = dec_ctx->sample_rate > 0 ? dec_ctx->sample_rate : par->sample_rate;
    int channels = dec_ctx->ch_layout.nb_channels > 0 ? dec_ctx->ch_layout.nb_channels
                                                      : par->ch_layout.nb_channels;
    uint64_t channel_layout = resolve_channel_layout_mask(&dec_ctx->ch_layout);
    if (!channel_layout)
        channel_layout = resolve_channel_layout_mask(&par->ch_layout);

    enum AVSampleFormat sample_fmt = dec_ctx->sample_fmt;
    enum AVSampleFormat packed_fmt = av_get_packed_sample_fmt(sample_fmt);
    if (sample_rate <= 0 || channels <= 0 || channels > 8 ||
        (packed_fmt != AV_SAMPLE_FMT_U8 &&
         packed_fmt != AV_SAMPLE_FMT_S16 &&
         packed_fmt != AV_SAMPLE_FMT_S32)) {
        result = AVERROR(ENOTSUP);
        goto cleanup;
    }

    int effective_bits = dec_ctx->bits_per_raw_sample;
    if (effective_bits <= 0)
        effective_bits = par->bits_per_raw_sample;
    if (effective_bits <= 0)
        effective_bits = av_get_exact_bits_per_sample(par->codec_id);
    if (effective_bits <= 0)
        effective_bits = av_get_bytes_per_sample(sample_fmt) * 8;
    if (effective_bits <= 0 || effective_bits > 32) {
        result = AVERROR(ENOTSUP);
        goto cleanup;
    }

    sha = av_sha_alloc();
    pkt = av_packet_alloc();
    frame = av_frame_alloc();
    if (!sha || !pkt || !frame) {
        result = AVERROR(ENOMEM);
        goto cleanup;
    }
    if (av_sha_init(sha, 256) < 0) {
        result = AVERROR(EINVAL);
        goto cleanup;
    }

    static const char header_tag[] = "fidelune.audio_digest_v1";
    av_sha_update(sha, (const uint8_t *)header_tag, sizeof(header_tag));
    uint8_t header_fields[20];
    write_le32(header_fields + 0, (uint32_t)sample_rate);
    write_le32(header_fields + 4, (uint32_t)effective_bits);
    write_le32(header_fields + 8, (uint32_t)channels);
    write_le64(header_fields + 12, channel_layout);
    av_sha_update(sha, header_fields, sizeof(header_fields));

    int64_t total_frames = 0;

    while ((result = av_read_frame(fmt_ctx, pkt)) >= 0) {
        if (pkt->stream_index == stream_index) {
            result = avcodec_send_packet(dec_ctx, pkt);
            if (result < 0) {
                av_packet_unref(pkt);
                goto cleanup;
            }
            while ((result = avcodec_receive_frame(dec_ctx, frame)) >= 0) {
                int hrc = hash_decoded_frame(sha, frame, sample_rate, channels,
                                             sample_fmt, effective_bits,
                                             &scratch, &scratch_cap);
                total_frames += frame->nb_samples;
                av_frame_unref(frame);
                if (hrc < 0) {
                    result = hrc;
                    av_packet_unref(pkt);
                    goto cleanup;
                }
            }
            if (result != AVERROR(EAGAIN) && result != AVERROR_EOF) {
                av_packet_unref(pkt);
                goto cleanup;
            }
        }
        av_packet_unref(pkt);
    }

    if (result != AVERROR_EOF)
        goto cleanup;

    /* Drain decoder */
    result = avcodec_send_packet(dec_ctx, NULL);
    if (result < 0 && result != AVERROR_EOF)
        goto cleanup;

    while ((result = avcodec_receive_frame(dec_ctx, frame)) >= 0) {
        int hrc = hash_decoded_frame(sha, frame, sample_rate, channels,
                                     sample_fmt, effective_bits,
                                     &scratch, &scratch_cap);
        total_frames += frame->nb_samples;
        av_frame_unref(frame);
        if (hrc < 0) {
            result = hrc;
            goto cleanup;
        }
    }
    if (result != AVERROR_EOF && result != AVERROR(EAGAIN))
        goto cleanup;

    if (total_frames <= 0) {
        result = AVERROR_INVALIDDATA;
        goto cleanup;
    }

    static const char trailer_tag[] = "fidelune.audio_digest_v1.end";
    uint8_t frames_le[8];
    write_le64(frames_le, (uint64_t)total_frames);
    av_sha_update(sha, (const uint8_t *)trailer_tag, sizeof(trailer_tag));
    av_sha_update(sha, frames_le, sizeof(frames_le));

    uint8_t digest[32];
    av_sha_final(sha, digest);
    static const char hex_chars[] = "0123456789abcdef";
    for (int i = 0; i < 32; i++) {
        out_hex[i * 2] = hex_chars[(digest[i] >> 4) & 0x0F];
        out_hex[i * 2 + 1] = hex_chars[digest[i] & 0x0F];
    }
    out_hex[64] = '\0';
    if (out_frames)
        *out_frames = total_frames;
    result = 0;

cleanup:
    free(scratch);
    av_free(sha);
    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&dec_ctx);
    avformat_close_input(&fmt_ctx);
    return result;
}
