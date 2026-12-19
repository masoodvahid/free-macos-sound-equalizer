// EQDSP — real-time safe parametric EQ engine used by Sound Equalizer.
//
// Threading model:
//   * eq_engine_set_* functions are called from ONE non-realtime thread (the main thread).
//   * eq_engine_process / the installed IOProc run on the Core Audio realtime thread.
//   * Parameters are handed over with a lock-free seqlock: the audio thread never
//     blocks, allocates or takes a lock.

#ifndef EQDSP_H
#define EQDSP_H

#include <stdint.h>

#ifdef __APPLE__
#include <CoreAudio/CoreAudio.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define EQ_MAX_BANDS 16
#define EQ_MAX_CHANNELS 8
#define EQ_ANALYSIS_SIZE 4096 // power of two; mono post-EQ ring buffer for the UI analyzer

typedef struct EQEngine EQEngine;

/// Allocates a new engine (flat response, unity gain). Returns NULL on allocation failure.
EQEngine *eq_engine_create(void);

/// Frees the engine. The audio device using it must already be stopped.
void eq_engine_destroy(EQEngine *engine);

/// Computes peaking-filter coefficients for every band and publishes them to the audio thread.
/// - freqsHz / gainsDb: arrays of `bandCount` values (bandCount is clamped to EQ_MAX_BANDS).
/// - q: filter quality (1.41 ≈ one octave bandwidth).
/// - preampDb: gain applied before the filters (use a negative value to leave headroom).
/// - stereoWidth: 1 = unchanged, >1 widens the stereo image (mid/side), 0 = mono.
/// - sampleRate: sample rate of the running device.
void eq_engine_set_params(EQEngine *engine,
                          const float *freqsHz,
                          const float *gainsDb,
                          int32_t bandCount,
                          float q,
                          float preampDb,
                          float stereoWidth,
                          double sampleRate);

/// Number of input channels to skip before the tap channels begin
/// (an aggregate device lists the output sub-device's own inputs first).
void eq_engine_set_input_channel_offset(EQEngine *engine, uint32_t offset);

/// Asks the audio thread to clear filter history at the next callback (e.g. after a device switch).
void eq_engine_reset_state(EQEngine *engine);

/// Processes audio. Each channel is described by a base pointer and a stride (in samples),
/// so interleaved and non-interleaved buffers are both supported. Realtime safe.
void eq_engine_process(EQEngine *engine,
                       const float *const *input,
                       const uint32_t *inputStride,
                       uint32_t inputChannels,
                       float *const *output,
                       const uint32_t *outputStride,
                       uint32_t outputChannels,
                       uint32_t frames);

/// Copies the most recent `count` post-EQ mono samples (oldest first) into `dst` (count <= EQ_ANALYSIS_SIZE).
/// Returns the total number of samples ever written; if it does not change between calls, no audio is flowing.
/// Called from the UI thread; the copy may overlap a write in progress, which is harmless for display.
uint32_t eq_engine_copy_analysis(EQEngine *engine, float *dst, uint32_t count);

/// Reads output levels for the left/right channels (linear, 0...1+).
/// `peaks` is the maximum since the previous call (then reset); `rms` is from the latest audio callback.
void eq_engine_read_levels(EQEngine *engine, float peaks[2], float rms[2]);

#ifdef __APPLE__
/// Registers the engine's realtime IOProc on `device` (the tap aggregate device).
OSStatus eq_engine_install_ioproc(EQEngine *engine, AudioObjectID device, AudioDeviceIOProcID *outProcID);
#endif

#ifdef __cplusplus
}
#endif

#endif /* EQDSP_H */
