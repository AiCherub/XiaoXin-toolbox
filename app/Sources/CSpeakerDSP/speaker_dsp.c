#include "speaker_dsp.h"

#ifndef LO_FLOOR
#define LO_FLOOR 0.7   /* low band may be turned down by at most ~3 dB before the full-band limiter helps */
#endif

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#if defined(__SSE__)
#include <xmmintrin.h>
#endif

typedef struct { double b0, b1, b2, a1, a2; } biquad;   // normalised, a0 = 1
typedef struct { double z1, z2; } bq_state;

// Everything the audio thread needs, computed off the audio thread.
typedef struct {
    int    bypass;
    int    nbands;
    biquad eq[2][TB_DSP_BANDS];
    biquad dialog;          // peaking filter on the mid signal
    int    dialog_on;
    biquad bass_lp;         // 2nd-order Butterworth low-pass for bass protection
    double bass_limit;      // linear
    double boost;           // linear
    double ceiling;         // linear
    double leveler_k;       // 0 = off
    double leveler_max_db;
    int    wide_on;
    biquad side_hp, side_lp;    // 200 Hz .. 8 kHz band of the side signal
    double side_gain;           // surround boost, linear
    double xtc_a;               // crosstalk cancellation feedback (0 = off)
    int    xtc_delay;           // samples
} coeffs;

struct tb_dsp {
    double fs;
    coeffs active;                  // audio thread only
    coeffs pending;                 // written by tb_dsp_set_params
    _Atomic unsigned seq;           // seqlock around `pending` (odd while writing)
    _Atomic int has_pending;

    bq_state eq_s[2][TB_DSP_BANDS];
    bq_state dialog_s;
    bq_state bass_s[2];
    double bass_env, bass_gain;
    double lev_rms, lev_gain_db;
    double lim_gain;
    double lo_gain;                 // low-band-first peak control
    bq_state side_hp_s, side_lp_s;
    double rms_mid, rms_side, side_g;
    double xtc_buf[64];
    int    xtc_pos;

    double att_bass, rel_bass, rel_lim, att_lo, lev_att, lev_rel, lev_smooth, wide_rms, wide_smooth;

    // Analysis ring (single producer: audio thread; single consumer: analysis thread).
    float *ring;
    int ring_size;                  // power of two
    _Atomic int analysis_on;
    _Atomic unsigned long ring_w;   // total frames written
    unsigned long ring_r;           // total frames read (consumer only)
};

static const double kPi = 3.14159265358979323846;

static biquad peaking(double fs, double f, double q, double gain_db) {
    double A = pow(10.0, gain_db / 40.0);
    double w0 = 2.0 * kPi * f / fs;
    double alpha = sin(w0) / (2.0 * q);
    double c = cos(w0);
    double a0 = 1.0 + alpha / A;
    biquad b = {
        (1.0 + alpha * A) / a0, (-2.0 * c) / a0, (1.0 - alpha * A) / a0,
        (-2.0 * c) / a0, (1.0 - alpha / A) / a0,
    };
    return b;
}

static biquad lowpass(double fs, double f, double q) {
    double w0 = 2.0 * kPi * f / fs;
    double alpha = sin(w0) / (2.0 * q);
    double c = cos(w0);
    double a0 = 1.0 + alpha;
    biquad b = {
        ((1.0 - c) / 2.0) / a0, (1.0 - c) / a0, ((1.0 - c) / 2.0) / a0,
        (-2.0 * c) / a0, (1.0 - alpha) / a0,
    };
    return b;
}

static double biquad_mag_db(const biquad *b, double fs, double hz) {
    double w = 2.0 * kPi * hz / fs;
    double cr1 = cos(w), ci1 = -sin(w), cr2 = cos(2 * w), ci2 = -sin(2 * w);
    double nr = b->b0 + b->b1 * cr1 + b->b2 * cr2, ni = b->b1 * ci1 + b->b2 * ci2;
    double dr = 1.0 + b->a1 * cr1 + b->a2 * cr2, di = b->a1 * ci1 + b->a2 * ci2;
    double num = nr * nr + ni * ni, den = dr * dr + di * di;
    return 10.0 * log10((num + 1e-30) / (den + 1e-30));
}

static inline double run(const biquad *b, bq_state *s, double x) {
    double y = b->b0 * x + s->z1;          // transposed direct form II
    s->z1 = b->b1 * x - b->a1 * y + s->z2;
    s->z2 = b->b2 * x - b->a2 * y;
    return y;
}

static biquad highpass(double fs, double f, double q) {
    double w0 = 2.0 * kPi * f / fs, alpha = sin(w0) / (2.0 * q), c = cos(w0), a0 = 1.0 + alpha;
    biquad b = { (1.0 + c) / 2.0 / a0, -(1.0 + c) / a0, (1.0 + c) / 2.0 / a0, (-2.0 * c) / a0, (1.0 - alpha) / a0 };
    return b;
}

static double tc(double fs, double ms) { return 1.0 - exp(-1.0 / (fs * ms / 1000.0)); }

// Builds the EQ cascade so its response at each band centre matches the target gains.
// Neighbouring peaking filters overlap, so the gains are refined a few times.
static void design_eq(double fs, const tb_dsp_params *p, int ch, biquad *out, int *nbands) {
    int n = 0;
    double f[TB_DSP_BANDS], target[TB_DSP_BANDS], q[TB_DSP_BANDS], g[TB_DSP_BANDS];
    for (int i = 0; i < TB_DSP_BANDS; i++) {
        double hz = p->band_hz[i];
        if (hz <= 10.0 || hz >= 0.45 * fs) continue;     // skip bands too close to Nyquist
        f[n] = hz; target[n] = p->eq_db[ch][i]; n++;
    }
    if (n < 2) {                                          // nothing sensible to design
        for (int i = 0; i < n; i++) out[i] = peaking(fs, f[i], 1.4, target[i]);
        *nbands = n;
        return;
    }
    for (int i = 0; i < n; i++) {
        double lo = i > 0 ? f[i - 1] : f[i] / (f[i + 1] / f[i]);
        double hi = i < n - 1 ? f[i + 1] : f[i] * (f[i] / f[i - 1]);
        double bw = log2(hi / lo) / 2.0;                  // octaves, from the neighbours
        if (bw < 0.2) bw = 0.2;
        double r = pow(2.0, bw);
        q[i] = sqrt(r) / (r - 1.0);
        g[i] = target[i];
    }
    for (int iter = 0; iter < 8; iter++) {
        for (int i = 0; i < n; i++) out[i] = peaking(fs, f[i], q[i], g[i]);
        for (int i = 0; i < n; i++) {
            double resp = 0;
            for (int k = 0; k < n; k++) resp += biquad_mag_db(&out[k], fs, f[i]);
            g[i] += 0.6 * (target[i] - resp);
            if (g[i] > 12) g[i] = 12;
            if (g[i] < -12) g[i] = -12;
        }
    }
    for (int i = 0; i < n; i++) out[i] = peaking(fs, f[i], q[i], g[i]);
    *nbands = n;
}

static void build(double fs, const tb_dsp_params *p, coeffs *c) {
    memset(c, 0, sizeof *c);
    c->bypass = p->bypass;
    int n0 = 0, n1 = 0;
    design_eq(fs, p, 0, c->eq[0], &n0);
    design_eq(fs, p, 1, c->eq[1], &n1);
    c->nbands = n0 < n1 ? n0 : n1;
    c->dialog_on = p->dialog_amount > 0.05f;
    c->dialog = peaking(fs, 2500.0, 0.9, 0.5 * p->dialog_amount);   // up to +5 dB at amount 10
    c->bass_lp = lowpass(fs, p->bass_xover_hz > 50 ? p->bass_xover_hz : 850.0, 0.7071);
    c->bass_limit = pow(10.0, p->bass_limit_db / 20.0);
    c->boost = pow(10.0, p->boost_db / 20.0);
    c->ceiling = pow(10.0, p->limiter_ceiling_db / 20.0);
    c->leveler_k = p->leveler_amount > 0.05f ? p->leveler_amount / 20.0 : 0.0; // 0..0.5
    c->leveler_max_db = 0.9 * p->leveler_amount;                             // up to +9 dB

    c->side_gain = pow(10.0, (p->surround_boost_db > 0 ? p->surround_boost_db : 0) / 20.0);
    double amt = p->virtualizer_amount < 0 ? 0 : p->virtualizer_amount > 1 ? 1 : p->virtualizer_amount;
    c->xtc_a = 0.3 * amt;
    // Interaural delay for speakers at +/- angle: r/c * (theta + sin theta), head radius 8.75 cm.
    double th = (p->virtualizer_angle_deg > 1 ? p->virtualizer_angle_deg : 10.0) * kPi / 180.0;
    int dly = (int)lround(fs * 0.0875 / 343.0 * (th + sin(th)));
    c->xtc_delay = dly < 1 ? 1 : dly > 63 ? 63 : dly;
    c->wide_on = c->side_gain > 1.001 || c->xtc_a > 0.001;
    c->side_hp = highpass(fs, 200.0, 0.7071);
    c->side_lp = lowpass(fs, 8000.0, 0.7071);
}

tb_dsp *tb_dsp_create(double sample_rate) {
    tb_dsp *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->fs = sample_rate > 8000 ? sample_rate : 48000;
    d->att_bass = tc(d->fs, 5);
    d->rel_bass = tc(d->fs, 150);
    d->rel_lim = tc(d->fs, 80);
    d->att_lo = tc(d->fs, 2);
    d->lev_att = tc(d->fs, 60);
    d->lev_rel = tc(d->fs, 600);
    d->lev_smooth = tc(d->fs, 150);
    d->wide_rms = tc(d->fs, 120);
    d->wide_smooth = tc(d->fs, 200);
    d->side_g = 1;
    d->bass_gain = 1; d->lim_gain = 1; d->lo_gain = 1;
    d->lev_rms = 1e-6;
    d->active.bypass = 1;
    atomic_init(&d->seq, 0);
    atomic_init(&d->has_pending, 0);
    d->ring_size = 1 << 18;                                       // 262144 frames, ~5.4 s at 48 kHz
    d->ring = calloc((size_t)d->ring_size, sizeof(float));
    atomic_init(&d->analysis_on, 0);
    atomic_init(&d->ring_w, 0);
    if (!d->ring) { free(d); return NULL; }
    return d;
}

void tb_dsp_destroy(tb_dsp *d) { if (d) { free(d->ring); free(d); } }

void tb_dsp_set_analysis(tb_dsp *d, int on) {
    if (on && !atomic_load(&d->analysis_on)) d->ring_r = atomic_load(&d->ring_w);   // start fresh
    atomic_store_explicit(&d->analysis_on, on ? 1 : 0, memory_order_release);
}

int tb_dsp_read_analysis(tb_dsp *d, float *out, int max_frames) {
    unsigned long w = atomic_load_explicit(&d->ring_w, memory_order_acquire);
    unsigned long avail = w - d->ring_r;
    if (avail > (unsigned long)(d->ring_size / 2)) d->ring_r = w - (unsigned long)(d->ring_size / 2);   // fell behind
    int n = 0;
    while (d->ring_r < w && n < max_frames) out[n++] = d->ring[d->ring_r++ & (unsigned long)(d->ring_size - 1)];
    return n;
}

void tb_dsp_set_params(tb_dsp *d, const tb_dsp_params *p) {
    coeffs c;
    build(d->fs, p, &c);
    atomic_fetch_add_explicit(&d->seq, 1, memory_order_acq_rel);    // odd: writing
    d->pending = c;
    atomic_fetch_add_explicit(&d->seq, 1, memory_order_acq_rel);    // even: done
    atomic_store_explicit(&d->has_pending, 1, memory_order_release);
}

static void take_pending(tb_dsp *d) {
    if (!atomic_load_explicit(&d->has_pending, memory_order_acquire)) return;
    unsigned s1 = atomic_load_explicit(&d->seq, memory_order_acquire);
    if (s1 & 1) return;                                   // writer busy, try next block
    coeffs c = d->pending;
    unsigned s2 = atomic_load_explicit(&d->seq, memory_order_acquire);
    if (s1 != s2) return;
    int was_bypass = d->active.bypass;
    d->active = c;
    atomic_store_explicit(&d->has_pending, 0, memory_order_release);
    if (was_bypass && !c.bypass) {                        // start clean
        memset(d->eq_s, 0, sizeof d->eq_s);
        memset(&d->dialog_s, 0, sizeof d->dialog_s);
        memset(d->bass_s, 0, sizeof d->bass_s);
        d->bass_env = 0; d->bass_gain = 1; d->lim_gain = 1; d->lo_gain = 1; d->lev_gain_db = 0;
        memset(&d->side_hp_s, 0, sizeof d->side_hp_s); memset(&d->side_lp_s, 0, sizeof d->side_lp_s);
        memset(d->xtc_buf, 0, sizeof d->xtc_buf); d->rms_mid = d->rms_side = 0; d->side_g = 1;
    }
}

/// Gain (0…1) for the low band so that |g·lo + hi| stays within `ceiling`.
static double lo_gain_needed(double lo, double hi, double ceiling) {
    double x = lo + hi;
    if (fabs(x) <= ceiling || lo == 0.0) return 1.0;
    double target = x > 0 ? ceiling : -ceiling;
    double g = (target - hi) / lo;
    return g < 0 ? 0 : g > 1 ? 1 : g;
}

void tb_dsp_process(tb_dsp *d, const float *inL, const float *inR, int in_stride,
                    float *outL, float *outR, int out_stride, int frames) {
#if defined(__SSE__)
    unsigned csr = _mm_getcsr();
    _mm_setcsr(csr | 0x8040);                             // flush denormals to zero
#endif
    take_pending(d);
    const coeffs *c = &d->active;

    if (atomic_load_explicit(&d->analysis_on, memory_order_relaxed)) {
        unsigned long w = atomic_load_explicit(&d->ring_w, memory_order_relaxed);
        unsigned long mask = (unsigned long)(d->ring_size - 1);
        for (int i = 0; i < frames; i++)
            d->ring[(w + (unsigned long)i) & mask] = 0.5f * (inL[i * in_stride] + inR[i * in_stride]);
        atomic_store_explicit(&d->ring_w, w + (unsigned long)frames, memory_order_release);
    }

    if (c->bypass) {
        for (int i = 0; i < frames; i++) {
            float l = inL[i * in_stride], r = inR[i * in_stride];
            outL[i * out_stride] = l; outR[i * out_stride] = r;
        }
#if defined(__SSE__)
        _mm_setcsr(csr);
#endif
        return;
    }

    const int nb = c->nbands;
    for (int i = 0; i < frames; i++) {
        double l = inL[i * in_stride], r = inR[i * in_stride];

        // Volume leveler: slow RMS follower pulls quiet passages up, loud ones slightly down.
        if (c->leveler_k > 0) {
            double m = 0.5 * (l * l + r * r);
            double a = m > d->lev_rms ? d->lev_att : d->lev_rel;
            d->lev_rms += a * (m - d->lev_rms);
            double level_db = 10.0 * log10(d->lev_rms + 1e-12);
            double want = 0;
            if (level_db > -60.0) {
                want = (-20.0 - level_db) * c->leveler_k;
                if (want > c->leveler_max_db) want = c->leveler_max_db;
                if (want < -6.0) want = -6.0;
            }
            d->lev_gain_db += d->lev_smooth * (want - d->lev_gain_db);
            double g = pow(10.0, d->lev_gain_db / 20.0);
            l *= g; r *= g;
        }

        // Speaker EQ (the Dolby "audio optimizer" curve).
        for (int b = 0; b < nb; b++) {
            l = run(&c->eq[0][b], &d->eq_s[0][b], l);
            r = run(&c->eq[1][b], &d->eq_s[1][b], r);
        }

        // Dialog enhancer: lift the centre (mid) signal around 2.5 kHz.
        if (c->dialog_on) {
            double mid = 0.5 * (l + r), side = 0.5 * (l - r);
            mid = run(&c->dialog, &d->dialog_s, mid);
            l = mid + side; r = mid - side;
        }

        // Wider soundstage: boost the side band (surround boost, with a "surround compressor" that
        // never lets it get louder than the centre), then a recursive crosstalk canceller on it so
        // the stereo image spreads beyond the two closely spaced speakers. Mono input: side = 0,
        // nothing changes.
        if (c->wide_on) {
            double mid = 0.5 * (l + r), side = 0.5 * (l - r);
            double band = run(&c->side_lp, &d->side_lp_s, run(&c->side_hp, &d->side_hp_s, side));
            d->rms_mid += d->wide_rms * (mid * mid - d->rms_mid);
            d->rms_side += d->wide_rms * (band * band - d->rms_side);
            double cap = sqrt((d->rms_mid + 1e-10) / (d->rms_side + 1e-10));
            double want = c->side_gain < cap ? c->side_gain : cap;
            if (want < 1.0) want = 1.0;
            d->side_g += d->wide_smooth * (want - d->side_g);
            double y = band * d->side_g;
            if (c->xtc_a > 0) {
                y += c->xtc_a * d->xtc_buf[(d->xtc_pos - c->xtc_delay + 64) & 63];
                d->xtc_buf[d->xtc_pos] = y;
                d->xtc_pos = (d->xtc_pos + 1) & 63;
            }
            side = (side - band) + y;
            l = mid + side; r = mid - side;
        }

        l *= c->boost; r *= c->boost;

        // Bass protection: split off the low band and keep it under its ceiling.
        double lowL = run(&c->bass_lp, &d->bass_s[0], l);
        double lowR = run(&c->bass_lp, &d->bass_s[1], r);
        double pk = fabs(lowL) > fabs(lowR) ? fabs(lowL) : fabs(lowR);
        d->bass_env += (pk > d->bass_env ? d->att_bass : d->rel_bass) * (pk - d->bass_env);
        double want = d->bass_env > c->bass_limit ? c->bass_limit / d->bass_env : 1.0;
        d->bass_gain += (want < d->bass_gain ? d->att_bass : d->rel_bass) * (want - d->bass_gain);
        double loL = lowL * d->bass_gain, loR = lowR * d->bass_gain;
        double hiL = l - lowL, hiR = r - lowR;

        // Low-band-first peak control, like Dolby's per-band regulator: when the mix would go
        // over the ceiling, turn the low band (below bass_xover_hz) down first, so loud bass
        // (timpani, low brass) doesn't pull the treble down with it.
        // The low band is turned down by at most LO_FLOOR (so loud passages keep their bass) and
        // ramps over ~2 ms instead of jumping; the full-band limiter below shares any remaining excess.
        double want_lo = lo_gain_needed(loL, hiL, c->ceiling);
        double want_lo_r = lo_gain_needed(loR, hiR, c->ceiling);
        if (want_lo_r < want_lo) want_lo = want_lo_r;
        if (want_lo < LO_FLOOR) want_lo = LO_FLOOR;
        if (want_lo < d->lo_gain) d->lo_gain += d->att_lo * (want_lo - d->lo_gain);
        else d->lo_gain += d->rel_lim * (1.0 - d->lo_gain);
        l = hiL + loL * d->lo_gain;
        r = hiR + loR * d->lo_gain;

        // Full-band peak limiter: only acts when the upper band alone is over the ceiling
        // (instant attack, smooth release), then a safety clip.
        double peak = fabs(l) > fabs(r) ? fabs(l) : fabs(r);
        if (peak * d->lim_gain > c->ceiling) d->lim_gain = c->ceiling / peak;
        else d->lim_gain += d->rel_lim * (1.0 - d->lim_gain);
        l *= d->lim_gain; r *= d->lim_gain;
        if (l > 1.0) l = 1.0; else if (l < -1.0) l = -1.0;
        if (r > 1.0) r = 1.0; else if (r < -1.0) r = -1.0;

        outL[i * out_stride] = (float)l;
        outR[i * out_stride] = (float)r;
    }
#if defined(__SSE__)
    _mm_setcsr(csr);
#endif
}

double tb_dsp_eq_response_db(tb_dsp *d, int channel, double hz) {
    const coeffs *c = &d->pending;   // UI helper: reads the latest settings (not realtime)
    double s = 0;
    for (int b = 0; b < c->nbands; b++) s += biquad_mag_db(&c->eq[channel & 1][b], d->fs, hz);
    return s;
}
