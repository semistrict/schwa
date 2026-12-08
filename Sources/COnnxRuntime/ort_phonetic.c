#include "ort_phonetic.h"
#include "onnxruntime_c_api.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct SchwaOrtEngine {
    const OrtApi *api;
    OrtEnv *env;
    OrtSessionOptions *session_options;
    OrtSession *session;
    OrtMemoryInfo *memory_info;
    char *input_name;
    char *output_name;
};

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t len = strlen(s);
    char *copy = (char *)malloc(len + 1);
    if (copy) {
        memcpy(copy, s, len + 1);
    }
    return copy;
}

static char *consume_status(const OrtApi *api, OrtStatus *status) {
    if (!status) return NULL;
    const char *msg = api->GetErrorMessage(status);
    char *copy = dup_str(msg ? msg : "Unknown ONNX Runtime error");
    api->ReleaseStatus(status);
    return copy;
}

SchwaOrtEngine *schwa_ort_create(
    const char *model_path,
    int32_t num_threads,
    char **out_error
) {
    if (out_error) *out_error = NULL;

    const OrtApiBase *base = OrtGetApiBase();
    if (!base) {
        if (out_error) *out_error = dup_str("OrtGetApiBase() returned NULL");
        return NULL;
    }

    const OrtApi *api = base->GetApi(ORT_API_VERSION);
    if (!api) {
        if (out_error) *out_error = dup_str("Failed to obtain OrtApi for ORT_API_VERSION");
        return NULL;
    }

    SchwaOrtEngine *engine = (SchwaOrtEngine *)calloc(1, sizeof(SchwaOrtEngine));
    if (!engine) {
        if (out_error) *out_error = dup_str("Out of memory allocating SchwaOrtEngine");
        return NULL;
    }
    engine->api = api;

    OrtStatus *status = api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "schwa", &engine->env);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    status = api->CreateSessionOptions(&engine->session_options);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    if (num_threads > 0) {
        status = api->SetIntraOpNumThreads(engine->session_options, num_threads);
        if (status) {
            if (out_error) *out_error = consume_status(api, status);
            schwa_ort_destroy(engine);
            return NULL;
        }
    }

    status = api->SetInterOpNumThreads(engine->session_options, 1);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    status = api->SetSessionGraphOptimizationLevel(engine->session_options, ORT_ENABLE_ALL);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    status = api->CreateSession(engine->env, model_path, engine->session_options, &engine->session);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    status = api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &engine->memory_info);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    OrtAllocator *allocator = NULL;
    status = api->GetAllocatorWithDefaultOptions(&allocator);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }

    char *ort_in_name = NULL;
    status = api->SessionGetInputName(engine->session, 0, allocator, &ort_in_name);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }
    engine->input_name = dup_str(ort_in_name);
    status = api->AllocatorFree(allocator, ort_in_name);
    if (status) api->ReleaseStatus(status);

    char *ort_out_name = NULL;
    status = api->SessionGetOutputName(engine->session, 0, allocator, &ort_out_name);
    if (status) {
        if (out_error) *out_error = consume_status(api, status);
        schwa_ort_destroy(engine);
        return NULL;
    }
    engine->output_name = dup_str(ort_out_name);
    status = api->AllocatorFree(allocator, ort_out_name);
    if (status) api->ReleaseStatus(status);

    return engine;
}

void schwa_ort_destroy(SchwaOrtEngine *engine) {
    if (!engine) return;
    const OrtApi *api = engine->api;
    if (api) {
        if (engine->memory_info) api->ReleaseMemoryInfo(engine->memory_info);
        if (engine->session) api->ReleaseSession(engine->session);
        if (engine->session_options) api->ReleaseSessionOptions(engine->session_options);
        if (engine->env) api->ReleaseEnv(engine->env);
    }
    free(engine->input_name);
    free(engine->output_name);
    free(engine);
}

SchwaCtcResult schwa_ort_decode_ctc(
    SchwaOrtEngine *engine,
    const float *wav_samples,
    int64_t num_samples,
    int32_t blank_id
) {
    SchwaCtcResult res;
    memset(&res, 0, sizeof(res));

    if (!engine || !wav_samples || num_samples <= 0) {
        return res;
    }

    const OrtApi *api = engine->api;
    int64_t input_shape[2] = {1, num_samples};

    OrtValue *input_tensor = NULL;
    OrtStatus *status = api->CreateTensorWithDataAsOrtValue(
        engine->memory_info,
        (void *)wav_samples,
        (size_t)num_samples * sizeof(float),
        input_shape,
        2,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
        &input_tensor
    );
    if (status) {
        res.error_message = consume_status(api, status);
        return res;
    }

    const char *input_names[1] = {engine->input_name};
    const char *output_names[1] = {engine->output_name};
    OrtValue *output_tensor = NULL;

    status = api->Run(
        engine->session,
        NULL,
        input_names,
        (const OrtValue *const *)&input_tensor,
        1,
        output_names,
        1,
        &output_tensor
    );
    api->ReleaseValue(input_tensor);

    if (status) {
        res.error_message = consume_status(api, status);
        return res;
    }

    OrtTensorTypeAndShapeInfo *shape_info = NULL;
    status = api->GetTensorTypeAndShape(output_tensor, &shape_info);
    if (status) {
        res.error_message = consume_status(api, status);
        api->ReleaseValue(output_tensor);
        return res;
    }

    size_t num_dims = 0;
    status = api->GetDimensionsCount(shape_info, &num_dims);
    if (status || num_dims != 3) {
        res.error_message = status ? consume_status(api, status) : dup_str("Expected 3D logits tensor [1, frames, vocab]");
        api->ReleaseTensorTypeAndShapeInfo(shape_info);
        api->ReleaseValue(output_tensor);
        return res;
    }

    int64_t dims[3] = {0, 0, 0};
    status = api->GetDimensions(shape_info, dims, 3);
    api->ReleaseTensorTypeAndShapeInfo(shape_info);
    if (status) {
        res.error_message = consume_status(api, status);
        api->ReleaseValue(output_tensor);
        return res;
    }

    int64_t frames = dims[1];
    int64_t vocab = dims[2];
    if (frames <= 0 || vocab <= 0) {
        api->ReleaseValue(output_tensor);
        return res;
    }

    float *logits = NULL;
    status = api->GetTensorMutableData(output_tensor, (void **)&logits);
    if (status || !logits) {
        res.error_message = status ? consume_status(api, status) : dup_str("NULL logits buffer");
        api->ReleaseValue(output_tensor);
        return res;
    }

    int32_t *token_ids = (int32_t *)malloc((size_t)frames * sizeof(int32_t));
    int32_t *frame_indices = (int32_t *)malloc((size_t)frames * sizeof(int32_t));
    if (!token_ids || !frame_indices) {
        free(token_ids);
        free(frame_indices);
        api->ReleaseValue(output_tensor);
        res.error_message = dup_str("Out of memory allocating CTC output buffers");
        return res;
    }

    int32_t out_count = 0;
    int32_t prev_id = -1;

    for (int64_t t = 0; t < frames; t++) {
        const float *row = logits + (t * vocab);
        int32_t best_id = 0;
        float best_val = row[0];
        for (int64_t v = 1; v < vocab; v++) {
            float val = row[v];
            if (val > best_val) {
                best_val = val;
                best_id = (int32_t)v;
            }
        }

        if (best_id != blank_id && best_id != prev_id) {
            token_ids[out_count] = best_id;
            frame_indices[out_count] = (int32_t)t;
            out_count++;
        }
        prev_id = best_id;
    }

    api->ReleaseValue(output_tensor);

    res.token_ids = token_ids;
    res.frame_indices = frame_indices;
    res.count = out_count;
    res.total_frames = (int32_t)frames;
    return res;
}

void schwa_ort_free_result(SchwaCtcResult *result) {
    if (!result) return;
    free(result->token_ids);
    free(result->frame_indices);
    free(result->error_message);
    memset(result, 0, sizeof(*result));
}

void schwa_ort_free_string(char *str) {
    free(str);
}
