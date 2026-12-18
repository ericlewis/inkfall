#include "Voca.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <cmath>

struct Voca {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "Inkfall"};
    Ort::MemoryInfo cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::Session session{nullptr};

    explicit Voca(const char *path) {
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(4);
        session = Ort::Session(env, path, options);
    }
};

Voca *voca_open(const char *path) {
    try { return new Voca(path); }
    catch (...) { return nullptr; }
}

void voca_close(Voca *model) { delete model; }

size_t voca_render(Voca *model, const int64_t *tokens, const int64_t *stress,
                   size_t count, int64_t voice, float speed, int16_t *pcm, size_t capacity) {
    if (count < 3 || count > 500 || voice < 0 || voice >= 8) return 0;
    try {
        const int64_t sequence[] = {1, static_cast<int64_t>(count)}, scalar[] = {1};
        const char *names[] = {"tokens", "stress", "voice", "speed", "pitch_shift", "pitch_range"};
        const char *outputs[] = {"audio"};
        float shift = 0, range = 1;
        // ORT borrows the input buffers only for this synchronous call.
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor(model->cpu, const_cast<int64_t *>(tokens), count, sequence, 2),
            Ort::Value::CreateTensor(model->cpu, const_cast<int64_t *>(stress), count, sequence, 2),
            Ort::Value::CreateTensor(model->cpu, &voice, 1, scalar, 1),
            Ort::Value::CreateTensor(model->cpu, &speed, 1, scalar, 1),
            Ort::Value::CreateTensor(model->cpu, &shift, 1, scalar, 1),
            Ort::Value::CreateTensor(model->cpu, &range, 1, scalar, 1),
        };
        auto result = model->session.Run(Ort::RunOptions{}, names, inputs, 6, outputs, 1);
        const auto info = result.front().GetTensorTypeAndShapeInfo();
        const size_t samples = info.GetElementCount();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || samples > capacity) return 0;
        const float *wave = result.front().GetTensorData<float>();
        float peak = 0;
        for (size_t i = 0; i < samples; ++i) {
            if (!std::isfinite(wave[i])) return 0;
            peak = std::max(peak, std::abs(wave[i]));
        }
        if (peak < 1e-6f) return 0;
        for (size_t i = 0; i < samples; ++i)
            pcm[i] = static_cast<int16_t>(std::lround(30000.f * (wave[i] / peak)));
        return samples;
    } catch (...) { return 0; } // Never unwind a C++ exception through Swift.
}
