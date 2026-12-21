#define FIDELUNE_RENDER
#include "fidelune_output.h"

#include <stdatomic.h>
#include <string.h>

#if ATOMIC_INT_LOCK_FREE != 2
#error Fidelune requires a lock-free render gate
#endif

enum { UNIT_GAIN = 1 << 16, RAMP_MS = 8 };
static atomic_uint request;
static atomic_uint acknowledged;
static atomic_uint route_epoch = 1;
static atomic_uint allowed_epoch;
static atomic_uint unexpected_silence;
static atomic_uint rendered_blocks;
static atomic_bool gapless;
static atomic_bool carrier_rejected;

#define PUBLIC __attribute__((visibility("default")))

PUBLIC uint32_t fidelune_output_request(int mode)
{
    unsigned old = atomic_load(&request);
    unsigned next;
    do {
        next = ((old & ~3u) + 4u) | (mode & 3u);
    } while (!atomic_compare_exchange_weak(&request, &old, next));
    return next;
}

PUBLIC int fidelune_output_acknowledged(uint32_t ticket)
{
    return atomic_load(&acknowledged) == ticket;
}

PUBLIC uint32_t fidelune_output_rendered_blocks(void) { return atomic_load(&rendered_blocks); }
PUBLIC uint32_t fidelune_output_route_epoch(void) { return atomic_load(&route_epoch); }
PUBLIC void fidelune_output_invalidate_route(void) { atomic_fetch_add(&route_epoch, 1); }
PUBLIC void fidelune_output_allow_route(uint32_t epoch) { atomic_store(&allowed_epoch, epoch); }
PUBLIC void fidelune_output_allow_gapless(int allow) { atomic_store(&gapless, allow != 0); }
PUBLIC unsigned fidelune_output_unexpected_silence_count(void)
{
    return atomic_load(&unexpected_silence);
}
PUBLIC int fidelune_output_carrier_rejected(void) { return atomic_load(&carrier_rejected); }
PUBLIC void fidelune_output_reset_carrier(void) { atomic_store(&carrier_rejected, false); }

bool fidelune_output_is_blocked(void)
{
    unsigned permit = atomic_load(&allowed_epoch);
    return permit != atomic_load(&route_epoch);
}

bool fidelune_output_is_gapless(void) { return atomic_load(&gapless); }
bool fidelune_output_is_transitioning(void)
{
    unsigned ticket = atomic_load(&request);
    unsigned mode = ticket & 3;
    return mode == FIDELUNE_MUTE || mode == FIDELUNE_FADE_OUT ||
           (mode == FIDELUNE_FADE_IN && atomic_load(&acknowledged) != ticket);
}
void fidelune_output_note_unexpected_silence(void) { atomic_fetch_add(&unexpected_silence, 1); }

static void scale(void *data, unsigned count, int format, int gain)
{
    if (gain == UNIT_GAIN)
        return;
    switch (format) {
    case FIDELUNE_SAMPLE_S16:
        for (unsigned i = 0; i < count; i++)
            ((int16_t *)data)[i] = (int32_t)((int16_t *)data)[i] * gain / UNIT_GAIN;
        break;
    case FIDELUNE_SAMPLE_S32:
        for (unsigned i = 0; i < count; i++)
            ((int32_t *)data)[i] = (int64_t)((int32_t *)data)[i] * gain / UNIT_GAIN;
        break;
    case FIDELUNE_SAMPLE_FLOAT:
        for (unsigned i = 0; i < count; i++)
            ((float *)data)[i] *= (float)gain / UNIT_GAIN;
        break;
    case FIDELUNE_SAMPLE_DOUBLE:
        for (unsigned i = 0; i < count; i++)
            ((double *)data)[i] *= (double)gain / UNIT_GAIN;
        break;
    }
}

static bool carrier_detected(struct fidelune_envelope *env, void **planes,
                             unsigned plane_count, unsigned width, unsigned frames)
{
    for (unsigned i = 0; i < frames; i++) {
        unsigned marker = ((const uint32_t *)planes[0])[i * width] >> 24;
        bool same_marker = marker == 0x05 || marker == 0xFA;
        for (unsigned p = 0; p < plane_count && same_marker; p++) {
            const uint32_t *data = planes[p];
            for (unsigned channel = 0; channel < width; channel++)
                same_marker &= (data[i * width + channel] >> 24) == marker;
        }
        if (!same_marker)
            env->carrier_run = 0;
        else if (marker != env->carrier_marker)
            env->carrier_run++;
        else
            env->carrier_run = 1;
        env->carrier_marker = marker;
        if (env->carrier_run >= 8)
            return true;
    }
    return false;
}

void fidelune_output_apply(struct fidelune_envelope *env, void **planes,
                           unsigned plane_count, unsigned width, unsigned frames,
                           unsigned valid, unsigned rate, int format, bool final_block)
{
    unsigned ticket = atomic_load(&request);
    unsigned length = (rate * RAMP_MS + 999) / 1000;
    unsigned bytes = format == FIDELUNE_SAMPLE_S16 ? 2 :
                     format == FIDELUNE_SAMPLE_DOUBLE ? 8 : 4;
    unsigned stride = width * bytes;
    bool blocked = fidelune_output_is_blocked() || atomic_load(&carrier_rejected);
    if (!blocked && format == FIDELUNE_SAMPLE_S32 && rate >= 176400 && rate % 176400 == 0 &&
        carrier_detected(env, planes, plane_count, width, valid)) {
        atomic_store(&carrier_rejected, true);
        blocked = true;
    }
    unsigned mode = ticket & 3;
    if (env->request != ticket) {
        env->request = ticket;
        env->position = 0;
        env->from = mode == FIDELUNE_FADE_IN ? 0 : env->gain;
        env->to = (mode == FIDELUNE_FADE_IN || mode == FIDELUNE_UNITY) ? UNIT_GAIN : 0;
        env->gain = env->from;
    }
    if (mode == FIDELUNE_MUTE || blocked) {
        for (unsigned p = 0; p < plane_count; p++)
            memset(planes[p], 0, frames * stride);
        env->gain = 0;
        // Confirm the new device stream has rendered silence before reading the first PCM frame.
        if (mode == FIDELUNE_MUTE) {
            unsigned settle_frames = (rate * 80 + 999) / 1000;
            if (env->position < settle_frames)
                env->position += frames;
            if (env->position >= settle_frames)
                atomic_store(&acknowledged, ticket);
        }
        return;
    }
    if (valid > 0)
        atomic_fetch_add(&rendered_blocks, 1);
    if (mode == FIDELUNE_UNITY)
        env->gain = UNIT_GAIN;
    unsigned tail = final_block && valid < length ? valid : length;
    unsigned tail_start = valid - (final_block ? tail : 0);
    for (unsigned i = 0; i < valid; i++) {
        if (env->gain == UNIT_GAIN && i < tail_start && env->gain == env->to) {
            i = tail_start - 1;
            continue;
        }
        if (env->position <= length && env->gain != env->to) {
            env->gain = env->from + (env->to - env->from) * (int64_t)env->position / length;
            env->position++;
        }
        int gain = env->gain;
        if (i >= tail_start)
            gain = tail <= 1 ? 0 : gain * (int64_t)(valid - i - 1) / (tail - 1);
        for (unsigned p = 0; p < plane_count; p++)
            scale((char *)planes[p] + i * stride, width, format, gain);
    }
    if (env->gain == env->to)
        atomic_store(&acknowledged, ticket);
}
