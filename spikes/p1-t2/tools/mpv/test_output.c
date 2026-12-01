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
    fidelune_output_allow_route(epoch);
    uint32_t up = fidelune_output_request(FIDELUNE_FADE_IN);
    fidelune_output_apply(&env, planes, 1, 2, 32, 0, rate, FIDELUNE_SAMPLE_S32, false);
    assert(!fidelune_output_acknowledged(up));
    fidelune_output_apply(&env, planes, 1, 2, FRAMES, FRAMES, rate, FIDELUNE_SAMPLE_S32, false);
    assert(output[0] == 0 && output[1] == 0);
    assert(memcmp(output + 2 * window, reference + 2 * window, sizeof(output) - 8 * window) == 0);
    assert(fidelune_output_acknowledged(up));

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

int main(void)
{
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
