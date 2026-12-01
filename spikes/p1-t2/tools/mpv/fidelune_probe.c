#include "fidelune_output.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/samplefmt.h>

#include <stdio.h>
#include <string.h>

#define PUBLIC __attribute__((visibility("default")))

PUBLIC const char *fidelune_ffmpeg_license(void) { return avcodec_license(); }

PUBLIC int fidelune_probe_track(const char *path, FideluneTrackInfo *info)
{
    static const char formats[] =
        "aac,aiff,ape,asf,dsf,iff,flac,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,wav,wv";
    AVFormatContext *context = NULL;
    AVDictionary *options = NULL;
    memset(info, 0, sizeof(*info));
    av_dict_set(&options, "protocol_whitelist", "file", 0);
    av_dict_set(&options, "format_whitelist", formats, 0);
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
    info->rate = codec->sample_rate;
    info->channels = codec->ch_layout.nb_channels;
    info->layout = codec->ch_layout.order == AV_CHANNEL_ORDER_NATIVE ? codec->ch_layout.u.mask : 0;
    if (!info->layout && (info->channels == 1 || info->channels == 2)) {
        AVChannelLayout layout;
        av_channel_layout_default(&layout, info->channels);
        info->layout = layout.u.mask;
        av_channel_layout_uninit(&layout);
    }
    info->bits = codec->bits_per_raw_sample;
    const AVCodecDescriptor *descriptor = avcodec_descriptor_get(codec->codec_id);
    if (!info->bits && descriptor && descriptor->props & AV_CODEC_PROP_LOSSLESS)
        info->bits = av_get_exact_bits_per_sample(codec->codec_id);
    const char *name = avcodec_get_name(codec->codec_id);
    info->dsd = strncmp(name, "dsd_", 4) == 0;
    info->floating = strncmp(name, "pcm_f", 5) == 0;
    info->duration = context->duration > 0 ? context->duration / (double)AV_TIME_BASE : 0;
    snprintf(info->codec, sizeof(info->codec), "%s", name);
    if (info->rate <= 0 || info->channels <= 0 || info->channels > 8)
        result = AVERROR_INVALIDDATA;
    else
        result = 0;
done:
    avformat_close_input(&context);
    return result;
}
