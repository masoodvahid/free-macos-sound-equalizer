#include "EQDSP.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

typedef struct {
    double b0, b1, b2, a1, a2;
} Biquad;

typedef struct {
    int32_t bandCount;
    uint8_t enabled[EQ_MAX_BANDS];
    Biquad bands[EQ_MAX_BANDS];
    float preamp; // linear
    float width;  // stereo width: 1 = unchanged, >1 = wider (mid/side)
} Params;

struct EQEngine {
    // Writer (main thread) side — seqlock protected.
    _Atomic uint32_t seq;
    Params shared;

    // Audio thread only.
    uint32_t lastSeq;
    Params active;
    double state[EQ_MAX_CHANNELS][EQ_MAX_BANDS][2];

    _Atomic uint32_t inputOffset;
    _Atomic int resetRequested;

    // Metering / analysis (written by the audio thread, read by the UI).
    float analysis[EQ_ANALYSIS_SIZE];
    _Atomic uint32_t analysisWrite;
    _Atomic uint32_t peakBits[2]; // positive floats stored as bits: integer order == float order
    _Atomic uint32_t rmsBits[2];
};

static inline uint32_t float_bits(float v) { uint32_t u; memcpy(&u, &v, sizeof u); return u; }
static inline float bits_float(uint32_t u) { float v; memcpy(&v, &u, sizeof v); return v; }

static inline void atomic_max_float(_Atomic uint32_t *slot, float value) {
    const uint32_t next = float_bits(value);
    uint32_t current = atomic_load_explicit(slot, memory_order_relaxed);
    while (next > current &&
           !atomic_compare_exchange_weak_explicit(slot, &current, next, memory_order_relaxed, memory_order_relaxed)) {
    }
}

// MARK: - Coefficients (RBJ Audio EQ Cookbook, peaking EQ)

static Biquad peaking(double freq, double gainDb, double q, double sampleRate) {
    const double A = pow(10.0, gainDb / 40.0);
    const double w0 = 2.0 * M_PI * freq / sampleRate;
    const double cw = cos(w0);
    const double alpha = sin(w0) / (2.0 * q);

    const double a0 = 1.0 + alpha / A;
    Biquad c;
    c.b0 = (1.0 + alpha * A) / a0;
    c.b1 = (-2.0 * cw) / a0;
    c.b2 = (1.0 - alpha * A) / a0;
    c.a1 = (-2.0 * cw) / a0;
    c.a2 = (1.0 - alpha / A) / a0;
    return c;
}

// MARK: - Lifecycle

EQEngine *eq_engine_create(void) {
    EQEngine *e = calloc(1, sizeof(EQEngine));
    if (!e) return NULL;
    atomic_init(&e->seq, 0);
    atomic_init(&e->inputOffset, 0);
    atomic_init(&e->resetRequested, 0);
    atomic_init(&e->analysisWrite, 0);
    for (int i = 0; i < 2; i++) {
        atomic_init(&e->peakBits[i], 0);
        atomic_init(&e->rmsBits[i], 0);
    }
    e->shared.preamp = 1.0f;
    e->active.preamp = 1.0f;
    e->shared.width = 1.0f;
    e->active.width = 1.0f;
    e->lastSeq = 0;
    return e;
}

void eq_engine_destroy(EQEngine *engine) {
    free(engine);
}

// MARK: - Parameter hand-over (single writer, lock-free reader)

void eq_engine_set_params(EQEngine *e,
                          const float *freqsHz,
                          const float *gainsDb,
                          int32_t bandCount,
                          float q,
                          float preampDb,
                          float stereoWidth,
                          double sampleRate) {
    if (!e) return;
    if (bandCount < 0) bandCount = 0;
    if (bandCount > EQ_MAX_BANDS) bandCount = EQ_MAX_BANDS;
    if (!(sampleRate > 0.0)) sampleRate = 48000.0;
    if (!(q > 0.05f)) q = 1.41f;

    Params p;
    memset(&p, 0, sizeof(p));
    p.bandCount = bandCount;
    p.preamp = powf(10.0f, preampDb / 20.0f);
    p.width = (stereoWidth >= 0.0f && stereoWidth <= 3.0f) ? stereoWidth : 1.0f;

    for (int32_t i = 0; i < bandCount; i++) {
        const double f = freqsHz ? freqsHz[i] : 0.0;
        const double g = gainsDb ? gainsDb[i] : 0.0;
        // Skip bands that are flat or too close to Nyquist to be stable/meaningful.
        if (fabs(g) < 0.05 || f <= 0.0 || f >= sampleRate * 0.47) {
            p.enabled[i] = 0;
            continue;
        }
        p.enabled[i] = 1;
        p.bands[i] = peaking(f, g, q, sampleRate);
    }

    const uint32_t s = atomic_load_explicit(&e->seq, memory_order_relaxed);
    atomic_store_explicit(&e->seq, s + 1, memory_order_relaxed); // odd = write in progress
    atomic_thread_fence(memory_order_release);
    e->shared = p;
    atomic_store_explicit(&e->seq, s + 2, memory_order_release);
}

void eq_engine_set_input_channel_offset(EQEngine *e, uint32_t offset) {
    if (e) atomic_store_explicit(&e->inputOffset, offset, memory_order_relaxed);
}

void eq_engine_reset_state(EQEngine *e) {
    if (e) atomic_store_explicit(&e->resetRequested, 1, memory_order_release);
}

static void pull_params(EQEngine *e) {
    const uint32_t s1 = atomic_load_explicit(&e->seq, memory_order_acquire);
    if (s1 == e->lastSeq || (s1 & 1u)) return; // nothing new, or writer busy: keep old params

    Params tmp = e->shared;
    atomic_thread_fence(memory_order_acquire);
    const uint32_t s2 = atomic_load_explicit(&e->seq, memory_order_relaxed);
    if (s1 != s2) return; // torn read, retry next callback

    // Clear history of bands that were switched off, so re-enabling them starts clean.
    for (int32_t b = 0; b < EQ_MAX_BANDS; b++) {
        if (!tmp.enabled[b]) {
            for (int c = 0; c < EQ_MAX_CHANNELS; c++) {
                e->state[c][b][0] = 0.0;
                e->state[c][b][1] = 0.0;
            }
        }
    }
    e->active = tmp;
    e->lastSeq = s1;
}

// MARK: - Processing

static inline float process_sample(const Params *p, double (*z)[2], double x) {
    x *= p->preamp;
    for (int32_t b = 0; b < p->bandCount; b++) {
        if (!p->enabled[b]) continue;
        const Biquad *c = &p->bands[b];
        // Transposed Direct Form II
        const double y = c->b0 * x + z[b][0];
        z[b][0] = c->b1 * x - c->a1 * y + z[b][1];
        z[b][1] = c->b2 * x - c->a2 * y;
        x = y;
    }
    // Soft limiter: transparent below 0.85, then bends smoothly towards ±1 instead of hard clipping.
    const double knee = 0.85;
    const double a = fabs(x);
    if (a > knee) {
        const double y = knee + (1.0 - knee) * tanh((a - knee) / (1.0 - knee));
        x = copysign(y, x);
    }
    return (float)x;
}

void eq_engine_process(EQEngine *e,
                       const float *const *input,
                       const uint32_t *inputStride,
                       uint32_t inputChannels,
                       float *const *output,
                       const uint32_t *outputStride,
                       uint32_t outputChannels,
                       uint32_t frames) {
    if (!e || !output || frames == 0) return;

    pull_params(e);
    if (atomic_exchange_explicit(&e->resetRequested, 0, memory_order_acq_rel)) {
        memset(e->state, 0, sizeof(e->state));
    }

    if (inputChannels > EQ_MAX_CHANNELS) inputChannels = EQ_MAX_CHANNELS;
    if (outputChannels > EQ_MAX_CHANNELS) outputChannels = EQ_MAX_CHANNELS;
    const Params *p = &e->active;

    // Stereo source into a mono device: mix down.
    const int mixdown = (outputChannels == 1 && inputChannels >= 2);

    for (uint32_t o = 0; o < outputChannels; o++) {
        float *dst = output[o];
        const uint32_t ds = outputStride[o];
        if (!dst) continue;

        int srcIndex = -1;
        if (inputChannels > 0) {
            if (o < inputChannels) srcIndex = (int)o;
            else if (inputChannels == 1) srcIndex = 0; // mono source → every speaker
        }

        if (srcIndex < 0) { // extra output channels (e.g. surround) stay silent
            for (uint32_t f = 0; f < frames; f++) dst[f * ds] = 0.0f;
            continue;
        }

        double (*z)[2] = e->state[o];
        const int widen = !mixdown && inputChannels >= 2 && o < 2 && fabsf(p->width - 1.0f) > 0.001f;
        if (widen) {
            // Mid/side stereo widening: keep the centre (voice) intact, scale the side signal.
            const float *l = input[0], *r = input[1];
            const uint32_t ls = inputStride[0], rs = inputStride[1];
            const double sideSign = (o == 0) ? 1.0 : -1.0;
            const double w = p->width;
            for (uint32_t f = 0; f < frames; f++) {
                const double lv = l[f * ls], rv = r[f * rs];
                const double mid = 0.5 * (lv + rv), side = 0.5 * (lv - rv);
                dst[f * ds] = process_sample(p, z, mid + sideSign * side * w);
            }
        } else if (mixdown) {
            const float *l = input[0], *r = input[1];
            const uint32_t ls = inputStride[0], rs = inputStride[1];
            for (uint32_t f = 0; f < frames; f++) {
                dst[f * ds] = process_sample(p, z, 0.5 * ((double)l[f * ls] + (double)r[f * rs]));
            }
        } else {
            const float *src = input[srcIndex];
            const uint32_t ss = inputStride[srcIndex];
            for (uint32_t f = 0; f < frames; f++) {
                dst[f * ds] = process_sample(p, z, (double)src[f * ss]);
            }
        }
    }

    // Metering + analyzer feed (post-EQ, what the speakers actually get).
    if (outputChannels > 0 && output[0]) {
        const int stereo = outputChannels >= 2 && output[1];
        const float *l = output[0];
        const float *r = stereo ? output[1] : output[0];
        const uint32_t ls = outputStride[0];
        const uint32_t rs = stereo ? outputStride[1] : outputStride[0];

        float peakL = 0.0f, peakR = 0.0f;
        double sumL = 0.0, sumR = 0.0;
        uint32_t w = atomic_load_explicit(&e->analysisWrite, memory_order_relaxed);
        for (uint32_t f = 0; f < frames; f++) {
            const float a = l[f * ls], b = r[f * rs];
            const float aa = fabsf(a), bb = fabsf(b);
            if (aa > peakL) peakL = aa;
            if (bb > peakR) peakR = bb;
            sumL += (double)a * a;
            sumR += (double)b * b;
            e->analysis[w & (EQ_ANALYSIS_SIZE - 1)] = 0.5f * (a + b);
            w++;
        }
        atomic_store_explicit(&e->analysisWrite, w, memory_order_release);
        atomic_max_float(&e->peakBits[0], peakL);
        atomic_max_float(&e->peakBits[1], peakR);
        atomic_store_explicit(&e->rmsBits[0], float_bits((float)sqrt(sumL / frames)), memory_order_relaxed);
        atomic_store_explicit(&e->rmsBits[1], float_bits((float)sqrt(sumR / frames)), memory_order_relaxed);
    }
}

uint32_t eq_engine_copy_analysis(EQEngine *e, float *dst, uint32_t count) {
    if (!e) return 0;
    const uint32_t w = atomic_load_explicit(&e->analysisWrite, memory_order_acquire);
    if (!dst) return w;
    if (count > EQ_ANALYSIS_SIZE) count = EQ_ANALYSIS_SIZE;
    const uint32_t start = w - count;
    for (uint32_t i = 0; i < count; i++) {
        dst[i] = e->analysis[(start + i) & (EQ_ANALYSIS_SIZE - 1)];
    }
    return w;
}

void eq_engine_read_levels(EQEngine *e, float peaks[2], float rms[2]) {
    for (int c = 0; c < 2; c++) {
        const uint32_t pk = e ? atomic_exchange_explicit(&e->peakBits[c], 0, memory_order_relaxed) : 0;
        const uint32_t rm = e ? atomic_load_explicit(&e->rmsBits[c], memory_order_relaxed) : 0;
        if (peaks) peaks[c] = bits_float(pk);
        if (rms) rms[c] = bits_float(rm);
    }
}

// MARK: - Core Audio IOProc

#ifdef __APPLE__

static OSStatus eq_ioproc(AudioObjectID device,
                          const AudioTimeStamp *now,
                          const AudioBufferList *inData,
                          const AudioTimeStamp *inTime,
                          AudioBufferList *outData,
                          const AudioTimeStamp *outTime,
                          void *clientData) {
    (void)device; (void)now; (void)inTime; (void)outTime;
    EQEngine *e = (EQEngine *)clientData;
    if (!e || !outData) return noErr;

    float *outPtr[EQ_MAX_CHANNELS];
    uint32_t outStride[EQ_MAX_CHANNELS];
    uint32_t outCount = 0;
    uint32_t frames = UINT32_MAX;

    // Start from silence so any channel we do not write is muted, never garbage.
    for (UInt32 b = 0; b < outData->mNumberBuffers; b++) {
        AudioBuffer *buf = &outData->mBuffers[b];
        if (!buf->mData || buf->mNumberChannels == 0) continue;
        memset(buf->mData, 0, buf->mDataByteSize);
        const uint32_t f = buf->mDataByteSize / (uint32_t)(sizeof(float) * buf->mNumberChannels);
        if (f < frames) frames = f;
        for (UInt32 ch = 0; ch < buf->mNumberChannels && outCount < EQ_MAX_CHANNELS; ch++) {
            outPtr[outCount] = (float *)buf->mData + ch;
            outStride[outCount] = buf->mNumberChannels;
            outCount++;
        }
    }
    if (outCount == 0 || frames == UINT32_MAX || !inData) return noErr;

    // Count all input channels first; the tap's channels are the last ones.
    uint32_t totalIn = 0;
    for (UInt32 b = 0; b < inData->mNumberBuffers; b++) totalIn += inData->mBuffers[b].mNumberChannels;
    uint32_t offset = atomic_load_explicit(&e->inputOffset, memory_order_relaxed);
    if (offset >= totalIn) offset = 0;

    const float *inPtr[EQ_MAX_CHANNELS];
    uint32_t inStride[EQ_MAX_CHANNELS];
    uint32_t inCount = 0;
    uint32_t global = 0;
    for (UInt32 b = 0; b < inData->mNumberBuffers; b++) {
        const AudioBuffer *buf = &inData->mBuffers[b];
        const uint32_t nch = buf->mNumberChannels;
        if (!buf->mData || nch == 0) { global += nch; continue; }
        for (UInt32 ch = 0; ch < nch; ch++, global++) {
            if (global < offset || inCount >= EQ_MAX_CHANNELS) continue;
            const uint32_t f = buf->mDataByteSize / (uint32_t)(sizeof(float) * nch);
            if (f < frames) frames = f;
            inPtr[inCount] = (const float *)buf->mData + ch;
            inStride[inCount] = nch;
            inCount++;
        }
    }
    if (inCount == 0) return noErr;

    eq_engine_process(e, inPtr, inStride, inCount, outPtr, outStride, outCount, frames);
    return noErr;
}

OSStatus eq_engine_install_ioproc(EQEngine *engine, AudioObjectID device, AudioDeviceIOProcID *outProcID) {
    if (!engine || !outProcID) return kAudio_ParamError;
    return AudioDeviceCreateIOProcID(device, eq_ioproc, engine, outProcID);
}

#endif
