#include "llama_api_compat.h"
#include <cassert>
#include <cstdint>

struct LegacyParams {
    bool use_mmap = false;
    bool use_mlock = true;
    bool use_direct_io = false;
    int sentinel = 7;
};
enum LoadMode { LLAMA_LOAD_MODE_NONE, LLAMA_LOAD_MODE_MMAP, LLAMA_LOAD_MODE_MLOCK };
struct NewParams {
    LoadMode load_mode = LLAMA_LOAD_MODE_MLOCK;
    int sentinel = 7;
};
static int legacy_calls = 0;
static int new_calls = 0;
static int legacy_penalties(int32_t n, float r, float f, float p) {
    ++legacy_calls;
    assert(n == 64 && r == 1.1f && f == 0.0f && p == 0.0f);
    return 17;
}
static int new_penalties(int32_t vocab, int32_t n, float r, float f, float p) {
    ++new_calls;
    assert(vocab == 32000 && n == 64 && r == 1.1f && f == 0.0f && p == 0.0f);
    return 23;
}
int main() {
    LegacyParams legacy;
    NewParams modern;
    aivexus_llama_compat::configure_mapped_weights(legacy);
    aivexus_llama_compat::configure_mapped_weights(modern);
    assert(legacy.use_mmap && !legacy.use_mlock && !legacy.use_direct_io);
    assert(modern.load_mode == LLAMA_LOAD_MODE_MMAP);
    assert(legacy.sentinel == 7 && modern.sentinel == 7);
    assert(aivexus_llama_compat::init_penalties(legacy_penalties, 32000, 64, 1.1f, 0.0f, 0.0f) == 17);
    assert(aivexus_llama_compat::init_penalties(new_penalties, 32000, 64, 1.1f, 0.0f, 0.0f) == 23);
    assert(legacy_calls == 1 && new_calls == 1);
}
