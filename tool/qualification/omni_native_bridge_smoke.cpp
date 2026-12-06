// Device-only smoke test of AIVEXUS's actual native C ABI, not llama-server.
// Usage: LD_LIBRARY_PATH=. ./omni_bridge_smoke model.gguf prompt.txt expected
#include "llama_bridge.h"
#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <thread>

using Clock = std::chrono::steady_clock;

struct Session {
    int64_t id;
    ~Session() { if (id > 0) llb_release_session(id); }
    Session(const Session&) = delete;
    Session& operator=(const Session&) = delete;
    explicit Session(int64_t value) : id(value) {}
};

static std::string trim(const std::string& value) {
    auto first = value.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) return {};
    return value.substr(first, value.find_last_not_of(" \t\r\n") - first + 1);
}

static bool wait_for_answer(int64_t session, std::string& answer) {
    const auto until = Clock::now() + std::chrono::seconds(120);
    while (Clock::now() < until) {
        char piece[4096] = {};
        const auto status = llb_session_poll_token(session, piece, sizeof(piece));
        if (status == 1) {
            answer += piece;
        } else if (status == 2) {
            return true;
        } else if (status < 0) {
            std::cerr << "poll=" << status << " error=" << llb_session_last_error(session) << "\n";
            return false;
        } else {
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
    }
    llb_session_cancel(session);
    std::cerr << "generation timeout\n";
    return false;
}

int main(int argc, char** argv) {
    if (argc != 4) {
        std::cerr << "Usage: omni_bridge_smoke model.gguf formatted-prompt.txt expected\n";
        return 2;
    }
    std::ifstream input(argv[2], std::ios::binary);
    if (!input) return 2;
    const std::string prompt((std::istreambuf_iterator<char>(input)), {});
    if (trim(prompt).empty() || trim(argv[3]).empty()) return 2;
    llb_init_backend();
    Session session(llb_create_session_ex(argv[1], 2048, 4, 0, 128, 64));
    if (session.id <= 0) {
        std::cerr << "load failed: " << llb_session_last_error(session.id) << "\n";
        return 1;
    }
    if (llb_session_token_count(session.id, prompt.c_str()) <= 0) return 1;
    // Keep the same session for both requests: exercise worker restart and
    // ensure no queued tokens from the earlier epoch leak into the next one.
    for (int attempt = 0; attempt < 2; ++attempt) {
        const auto begin = Clock::now();
        if (llb_session_start_gen(session.id, prompt.c_str(), 32, 0.0f) != 0) return 1;
        std::string answer;
        if (!wait_for_answer(session.id, answer)) return 1;
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-begin).count();
        std::cout << "attempt=" << attempt + 1 << " elapsed_ms=" << ms
                  << " decode_calls=" << llb_session_metric(session.id, 4)
                  << " answer=" << answer << "\n";
        if (trim(answer) != trim(argv[3])) return 1;
    }
    if (llb_session_start_gen(session.id, prompt.c_str(), 64, 0.0f) != 0) return 1;
    llb_session_cancel(session.id);
    // Cancellation must be followed by actual resource release, not merely
    // reporting a terminal state while native worker memory remains owned.
    llb_release_session(session.id);
    if (llb_session_is_active(session.id) || llb_session_is_generating(session.id)) return 1;
    session.id = 0;
    std::cout << "PASS: native text ABI, repeated generation, cancel and release.\n";
    return 0;
}
