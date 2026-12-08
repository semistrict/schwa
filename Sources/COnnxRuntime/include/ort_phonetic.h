#ifndef SCHWA_ORT_PHONETIC_H
#define SCHWA_ORT_PHONETIC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SchwaOrtEngine SchwaOrtEngine;

typedef struct SchwaCtcResult {
    int32_t *token_ids;
    int32_t *frame_indices;
    int32_t count;
    int32_t total_frames;
    char *error_message;
} SchwaCtcResult;

SchwaOrtEngine *schwa_ort_create(
    const char *model_path,
    int32_t num_threads,
    char **out_error
);

void schwa_ort_destroy(SchwaOrtEngine *engine);

SchwaCtcResult schwa_ort_decode_ctc(
    SchwaOrtEngine *engine,
    const float *wav_samples,
    int64_t num_samples,
    int32_t blank_id
);

void schwa_ort_free_result(SchwaCtcResult *result);
void schwa_ort_free_string(char *str);

#ifdef __cplusplus
}
#endif

#endif
