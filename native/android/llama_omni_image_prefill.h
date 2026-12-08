#ifndef AIVEXUS_LLAMA_OMNI_IMAGE_PREFILL_H
#define AIVEXUS_LLAMA_OMNI_IMAGE_PREFILL_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace aivexus_omni {

constexpr uint32_t kMaxImageSide = 1024;
constexpr size_t kMaxPromptBytes = 256 * 1024;
constexpr int32_t kSafetyTokens = 32;

inline bool valid_rgb_size(uint32_t width, uint32_t height, size_t bytes) {
    return width > 0 && height > 0 &&
           width <= kMaxImageSide && height <= kMaxImageSide &&
           bytes == static_cast<size_t>(width) * height * 3;
}

inline bool single_marker(const std::string& prompt, const std::string& marker) {
    if (marker.empty() || prompt.size() > kMaxPromptBytes) return false;
    const auto first = prompt.find(marker);
    return first != std::string::npos &&
           prompt.find(marker, first + marker.size()) == std::string::npos;
}

struct ImageInput {
    std::string projector;
    uint32_t width = 0;
    uint32_t height = 0;
    std::vector<uint8_t> rgb;
};

struct PrefillResult {
    int32_t positions = 0;
    int32_t generation_capacity = 0;
    std::string error;
};

inline int32_t generation_capacity(int32_t context, size_t tokens) {
    if (context <= kSafetyTokens || tokens == 0 ||
        tokens >= static_cast<size_t>(context - kSafetyTokens)) return 0;
    return context - static_cast<int32_t>(tokens) - kSafetyTokens;
}

}  // namespace aivexus_omni

#ifdef AIVEXUS_ENABLE_OMNI_VISION
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"
#include <memory>

namespace aivexus_omni {

// CPU-only, one RGB image. Never allocate a second language model/context.
// This conservative first path does not support M-RoPE or video/audio.
// Its embeddings are not persisted in the existing text KV cache.
inline PrefillResult prefill_image(const llama_model* model, llama_context* ctx,
                                  const std::string& prompt, const ImageInput& image,
                                  std::atomic<bool>& cancel) {
    auto cancelled = [&] { return cancel.load(std::memory_order_acquire); };
    if (!model || !ctx || cancelled() ||
        !valid_rgb_size(image.width, image.height, image.rgb.size()) ||
        image.projector.empty() || !single_marker(prompt, mtmd_default_marker()))
        return {0, 0, "Invalid or cancelled image request"};

    auto params = mtmd_context_params_default();
    params.use_gpu = false;
    params.warmup = false;
    params.print_timings = false;
    params.n_threads = 4;
    params.progress_callback = [](float, void* data) {
        return !static_cast<std::atomic<bool>*>(data)->load(std::memory_order_acquire);
    };
    params.progress_callback_user_data = &cancel;
    std::unique_ptr<mtmd_context, decltype(&mtmd_free)> projector(
        mtmd_init_from_file(image.projector.c_str(), model, params), mtmd_free);
    if (!projector || cancelled()) return {0, 0, "Projector load failed or cancelled"};
    if (!mtmd_support_vision(projector.get()) || mtmd_decode_use_mrope(projector.get()))
        return {0, 0, "Projector vision or scalar positions not supported"};
    const char* marker = mtmd_get_marker(projector.get());
    if (!marker || !single_marker(prompt, marker)) return {0, 0, "Invalid media marker"};

    std::unique_ptr<mtmd_bitmap, decltype(&mtmd_bitmap_free)> bitmap(
        mtmd_bitmap_init(image.width, image.height, image.rgb.data()), mtmd_bitmap_free);
    std::unique_ptr<mtmd_input_chunks, decltype(&mtmd_input_chunks_free)> chunks(
        mtmd_input_chunks_init(), mtmd_input_chunks_free);
    if (!bitmap || !chunks) return {0, 0, "Image preprocessing allocation failed"};
    const mtmd_bitmap* bitmaps[] = {bitmap.get()};
    const mtmd_input_text text{prompt.c_str(), prompt.size(), true, true};
    if (mtmd_tokenize(projector.get(), chunks.get(), &text, bitmaps, 1) != 0 || cancelled())
        return {0, 0, "Multimodal tokenization failed or cancelled"};

    const size_t tokens = mtmd_helper_get_n_tokens(chunks.get());
    const llama_pos positions = mtmd_helper_get_n_pos(chunks.get());
    const int32_t capacity = generation_capacity(static_cast<int32_t>(llama_n_ctx(ctx)), tokens);
    if (capacity <= 0 || positions <= 0 || static_cast<size_t>(positions) != tokens)
        return {0, 0, "Image exceeds context budget or uses unsupported positions"};

    llama_memory_clear(llama_get_memory(ctx), true);
    llama_pos new_past = 0;
    const int32_t rc = mtmd_helper_eval_chunks(projector.get(), ctx, chunks.get(),
        0, 0, static_cast<int32_t>(llama_n_batch(ctx)), true, &new_past);
    // Finish any decode work before releasing the on-demand projector.
    llama_synchronize(ctx);
    if (rc != 0 || new_past != positions || cancelled()) {
        llama_memory_clear(llama_get_memory(ctx), true);
        return {0, 0, "Image prefill failed or cancelled"};
    }
    return {new_past, capacity, {}};
}

}  // namespace aivexus_omni
#endif
#endif
