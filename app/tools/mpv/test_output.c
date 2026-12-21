#define FIDELUNE_RENDER
#include "fidelune_output.h"

#include <assert.h>
#include <limits.h>
#include <string.h>

static void test_rate(unsigned rate)
{
    enum { FRAMES = 4096 };
    int32_t output[FRAMES * 2];
    int32_t reference[FRAMES * 2];
    for (unsigned i = 0; i < FRAMES; i++) {
        reference[i * 2] = INT32_MAX - (int)i;
        reference[i * 2 + 1] = INT32_MIN + (int)i;
    }
    memcpy(output, reference, sizeof(output));
    void *planes[] = {output};
    struct fidelune_envelope env = {0};
    unsigned window = (rate * 8 + 999) / 1000;
    uint32_t epoch = fidelune_output_route_epoch();
    fidelune_output_invalidate_route();
    epoch = fidelune_output_route_epoch();
    uint32_t mute = fidelune_output_request(FIDELUNE_MUTE);
    unsigned settle = (rate * 80 + 999) / 1000;
    unsigned blocks = fidelune_output_rendered_blocks();
    unsigned seen = 0;
    while (seen < settle) {
        memcpy(output, reference, sizeof(output));
        assert(!fidelune_output_acknowledged(mute));
        fidelune_output_apply(&env, planes, 1, 2, 128, 0, rate, FIDELUNE_SAMPLE_S32, false);
        for (unsigned i = 0; i < 256; i++) assert(output[i] == 0);
        seen += 128;
    }
    assert(fidelune_output_acknowledged(mute));
    assert(fidelune_output_is_blocked());
    memcpy(output, reference, sizeof(output));
    fidelune_output_allow_route(epoch);
    uint32_t up = fidelune_output_request(FIDELUNE_FADE_IN);
    fidelune_output_apply(&env, planes, 1, 2, 32, 0, rate, FIDELUNE_SAMPLE_S32, false);
    assert(!fidelune_output_acknowledged(up));
    assert(fidelune_output_rendered_blocks() == blocks);
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, false);
    assert(output[0] == 0 && output[1] == 0);
    assert(memcmp(output + 2 * window, reference + 2 * window, sizeof(output) - 8 * window) == 0);
    assert(fidelune_output_acknowledged(up));
    assert(fidelune_output_rendered_blocks() == blocks + 1);

    memcpy(output, reference, sizeof(output));
    fidelune_output_allow_gapless(1);
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, false);
    assert(memcmp(output, reference, sizeof(output)) == 0);

    uint32_t down = fidelune_output_request(FIDELUNE_FADE_OUT);
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, false);
    assert(output[0] == reference[0] && output[1] == reference[1]);
    for (unsigned i = 2 * window; i < FRAMES * 2; i++) assert(output[i] == 0);
    assert(fidelune_output_acknowledged(down));

    memcpy(output, reference, sizeof(output));
    fidelune_output_invalidate_route();
    fidelune_output_allow_route(epoch);
    fidelune_output_request(FIDELUNE_UNITY);
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, false);
    for (unsigned i = 0; i < FRAMES * 2; i++) assert(output[i] == 0);

    memcpy(output, reference, sizeof(output));
    fidelune_output_allow_route(fidelune_output_route_epoch());
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, true);
    assert(output[(FRAMES - 1) * 2] == 0 && output[(FRAMES - 1) * 2 + 1] == 0);
    assert(memcmp(output, reference, 8 * (FRAMES - window)) == 0);
}

static void test_cross_format_restart(void)
{
    int16_t tail[512];
    int32_t head[2048];
    void *planes[] = {tail};
    struct fidelune_envelope old = {0}, fresh = {0};
    fidelune_output_allow_route(fidelune_output_route_epoch());
    fidelune_output_request(FIDELUNE_UNITY);
    for (unsigned i = 0; i < 512; i++) tail[i] = 16384;
    fidelune_output_apply(&old, planes, 1, 1, 512, 512, 44100, FIDELUNE_SAMPLE_S16, true);
    assert(tail[0] == 16384 && tail[511] == 0);

    fidelune_output_invalidate_route();
    uint32_t mute = fidelune_output_request(FIDELUNE_MUTE);
    planes[0] = head;
    for (unsigned i = 0; i < 15; i++)
        fidelune_output_apply(&fresh, planes, 1, 2, 1024, 0, 192000, FIDELUNE_SAMPLE_S32, false);
    assert(fidelune_output_acknowledged(mute) && fidelune_output_is_blocked());
    fidelune_output_allow_route(fidelune_output_route_epoch());
    uint32_t up = fidelune_output_request(FIDELUNE_FADE_IN);
    for (unsigned block = 0; block < 2; block++) {
        for (unsigned i = 0; i < 2048; i++) head[i] = 1 << 24;
        fidelune_output_apply(&fresh, planes, 1, 2, 1024, 1024, 192000, FIDELUNE_SAMPLE_S32, false);
        if (!block) assert(head[0] == 0 && head[1] == 0 && !fidelune_output_acknowledged(up));
        for (unsigned i = 2; i < 2048; i += 2)
            assert(head[i] >= head[i-2] && head[i] == head[i+1]);
    }
    assert(head[2047] == (1 << 24) && fidelune_output_acknowledged(up));
}

int main(void)
{
    test_cross_format_restart();
    const unsigned rates[] = {44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000};
    for (unsigned i = 0; i < sizeof(rates) / sizeof(rates[0]); i++) test_rate(rates[i]);
    uint32_t carrier[16];
    for (unsigned i = 0; i < 8; i++)
        carrier[i * 2] = carrier[i * 2 + 1] = (i & 1) ? 0xFA696900 : 0x05696900;
    struct fidelune_envelope env = {0};
    void *planes[] = {carrier};
    fidelune_output_apply(&env, planes, 1, 2, 8, 8, 176400, FIDELUNE_SAMPLE_S32, false);
    assert(fidelune_output_carrier_rejected());
    for (unsigned i = 0; i < 16; i++) assert(carrier[i] == 0);
    fidelune_output_reset_carrier();
    assert(!fidelune_output_carrier_rejected());
    return 0;
}
