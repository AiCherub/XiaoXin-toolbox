// Offline checks for the speaker DSP. Built and run by CI:
//   cc -O2 -I app/Sources/CSpeakerDSP/include app/Sources/CSpeakerDSP/speaker_dsp.c app/Tests/dsp_test.c -lm -o dsp_test && ./dsp_test
#include "speaker_dsp.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static const float kFreqs[TB_DSP_BANDS] = {47, 141, 234, 328, 469, 656, 844, 1031, 1313, 1688,
                                           2250, 3000, 3750, 4688, 5813, 7125, 9000, 11250, 13875, 19688};
static const float kDynamic[TB_DSP_BANDS] = {0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2};
static int failures = 0;

#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL: " __VA_ARGS__); printf("\n"); } \
                              else { printf("ok:   " __VA_ARGS__); printf("\n"); } } while (0)

static tb_dsp_params params(double boost, int bypass) {
    tb_dsp_params p = {0};
    p.bypass = bypass;
    for (int i = 0; i < TB_DSP_BANDS; i++) { p.band_hz[i] = kFreqs[i]; p.eq_db[0][i] = p.eq_db[1][i] = kDynamic[i]; }
    p.boost_db = (float)boost;
    p.bass_limit_db = -6;
    p.bass_xover_hz = 850;
    p.limiter_ceiling_db = -1;
    return p;
}

// Steady-state gain (dB) for a sine at `hz` and amplitude `amp`.
static double sine_gain_db(tb_dsp *d, double fs, double hz, double amp) {
    const int n = (int)fs; // 1 s
    float *x = malloc(sizeof(float) * 2 * n);
    for (int i = 0; i < n; i++) x[2 * i] = x[2 * i + 1] = (float)(amp * sin(2 * M_PI * hz * i / fs));
    tb_dsp_process(d, x, x + 1, 2, x, x + 1, 2, n);
    double in = 0, out = 0;
    for (int i = n / 2; i < n; i++) { double s = amp * sin(2 * M_PI * hz * i / fs); in += s * s; out += x[2 * i] * (double)x[2 * i]; }
    free(x);
    return 10 * log10(out / in);
}

int main(void) {
    const double fs = 48000;

    // 1. Bypass is bit-exact.
    tb_dsp *d = tb_dsp_create(fs);
    tb_dsp_params p = params(0, 1);
    tb_dsp_set_params(d, &p);
    float buf[64], ref[64];
    for (int i = 0; i < 64; i++) buf[i] = ref[i] = (float)sin(i * 0.3) * 0.5f;
    tb_dsp_process(d, buf, buf + 1, 2, buf, buf + 1, 2, 32);
    int same = 1; for (int i = 0; i < 64; i++) same &= buf[i] == ref[i];
    CHECK(same, "bypass leaves audio untouched");
    tb_dsp_destroy(d);

    // 2. Quiet sines follow the EQ curve (no boost, far below limiter and bass ceiling).
    int bands[] = {1, 4, 8, 12, 15, 17};
    for (unsigned k = 0; k < sizeof bands / sizeof *bands; k++) {
        d = tb_dsp_create(fs);
        p = params(0, 0);
        tb_dsp_set_params(d, &p);
        int b = bands[k];
        double g = sine_gain_db(d, fs, kFreqs[b], 0.01);
        CHECK(fabs(g - kDynamic[b]) < 0.3, "%5.0f Hz gain %+.2f dB (target %+.1f)", kFreqs[b], g, kDynamic[b]);
        tb_dsp_destroy(d);
    }

    // 3. Loudness boost applies when there is headroom.
    d = tb_dsp_create(fs);
    p = params(4, 0);
    tb_dsp_set_params(d, &p);
    double g = sine_gain_db(d, fs, 2250, 0.01);
    CHECK(fabs(g - 4.0) < 0.3, "boost +4 dB at 2250 Hz gives %+.2f dB", g);
    tb_dsp_destroy(d);

    // 4. Full-scale input never exceeds the -1 dBFS ceiling, and bass is held down.
    double ceiling = pow(10, -1 / 20.0);
    for (double hz = 60; hz < 16000; hz *= 2.3) {
        d = tb_dsp_create(fs);
        p = params(6, 0);
        tb_dsp_set_params(d, &p);
        const int n = 24000;
        float *x = malloc(sizeof(float) * 2 * n);
        for (int i = 0; i < n; i++) x[2 * i] = x[2 * i + 1] = (float)sin(2 * M_PI * hz * i / fs);
        tb_dsp_process(d, x, x + 1, 2, x, x + 1, 2, n);
        double peak = 0; int finite = 1;
        for (int i = n / 4; i < 2 * n; i++) { if (!isfinite(x[i])) finite = 0; if (fabs(x[i]) > peak) peak = fabs(x[i]); }
        CHECK(finite && peak <= ceiling + 0.02, "%5.0f Hz full scale +6 dB boost -> peak %.3f (ceiling %.3f)", hz, peak, ceiling);
        free(x);
        tb_dsp_destroy(d);
    }

    // 5. Silence after loud audio stays finite and decays (no denormal blow-up).
    d = tb_dsp_create(fs);
    p = params(4, 0); p.leveler_amount = 5; p.dialog_amount = 5;
    tb_dsp_set_params(d, &p);
    float *x = calloc(2 * 96000, sizeof(float));
    for (int i = 0; i < 4800; i++) x[2 * i] = x[2 * i + 1] = (float)sin(i * 0.05);
    tb_dsp_process(d, x, x + 1, 2, x, x + 1, 2, 96000);
    int finite = 1; for (int i = 0; i < 2 * 96000; i++) finite &= isfinite(x[i]);
    CHECK(finite && fabs(x[2 * 95999]) < 1e-6, "silence after audio decays to zero (%g)", x[2 * 95999]);
    free(x);
    tb_dsp_destroy(d);

    printf(failures ? "\n%d check(s) failed\n" : "\nall DSP checks passed\n", failures);
    return failures ? 1 : 0;
}
