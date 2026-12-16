// A small C interface over the Blackmagic RAW SDK, so Swift can read .braw clips.
// The SDK library (BlackmagicRawAPI.framework) is loaded at runtime from the first
// folder passed to ase_braw_load that contains it.
#ifndef ASE_CBRAW_H
#define ASE_CBRAW_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t width;
    uint32_t height;
    float frameRate;
    uint64_t frameCount;
    char camera[128];
} ase_braw_info;

/// Called once per decoded frame with 8-bit RGBA pixels (alpha unused).
typedef void (*ase_braw_frame_cb)(void *context, uint32_t slot, uint32_t width, uint32_t height,
                                  const void *rgba, uint32_t sizeBytes);

/// Tries to load the SDK from a folder that contains BlackmagicRawAPI.framework.
/// Returns 1 once the SDK is loaded (also on later calls), 0 if not found there.
int ase_braw_load(const char *frameworksFolder);

/// 1 if the SDK has been loaded.
int ase_braw_is_loaded(void);

/// Reads basic clip details. Returns 1 on success.
int ase_braw_read_info(const char *path, ase_braw_info *out);

/// Decodes the given frames at a reduced size. scale: 0 full, 1 half, 2 quarter, 3 eighth.
/// Calls back once per frame that decoded (slot = position in `frames`).
/// Returns the number of frames delivered.
int ase_braw_extract_frames(const char *path, const uint64_t *frames, int count, int scale,
                            ase_braw_frame_cb callback, void *context);

#ifdef __cplusplus
}
#endif

#endif
