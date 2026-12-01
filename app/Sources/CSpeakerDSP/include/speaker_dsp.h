// Speaker DSP for the ThinkBook 16p G4 internal speakers.
// Rebuilds the parts of the Windows Dolby tuning that are plain data (docs/vantage-more-features.md):
// 20-band speaker EQ, loudness boost, bass protection, plus simple stand-ins for the
// Dolby volume leveler and dialog enhancer, and a final peak limiter.
//
// tb_dsp_process() is realtime-safe (no locks, no allocation). tb_dsp_set_params() may be
// called from any other thread; the new settings are picked up at the next block.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define TB_DSP_BANDS 20

typedef struct {
    int   bypass;                         // 1 = copy input to output untouched
    float band_hz[TB_DSP_BANDS];          // band centre frequencies
    float eq_db[2][TB_DSP_BANDS];         // target gain per band, left / right
    float boost_db;                       // loudness boost before the limiter ("volmax")
    float bass_limit_db;                  // ceiling for the band below bass_xover_hz (dBFS)
    float bass_xover_hz;                  // bass protection crossover
    float leveler_amount;                 // 0 (off) .. 10
    float dialog_amount;                  // 0 (off) .. 10
    float limiter_ceiling_db;             // final peak ceiling (dBFS), e.g. -1
    // Wider soundstage, our stand-in for Dolby's surround decoder + surround boost + partial
    // virtualizer. Works only on the side (L-R) signal between 200 Hz and 8 kHz, so centred
    // sound (voices, bass) is untouched. All zero = off.
    float surround_boost_db;              // extra level for the side band (Dolby surround-boost), capped so side <= centre
    float virtualizer_amount;             // 0..1 crosstalk-cancellation strength on the side band
    float virtualizer_angle_deg;          // speaker angle used for the crosstalk delay (Dolby tuning: 10)
} tb_dsp_params;

typedef struct tb_dsp tb_dsp;

tb_dsp *tb_dsp_create(double sample_rate);
void    tb_dsp_destroy(tb_dsp *d);
void    tb_dsp_set_params(tb_dsp *d, const tb_dsp_params *p);

// Reads `frames` stereo frames from inL/inR (sample stride in_stride floats) and writes
// outL/outR (stride out_stride). In and out may alias.
void tb_dsp_process(tb_dsp *d, const float *inL, const float *inR, int in_stride,
                    float *outL, float *outR, int out_stride, int frames);

// Content analysis tap (for the adaptive Dynamic mode). While on, tb_dsp_process() also copies
// a mono mix of its INPUT into a lock-free ring buffer (about 4 s). One other thread may read
// it with tb_dsp_read_analysis(), which returns the samples written since its last call (if it
// fell behind, only the newest are returned). Realtime-safe on the audio side.
void tb_dsp_set_analysis(tb_dsp *d, int on);
int  tb_dsp_read_analysis(tb_dsp *d, float *out, int max_frames);

// Magnitude response of the current EQ cascade in dB at `hz` (channel 0/1), for the UI.
double tb_dsp_eq_response_db(tb_dsp *d, int channel, double hz);

#ifdef __cplusplus
}
#endif
