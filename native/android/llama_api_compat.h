#ifndef AIVEXUS_LLAMA_API_COMPAT_H
#define AIVEXUS_LLAMA_API_COMPAT_H

#include <cstdint>
#include <type_traits>
#include <utility>

// Both supported llama.cpp revisions expose the same functionality through
// different C APIs. Detect the actual types from the included header, not a
// date, a guessed runtime version or a changed application default.
namespace aivexus_llama_compat {

template <typename Params, typename = void>
struct has_load_mode : std::false_type {};

template <typename Params>
struct has_load_mode<Params, std::void_t<decltype(std::declval<Params&>().load_mode)>>
    : std::true_type {};

template <typename Params>
void configure_mapped_weights(Params& params) {
    if constexpr (has_load_mode<Params>::value) {
        using LoadMode = decltype(params.load_mode);
        params.load_mode = LoadMode::LLAMA_LOAD_MODE_MMAP;
    } else {
        params.use_mmap = true;
        params.use_mlock = false;
    }
}

template <typename Init>
auto init_penalties(Init init, int32_t n_vocab, int32_t last_n,
                    float repeat, float frequency, float presence) {
    if constexpr (std::is_invocable_v<Init, int32_t, int32_t, float, float, float>) {
        return init(n_vocab, last_n, repeat, frequency, presence);
    } else {
        static_assert(std::is_invocable_v<Init, int32_t, float, float, float>,
                      "Unsupported llama.cpp penalties API");
        return init(last_n, repeat, frequency, presence);
    }
}

}  // namespace aivexus_llama_compat
#endif
