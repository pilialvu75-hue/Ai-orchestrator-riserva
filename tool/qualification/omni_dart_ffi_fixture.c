#include <stdint.h>
#include <string.h>

#ifndef OMNI_TEST_ENABLED
#define OMNI_TEST_ENABLED 1
#endif

int32_t llb_omni_vision_build_available(void) {
    return OMNI_TEST_ENABLED;
}

int32_t llb_session_start_gen_image_rgb(
    int64_t session_id, const char* prompt, const char* projector,
    const uint8_t* rgb, uint64_t len, uint32_t width, uint32_t height,
    int32_t max_tokens, float temperature
) {
    if (session_id != 19 || !prompt || !projector || !rgb ||
        strcmp(prompt, "<__media__> color?") != 0 ||
        strcmp(projector, "/tmp/test-projector.gguf") != 0 ||
        len != 3 || width != 1 || height != 1 ||
        rgb[0] != 1 || rgb[1] != 2 || rgb[2] != 3 ||
        max_tokens != 32 || temperature != 0.5f) return -77;
    return 123;
}
