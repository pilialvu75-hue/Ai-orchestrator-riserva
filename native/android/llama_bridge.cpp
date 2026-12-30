#include "llama_bridge.h"

#include "llama.h"
#include "ggml-backend.h"

#include <android/log.h>

#include <array>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cinttypes>
#include <condition_variable>
#include <cstring>
#include <cstdio>
#include <deque>
#include <functional>
#include <iomanip>
#include <iterator>
#include <memory>
#include <mutex>
#include <string>
#include <sstream>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include <sys/stat.h>
#include <unistd.h>

#define LOG_TAG "AI_RUNTIME"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

// llama.cpp reports actual offloaded layer count during model loading.
// Capture only on the loading thread; absent/unrecognised evidence stays -1.
thread_local int loading_gpu_layers = -1;
// Exact default Vulkan weight buffer, distinct from CPU/host buffers.
thread_local std::string required_vulkan_weight_buffer;
thread_local bool allocated_vulkan_weights = false;

bool matches_vulkan_weight_buffer(const char* text, const std::string& expected) {
    if (text == nullptr || expected.empty()) return false;
    char buffer_name[128] = {0};
    double mib = 0;
    int consumed = -1;
    if (std::sscanf(text, "load_tensors: %127s model buffer size = %lf MiB%n",
                    buffer_name, &mib, &consumed) != 2 || consumed < 0 ||
        expected != buffer_name || !std::isfinite(mib) || mib <= 0) return false;
    return text[consumed] == '\0' ||
           (text[consumed] == '\n' && text[consumed + 1] == '\0');
}

void telemetry_log(enum ggml_log_level level, const char* text, void*) {
    if (text == nullptr) return;
    const char* offloaded = std::strstr(text, "offloaded ");
    int layers = -1, total = -1;
    if (offloaded && std::sscanf(offloaded, "offloaded %d/%d layers to GPU", &layers, &total) == 2 &&
        layers >= 0 && layers <= total) loading_gpu_layers = layers;
    if (matches_vulkan_weight_buffer(text, required_vulkan_weight_buffer)) {
        allocated_vulkan_weights = true;
    }
    __android_log_write(level == GGML_LOG_LEVEL_ERROR ? ANDROID_LOG_ERROR : ANDROID_LOG_INFO,
                        LOG_TAG, text);
}

constexpr size_t kRingCapacity = 256;
constexpr int32_t kMaxGeneratedTokens = 2048;
constexpr size_t kMinPromptLength = 2;
constexpr size_t kForensicWindowSize = 512;
constexpr int64_t kDecodeStallLogMillis = 5000;
constexpr int64_t kFirstTokenPollWaitMillis = 24;
constexpr int32_t kMaxInitialSampleRetries = 4;
constexpr const char* kFallbackPrompt = "Hello";

constexpr int kStateGenerating = 0;
constexpr int kStateCompleted = 1;
constexpr int kStateCancelled = 2;
constexpr int kStateFailed = -1;

bool is_valid_state(const int state) {
    return state == kStateGenerating || state == kStateCompleted ||
           state == kStateCancelled || state == kStateFailed;
}

uint64_t current_thread_id() {
    return static_cast<uint64_t>(
        std::hash<std::thread::id>{}(std::this_thread::get_id()));
}

std::mutex g_global_error_mutex;
std::string g_global_last_error;

void set_global_error(const std::string& message) {
    std::lock_guard<std::mutex> lock(g_global_error_mutex);
    g_global_last_error = message;
}

std::string get_global_error_copy() {
    std::lock_guard<std::mutex> lock(g_global_error_mutex);
    return g_global_last_error;
}

constexpr const char* kChatTemplateControlTokens[] = {
    "<|eot_id|>",
    "<|end|>",
    "<|start_header_id|>",
    "<|end_header_id|>",
    "<|im_start|>",
    "<|im_end|>",
    "<|user|>",
    "<|assistant|>",
    "</s>"
};
constexpr size_t kChatTemplateControlTokenBufferTokens = std::size(kChatTemplateControlTokens) + 1;

struct ChatTemplateControlTokenId {
    llama_token token_id{};
    bool resolved{false};
};

struct ChatTemplateControlTokenIds {
    std::array<ChatTemplateControlTokenId, std::size(kChatTemplateControlTokens)> token_ids{};
};

ChatTemplateControlTokenIds resolve_chat_template_control_token_ids(const llama_vocab* vocab) {
    ChatTemplateControlTokenIds resolved{};
    if (vocab == nullptr) {
        return resolved;
    }

    std::array<llama_token, kChatTemplateControlTokenBufferTokens> control_token_buf{};
    for (size_t i = 0; i < std::size(kChatTemplateControlTokens); ++i) {
        const char* control_token = kChatTemplateControlTokens[i];
        const int token_count = llama_tokenize(
            vocab,
            control_token,
            static_cast<int32_t>(std::strlen(control_token)),
            control_token_buf.data(),
            static_cast<int32_t>(std::size(control_token_buf)),
            false,
            true
        );
        if (token_count == 1) {
            resolved.token_ids[i].token_id = control_token_buf[0];
            resolved.token_ids[i].resolved = true;
            continue;
        }

        LOGE("[CHAT_TEMPLATE_CONTROL_TOKEN_RESOLVE] token=%s token_count=%d expected=1",
             control_token,
             token_count);
    }

    return resolved;
}

bool is_chat_template_control_token(const ChatTemplateControlTokenIds& control_tokens,
                                   const llama_token token) {
    for (const auto& control_token : control_tokens.token_ids) {
        if (control_token.resolved && control_token.token_id == token) {
            return true;
        }
    }

    return false;
}

bool looks_like_chat_template_control_piece(const char* piece, const int32_t piece_len) {
    if (piece == nullptr || piece_len <= 0) {
        return false;
    }

    const std::string piece_text(piece, static_cast<size_t>(piece_len));
    for (const char* control_token : kChatTemplateControlTokens) {
        if (piece_text == control_token) {
            return true;
        }
    }

    return false;
}

std::string format_hex_window(const char* data, const size_t size) {
    if (data == nullptr || size == 0) {
        return "";
    }

    std::ostringstream out;
    out << std::hex << std::setfill('0');
    for (size_t i = 0; i < size; ++i) {
        const auto byte_value = static_cast<unsigned int>(
            static_cast<unsigned char>(data[i]));
        out << std::setw(2) << byte_value;
        if (i + 1 < size) {
            out << ' ';
        }
    }
    return out.str();
}

std::string format_stop_token_list() {
    std::ostringstream stop_tokens;
    for (size_t i = 0; i < std::size(kChatTemplateControlTokens); ++i) {
        if (i > 0) {
            stop_tokens << ",";
        }
        stop_tokens << kChatTemplateControlTokens[i];
    }
    return stop_tokens.str();
}

void log_prompt_forensics(const char* prompt) {
    if (prompt == nullptr) {
        LOGI("[FORENSIC_PROMPT_NATIVE] raw=(null)");
        LOGI("[FORENSIC_PROMPT_NATIVE] chars=0 bytes=0");
        LOGI("[FORENSIC_PROMPT_NATIVE] first_512_hex=");
        LOGI("[FORENSIC_PROMPT_NATIVE] last_512_hex=");
        return;
    }

    const size_t prompt_len = std::strlen(prompt);
    const size_t head_len = std::min(prompt_len, kForensicWindowSize);
    const size_t tail_len = std::min(prompt_len, kForensicWindowSize);
    const size_t tail_offset = prompt_len > tail_len ? prompt_len - tail_len : 0;

    LOGI("[FORENSIC_PROMPT_NATIVE] raw=%s", prompt);
    LOGI("[FORENSIC_PROMPT_NATIVE] chars=%zu bytes=%zu", prompt_len, prompt_len);
    LOGI("[FORENSIC_PROMPT_NATIVE] first_512_hex=%s",
         format_hex_window(prompt, head_len).c_str());
    LOGI("[FORENSIC_PROMPT_NATIVE] last_512_hex=%s",
         format_hex_window(prompt + tail_offset, tail_len).c_str());
}

int32_t decode_token_piece(
    const llama_vocab* vocab,
    const llama_token token,
    char* piece_buf,
    const int32_t piece_buf_len
) {
    return llama_token_to_piece(vocab, token, piece_buf, piece_buf_len, 0, false);
}

struct BatchGuard {
    llama_batch batch{};
    bool initialized{false};

    BatchGuard(const int32_t n_tokens, const int32_t embd, const int32_t n_seq_max) {
        batch = llama_batch_init(n_tokens, embd, n_seq_max);
        initialized = batch.token != nullptr && batch.pos != nullptr &&
                      batch.n_seq_id != nullptr && batch.seq_id != nullptr &&
                      batch.logits != nullptr;
    }

    ~BatchGuard() {
        if (initialized) {
            llama_batch_free(batch);
        }
    }

    BatchGuard(const BatchGuard&) = delete;
    BatchGuard& operator=(const BatchGuard&) = delete;
};

using SamplerPtr = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>;

struct TokenEntry {
    std::string piece;
    uint64_t epoch;
    std::chrono::steady_clock::time_point emitted_at;
};

struct RuntimeSession {
    explicit RuntimeSession(int64_t id_in) : id(id_in) {}

    const int64_t id;
    int telemetry_ctx = 0, telemetry_batch = 0, telemetry_ubatch = 0;
    int telemetry_gpu_layers = -1;
    int telemetry_threads = -1, telemetry_batch_threads = -1;
    std::atomic<int64_t> telemetry_decode_calls{0};
    std::atomic<int64_t> telemetry_reused_tokens{0};
    std::atomic<int64_t> telemetry_prefilled_tokens{0};
    std::atomic<int64_t> telemetry_prefill_ms{-1};
    std::atomic<int64_t> telemetry_prefill_decode_count{-1};
    std::atomic<int64_t> telemetry_prefill_decode_total_us{-1};
    std::atomic<int64_t> telemetry_prefill_decode_max_us{-1};

    mutable std::mutex generation_mutex;
    mutable std::mutex queue_mutex;
    mutable std::mutex error_mutex;
    mutable std::mutex native_mutex;
    mutable std::mutex first_token_mutex;
    mutable std::mutex prompt_cache_mutex;
    std::condition_variable first_token_cv;

    llama_model* model{nullptr};
    llama_context* ctx{nullptr};

    std::thread gen_thread;
    std::atomic<bool> worker_running{false};
    std::atomic<bool> cancel_requested{false};
    std::atomic<bool> first_token_emitted{false};
    std::atomic<int> gen_state{kStateCompleted};
    std::atomic<uint64_t> epoch{0};

    std::deque<TokenEntry> token_queue;

    // Verified token sequences corresponding to the current context memory.
    // KV reuse is allowed only when cache_scope matches the logical Dart
    // session and the new prompt shares an exact token-id prefix.
    std::vector<llama_token> cached_kv_tokens;
    std::vector<llama_token> last_prompt_tokens;
    std::string prompt_cache_scope;
    bool prompt_cache_valid{false};

    std::atomic<int64_t> queue_overflow_count{0};
    std::atomic<int64_t> stale_drop_count{0};

    std::string last_error;

    void set_error(const std::string& message) {
        {
            std::lock_guard<std::mutex> lock(error_mutex);
            last_error = message;
        }
        set_global_error(message);
        LOGE("[ERROR] session=%" PRId64 " message=%s", id, message.c_str());
    }

    std::string get_error_copy() const {
        std::lock_guard<std::mutex> lock(error_mutex);
        return last_error;
    }

    void clear_error() {
        std::lock_guard<std::mutex> lock(error_mutex);
        last_error.clear();
    }

    void clear_queue() {
        std::lock_guard<std::mutex> lock(queue_mutex);
        token_queue.clear();
    }

    size_t queue_size_snapshot() const {
        std::lock_guard<std::mutex> lock(queue_mutex);
        return token_queue.size();
    }

    struct PromptCacheSnapshot {
        bool valid{false};
        std::string scope;
        std::vector<llama_token> kv_tokens;
        std::vector<llama_token> prompt_tokens;
    };

    PromptCacheSnapshot prompt_cache_snapshot() const {
        std::lock_guard<std::mutex> lock(prompt_cache_mutex);
        return PromptCacheSnapshot{
            prompt_cache_valid,
            prompt_cache_scope,
            cached_kv_tokens,
            last_prompt_tokens,
        };
    }

    void store_prompt_cache(
        const std::string& scope,
        const std::vector<llama_token>& prompt_tokens,
        const std::vector<llama_token>& kv_tokens
    ) {
        std::lock_guard<std::mutex> lock(prompt_cache_mutex);
        if (scope.empty() || prompt_tokens.empty() || kv_tokens.empty()) {
            prompt_cache_valid = false;
            prompt_cache_scope.clear();
            cached_kv_tokens.clear();
            last_prompt_tokens.clear();
            return;
        }
        prompt_cache_scope = scope;
        last_prompt_tokens = prompt_tokens;
        cached_kv_tokens = kv_tokens;
        prompt_cache_valid = true;
    }

    void reset_prefill_decode_summary() {
        telemetry_prefill_decode_count.store(-1, std::memory_order_release);
        telemetry_prefill_decode_total_us.store(-1, std::memory_order_relaxed);
        telemetry_prefill_decode_max_us.store(-1, std::memory_order_relaxed);
    }

    void invalidate_prompt_cache(const char* reason) {
        std::lock_guard<std::mutex> lock(prompt_cache_mutex);
        const bool was_valid = prompt_cache_valid;
        prompt_cache_valid = false;
        prompt_cache_scope.clear();
        cached_kv_tokens.clear();
        last_prompt_tokens.clear();
        telemetry_reused_tokens.store(0, std::memory_order_relaxed);
        telemetry_prefilled_tokens.store(0, std::memory_order_relaxed);
        telemetry_prefill_ms.store(-1, std::memory_order_relaxed);
        reset_prefill_decode_summary();
        if (was_valid) {
            LOGI("[KV_CACHE_INVALIDATE] session=%" PRId64 " reason=%s",
                 id,
                 reason ? reason : "unknown");
        }
    }

    bool has_native_resources() const {
        std::lock_guard<std::mutex> lock(native_mutex);
        return model != nullptr && ctx != nullptr;
    }

    void destroy_native_resources() {
        std::lock_guard<std::mutex> lock(native_mutex);
        if (ctx != nullptr) {
            LOGI("[CLEANUP] session=%" PRId64 " freeing context", id);
            llama_free(ctx);
            ctx = nullptr;
        }
        if (model != nullptr) {
            LOGI("[CLEANUP] session=%" PRId64 " freeing model", id);
            llama_model_free(model);
            model = nullptr;
        }
    }

    std::pair<llama_model*, llama_context*> snapshot_native_handles() const {
        std::lock_guard<std::mutex> lock(native_mutex);
        return {model, ctx};
    }
};

std::string sanitize_prompt_for_generation(const char* prompt) {
    if (prompt == nullptr) {
        return std::string(kFallbackPrompt);
    }
    std::string sanitized(prompt);
    const auto first_non_ws = sanitized.find_first_not_of(" \t\r\n");
    if (first_non_ws == std::string::npos) {
        return std::string(kFallbackPrompt);
    }
    const auto last_non_ws = sanitized.find_last_not_of(" \t\r\n");
    sanitized = sanitized.substr(first_non_ws, last_non_ws - first_non_ws + 1);
    if (sanitized.size() < kMinPromptLength) {
        return std::string(kFallbackPrompt);
    }
    return sanitized;
}

void notify_first_token_waiters(const std::shared_ptr<RuntimeSession>& session) {
    session->first_token_cv.notify_all();
}

std::once_flag g_backend_init_once;
std::atomic<bool> g_backend_initialized{false};

std::mutex g_registry_mutex;
std::unordered_map<int64_t, std::shared_ptr<RuntimeSession>> g_sessions;
std::atomic<int64_t> g_next_session_id{1};

thread_local std::string g_tls_error;

std::shared_ptr<RuntimeSession> find_session(const int64_t session_id) {
    std::lock_guard<std::mutex> lock(g_registry_mutex);
    const auto it = g_sessions.find(session_id);
    if (it == g_sessions.end()) {
        return nullptr;
    }
    return it->second;
}

std::shared_ptr<RuntimeSession> remove_session(const int64_t session_id) {
    std::lock_guard<std::mutex> lock(g_registry_mutex);
    const auto it = g_sessions.find(session_id);
    if (it == g_sessions.end()) {
        return nullptr;
    }
    auto session = it->second;
    g_sessions.erase(it);
    return session;
}

void set_state_if_epoch(
    const std::shared_ptr<RuntimeSession>& session,
    const int desired_state,
    const uint64_t owner_epoch,
    const char* reason
) {
    if (!is_valid_state(desired_state)) {
        LOGE("[ERROR] session=%" PRId64 " invalid_state=%d", session->id, desired_state);
        return;
    }
    if (session->epoch.load(std::memory_order_acquire) != owner_epoch) {
        LOGI("[STALE_WORKER_EXIT] session=%" PRId64 " epoch_mismatch owner=%" PRIu64 " current=%" PRIu64
             " state_skip=%d reason=%s",
             session->id,
             owner_epoch,
             session->epoch.load(std::memory_order_acquire),
             desired_state,
             reason ? reason : "none");
        return;
    }
    session->gen_state.store(desired_state, std::memory_order_release);
    LOGI("[DECODE] session=%" PRId64 " state=%d epoch=%" PRIu64 " reason=%s",
         session->id,
         desired_state,
         owner_epoch,
         reason ? reason : "none");
}

size_t enqueue_token(
    const std::shared_ptr<RuntimeSession>& session,
    std::string piece,
    const uint64_t epoch
) {
    std::lock_guard<std::mutex> lock(session->queue_mutex);

    if (session->token_queue.size() >= kRingCapacity) {
        session->token_queue.pop_front();
        const auto dropped = ++session->queue_overflow_count;
        LOGE("[QUEUE_OVERFLOW] session=%" PRId64 " drop_oldest=true overflow_count=%" PRId64,
             session->id,
             dropped);
        LOGI("[DECODE] session=%" PRId64 " backpressure queue_size=%zu capacity=%zu",
             session->id,
             session->token_queue.size(),
             kRingCapacity);
    }

    session->token_queue.push_back(TokenEntry{
        std::move(piece),
        epoch,
        std::chrono::steady_clock::now(),
    });

    return session->token_queue.size();
}

// A worker-local override; no persistent session setting or new context.
class ScopedFourThreadPilot {
public:
    explicit ScopedFourThreadPilot(llama_context * ctx) : ctx_(ctx) {}
    ScopedFourThreadPilot(const ScopedFourThreadPilot &) = delete;
    ScopedFourThreadPilot & operator=(const ScopedFourThreadPilot &) = delete;

    bool activate() {
        if (!ctx_ || llama_n_threads(ctx_) != 6 || llama_n_threads_batch(ctx_) != 6) return false;
        active_ = true;
        llama_set_n_threads(ctx_, 4, 4);
        return llama_n_threads(ctx_) == 4 && llama_n_threads_batch(ctx_) == 4;
    }

    ~ScopedFourThreadPilot() {
        if (active_) {
            llama_set_n_threads(ctx_, 6, 6);
            LOGI("[NATIVE_STOCK_CHAT_THREAD_PILOT_RESTORE] threads=%d batch_threads=%d",
                llama_n_threads(ctx_), llama_n_threads_batch(ctx_));
        }
    }

private:
    llama_context * ctx_;
    bool active_ = false;
};

void run_generation(
    const std::shared_ptr<RuntimeSession>& session,
    std::string prompt,
    std::string cache_scope,
    int32_t max_tokens,
    float temperature,
    const uint64_t owner_epoch,
    bool four_thread_pilot
) {
    LOGI("[FORENSIC] [RUN_GENERATION] before session=%" PRId64 " epoch=%" PRIu64
         " prompt_chars=%zu max_tokens=%d",
         session->id,
         owner_epoch,
         prompt.size(),
         max_tokens);
    const auto thread_id = current_thread_id();
    const auto generation_started_at = std::chrono::steady_clock::now();
    auto last_decode_progress_at = generation_started_at;
    auto last_token_emitted_at = generation_started_at;
    int32_t initial_sample_retry_count = 0;

    session->first_token_emitted.store(false, std::memory_order_release);

    struct ThreadGuard {
        std::shared_ptr<RuntimeSession> session;
        uint64_t epoch;
        uint64_t thread_id;
        std::chrono::steady_clock::time_point started_at;

        ~ThreadGuard() {
            session->worker_running.store(false, std::memory_order_release);
            if (session->gen_state.load(std::memory_order_acquire) != kStateCompleted) {
                session->invalidate_prompt_cache("generation_not_completed");
            }
            notify_first_token_waiters(session);
            const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - started_at
            ).count();
            LOGI("[THREAD_FINISH] session=%" PRId64 " epoch=%" PRIu64 " thread_id=%" PRIu64
                 " elapsed_ms=%lld state=%d",
                 session->id,
                 epoch,
                 thread_id,
                 static_cast<long long>(elapsed),
                 session->gen_state.load(std::memory_order_acquire));
        }
    } guard{session, owner_epoch, thread_id, generation_started_at};

    LOGI("[FORENSIC] [THREAD_START] before session=%" PRId64 " epoch=%" PRIu64,
         session->id,
         owner_epoch);
    LOGI("[THREAD_START] session=%" PRId64 " epoch=%" PRIu64 " thread_id=%" PRIu64,
         session->id,
         owner_epoch,
         thread_id);
    LOGI("[FORENSIC] [THREAD_START] after session=%" PRId64 " epoch=%" PRIu64 " thread_id=%" PRIu64,
         session->id,
         owner_epoch,
         thread_id);
    LOGI("[SESSION_START_GEN] session=%" PRId64 " epoch=%" PRIu64 " prompt_chars=%zu max_tokens=%d temp=%.3f",
         session->id,
         owner_epoch,
         prompt.size(),
         max_tokens,
         static_cast<double>(temperature));

    auto [model, ctx] = session->snapshot_native_handles();
    if (model == nullptr || ctx == nullptr) {
        session->set_error("Session native resources unavailable");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "missing_native_resources");
        return;
    }

    // Constructed after ThreadGuard: restores before worker_running=false.
    ScopedFourThreadPilot thread_pilot(ctx);
    if (four_thread_pilot) {
        if (session->telemetry_gpu_layers != 5 || llama_n_ctx(ctx) != 1536 ||
            llama_n_batch(ctx) != 64 || llama_n_ubatch(ctx) != 16 ||
            !thread_pilot.activate()) {
            session->set_error("Four-thread pilot geometry unavailable; no generation started");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "stock_chat_thread_pilot_refused");
            return;
        }
        LOGI("[NATIVE_STOCK_CHAT_THREAD_PILOT] gpu_layers=5 n_ctx=1536 n_batch=64 n_ubatch=16 threads=%d batch_threads=%d",
             llama_n_threads(ctx), llama_n_threads_batch(ctx));
    }

    const llama_vocab* vocab = llama_model_get_vocab(model);
    if (vocab == nullptr) {
        session->set_error("Vocabulary unavailable");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "vocab_unavailable");
        return;
    }
    const ChatTemplateControlTokenIds chat_template_control_tokens =
        resolve_chat_template_control_token_ids(vocab);
#ifndef NDEBUG
    const llama_token bos_id = llama_vocab_bos(vocab);
    const llama_token eos_id = llama_vocab_eos(vocab);
    const llama_token eot_id = llama_vocab_eot(vocab);
    LOGI("[FORENSIC_VOCAB] session=%" PRId64 " bos=%d eos=%d eot=%d",
         session->id,
         static_cast<int>(bos_id),
         static_cast<int>(eos_id),
         static_cast<int>(eot_id));
    for (size_t i = 0; i < std::size(kChatTemplateControlTokens); ++i) {
        const auto& ct = chat_template_control_tokens.token_ids[i];
        char piece_check[128] = {0};
        int decoded_len = -1;
        if (ct.resolved) {
            decoded_len = decode_token_piece(
                vocab,
                ct.token_id,
                piece_check,
                static_cast<int32_t>(sizeof(piece_check)) - 1
            );
            if (decoded_len >= 0) {
                piece_check[decoded_len] = '\0';
            } else {
                piece_check[0] = '\0';
            }
        }
        LOGI("[FORENSIC_CONTROL_TOKEN] session=%" PRId64
             " token_str=%s resolved=%s token_id=%d decoded_piece=%s decoded_len=%d",
             session->id,
             kChatTemplateControlTokens[i],
             ct.resolved ? "true" : "false",
             ct.resolved ? static_cast<int>(ct.token_id) : -1,
             ct.resolved && decoded_len >= 0 ? piece_check : "",
             decoded_len);
    }
#endif

    const int n_ctx = llama_n_ctx(ctx);
    if (n_ctx <= 0) {
        session->set_error("Invalid context size");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "ctx_size_invalid");
        return;
    }
    const int prefill_n_batch = static_cast<int>(llama_n_batch(ctx));
    if (prefill_n_batch <= 0) {
        session->set_error("Invalid prefill batch size");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "batch_size_invalid");
        return;
    }

    auto tokenize_prompt = [&](const std::string& text, std::vector<llama_token>* out_tokens) {
        std::vector<llama_token> local_tokens(static_cast<size_t>(n_ctx));
        const int token_count = llama_tokenize(
            vocab,
            text.c_str(),
            static_cast<int32_t>(text.size()),
            local_tokens.data(),
            static_cast<int32_t>(local_tokens.size()),
            true,
            true
        );
        if (token_count > 0) {
            local_tokens.resize(static_cast<size_t>(token_count));
            *out_tokens = std::move(local_tokens);
        }
        return token_count;
    };

#ifndef NDEBUG
    LOGI("[PROMPT_DEBUG] Caratteri totali ricevuti da Dart: %zu", prompt.size());
    LOGI("[PROMPT_DEBUG] --- INIZIO PROMPT REALE ---");
    LOGI("%s", prompt.c_str());
    LOGI("[PROMPT_DEBUG] --- FINE PROMPT REALE ---");
#endif

    std::vector<llama_token> tokens;
    int n_tokens = tokenize_prompt(prompt, &tokens);
#ifndef NDEBUG
    for (size_t i = 0; i < tokens.size(); ++i) {
        char tok_piece[128] = {0};
        int tok_len = decode_token_piece(
            vocab,
            tokens[i],
            tok_piece,
            static_cast<int32_t>(sizeof(tok_piece)) - 1
        );
        if (tok_len >= 0) {
            tok_piece[tok_len] = '\0';
        } else {
            tok_piece[0] = '\0';
        }
        const bool is_eog = llama_vocab_is_eog(vocab, tokens[i]);
        LOGI("[FORENSIC_PROMPT_TOKEN] session=%" PRId64 " idx=%d token_id=%d piece=\"%s\" is_eog=%s",
             session->id,
             static_cast<int>(i),
             static_cast<int>(tokens[i]),
             tok_len >= 0 ? tok_piece : "",
             is_eog ? "true" : "false");
    }
#endif
    LOGI("[TOKENIZE] session=%" PRId64 " epoch=%" PRIu64 " prompt_chars=%zu token_count=%d",
         session->id,
         owner_epoch,
         prompt.size(),
         n_tokens);

    if (n_tokens < 0) {
        // llama_tokenize returns the negative required capacity when the
        // prompt does not fit. Never replace the user's conversation with a
        // canned fallback prompt: report the actual capacity failure.
        session->set_error("Prompt exceeds native context capacity");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "prompt_context_exceeded");
        return;
    }

    if (n_tokens == 0) {
        LOGI("[PROMPT_FALLBACK] session=%" PRId64 " epoch=%" PRIu64
             " reason=short_or_empty_prompt original_chars=%zu fallback=%s",
             session->id,
             owner_epoch,
             prompt.size(),
             kFallbackPrompt);
        prompt = kFallbackPrompt;
        n_tokens = tokenize_prompt(prompt, &tokens);
    }

    if (n_tokens <= 0) {
        session->set_error("Tokenisation failed");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "tokenize_failed");
        return;
    }

    const auto cache_snapshot = session->prompt_cache_snapshot();
    llama_memory_t memory = llama_get_memory(ctx);
    int32_t reused_tokens = 0;
    const char* reuse_reason = "cold_cache";

    const bool exact_regeneration =
        cache_snapshot.valid &&
        cache_snapshot.scope == cache_scope &&
        cache_snapshot.prompt_tokens == tokens;

    if (cache_scope.empty()) {
        reuse_reason = "scope_missing";
    } else if (!cache_snapshot.valid) {
        reuse_reason = "cache_invalid";
    } else if (cache_snapshot.scope != cache_scope) {
        reuse_reason = "scope_changed";
    } else if (exact_regeneration) {
        // Regeneration must be deterministic from a clean prompt prefill.
        reuse_reason = "exact_prompt_regeneration";
    } else {
        const size_t max_common = std::min(
            cache_snapshot.kv_tokens.size(),
            tokens.size()
        );
        size_t common = 0;
        while (common < max_common &&
               cache_snapshot.kv_tokens[common] == tokens[common]) {
            ++common;
        }

        // Replay at least the final prompt token so llama.cpp computes logits
        // for the exact new prompt boundary. This also guarantees a non-empty
        // prefill batch.
        const size_t max_reusable =
            tokens.size() > 1 ? tokens.size() - 1 : 0;
        reused_tokens = static_cast<int32_t>(std::min(common, max_reusable));

        if (reused_tokens > 0) {
            if (llama_memory_seq_rm(memory, 0, reused_tokens, -1)) {
                reuse_reason = "verified_prefix";
            } else {
                reused_tokens = 0;
                reuse_reason = "partial_remove_unsupported";
            }
        } else {
            reuse_reason = "prefix_diverged";
        }
    }

    if (reused_tokens == 0) {
        llama_memory_clear(memory, true);
    }

    const int32_t prefilled_tokens = n_tokens - reused_tokens;
    session->telemetry_reused_tokens.store(
        reused_tokens,
        std::memory_order_relaxed
    );
    session->telemetry_prefilled_tokens.store(
        prefilled_tokens,
        std::memory_order_relaxed
    );
    LOGI("[KV_CACHE_REUSE] session=%" PRId64 " scope=%s reason=%s"
         " reused_tokens=%d prefilled_tokens=%d prompt_tokens=%d",
         session->id,
         cache_scope.empty() ? "none" : "logical_session",
         reuse_reason,
         reused_tokens,
         prefilled_tokens,
         n_tokens);

    std::vector<llama_token> kv_sequence_tokens(tokens);

    LOGI("[FORENSIC] [THREAD_PREFILL_BEGIN] before session=%" PRId64 " epoch=%" PRIu64,
         session->id,
         owner_epoch);
    LOGI("[THREAD_PREFILL_BEGIN] session=%" PRId64 " epoch=%" PRIu64 " prompt_tokens=%d",
         session->id,
         owner_epoch,
         n_tokens);
    LOGI("[FORENSIC_BATCH_PARAMS] session=%" PRId64 " epoch=%" PRIu64
         " stage=prefill prompt_tokens=%d n_batch=%d n_ctx=%d",
         session->id,
         owner_epoch,
         n_tokens,
         prefill_n_batch,
         n_ctx);
    LOGI("[FORENSIC] [THREAD_PREFILL_BEGIN] after session=%" PRId64 " epoch=%" PRIu64
         " prompt_tokens=%d",
         session->id,
         owner_epoch,
         n_tokens);

    // n_ctx is total sequence capacity; n_batch is the per-decode limit.
    // Submitting the complete prompt above n_batch triggers GGML_ASSERT.
    BatchGuard prefill_batch(
        std::min(prefilled_tokens, prefill_n_batch),
        0,
        1
    );
    if (!prefill_batch.initialized) {
        session->set_error("Failed to allocate prefill batch");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "prefill_batch_alloc_failed");
        return;
    }

    const auto prefill_started_at = std::chrono::steady_clock::now();
    int prefill_status = 0;
    int64_t prefill_decode_count = 0;
    int64_t prefill_decode_total_us = 0;
    int64_t prefill_decode_max_us = 0;
    for (int32_t offset = reused_tokens; offset < n_tokens;) {
        if (session->cancel_requested.load(std::memory_order_acquire) ||
            session->epoch.load(std::memory_order_acquire) != owner_epoch) {
            set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancelled_prefill");
            return;
        }
        const int32_t count = std::min(prefill_n_batch, n_tokens - offset);
        for (int32_t i = 0; i < count; ++i) {
            const int32_t position = offset + i;
            prefill_batch.batch.token[i] = tokens[static_cast<size_t>(position)];
            prefill_batch.batch.pos[i] = position;
            prefill_batch.batch.n_seq_id[i] = 1;
            prefill_batch.batch.seq_id[i][0] = 0;
            prefill_batch.batch.logits[i] = (position == n_tokens - 1) ? 1 : 0;
        }
        prefill_batch.batch.n_tokens = count;
        LOGI("[FORENSIC_BEFORE_LLAMA_DECODE] session=%" PRId64 " epoch=%" PRIu64
             " stage=prefill batch_n_tokens=%d n_batch=%d n_ctx=%d offset=%d",
             session->id, owner_epoch, count, prefill_n_batch, n_ctx, offset);
        const auto prefill_decode_started_at = std::chrono::steady_clock::now();
        prefill_status = llama_decode(ctx, prefill_batch.batch);
        const auto prefill_decode_us = std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now() - prefill_decode_started_at).count();
        if (prefill_status == 0) session->telemetry_decode_calls.fetch_add(1, std::memory_order_relaxed);
        if (session->cancel_requested.load(std::memory_order_acquire)) {
            set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancelled_during_prefill");
            return;
        }
        LOGI("[FORENSIC_AFTER_LLAMA_DECODE] session=%" PRId64 " epoch=%" PRIu64
             " stage=prefill status=%d batch_n_tokens=%d offset=%d",
             session->id, owner_epoch, prefill_status, count, offset);
        if (prefill_status != 0) {
            session->set_error("Prompt prefill decode failed");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "prefill_decode_failed");
            return;
        }
        ++prefill_decode_count;
        prefill_decode_total_us += prefill_decode_us;
        prefill_decode_max_us = std::max(prefill_decode_max_us, static_cast<int64_t>(prefill_decode_us));
        offset += count;
    }

    const auto prefill_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - prefill_started_at
    ).count();
    session->telemetry_prefill_ms.store(
        static_cast<int64_t>(prefill_ms),
        std::memory_order_relaxed
    );
    LOGI("[FORENSIC] [THREAD_PREFILL_OK] before session=%" PRId64 " epoch=%" PRIu64,
         session->id,
         owner_epoch);
    LOGI("[THREAD_PREFILL_OK] session=%" PRId64 " epoch=%" PRIu64
         " status=%d prefill_ms=%lld reused_tokens=%d prefilled_tokens=%d",
         session->id,
         owner_epoch,
         prefill_status,
         static_cast<long long>(prefill_ms),
         reused_tokens,
         prefilled_tokens);
    LOGI("[FORENSIC] [THREAD_PREFILL_OK] after session=%" PRId64 " epoch=%" PRIu64
         " status=%d prefill_ms=%lld",
         session->id,
         owner_epoch,
         prefill_status,
         static_cast<long long>(prefill_ms));

    if (session->epoch.load(std::memory_order_acquire) != owner_epoch) {
        LOGI("[STALE_WORKER_EXIT] session=%" PRId64 " epoch=%" PRIu64 " reason=pre_loop_epoch_mismatch",
             session->id,
             owner_epoch);
        set_state_if_epoch(session, kStateCancelled, owner_epoch, "stale_worker_pre_loop");
        return;
    }
    if (session->cancel_requested.load(std::memory_order_acquire)) {
        set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancel_before_decode_loop");
        return;
    }

    session->telemetry_prefill_decode_total_us.store(prefill_decode_total_us, std::memory_order_relaxed);
    session->telemetry_prefill_decode_max_us.store(prefill_decode_max_us, std::memory_order_relaxed);
    session->telemetry_prefill_decode_count.store(prefill_decode_count, std::memory_order_release);

    llama_sampler_chain_params sampler_params = llama_sampler_chain_default_params();
    SamplerPtr sampler(llama_sampler_chain_init(sampler_params), &llama_sampler_free);
    if (!sampler) {
        session->set_error("Failed to allocate sampler");
        set_state_if_epoch(session, kStateFailed, owner_epoch, "sampler_alloc_failed");
        return;
    }

    // Penalizza le ripetizioni sugli ultimi 64 token: mitiga i loop di eco
    // osservati sui modelli piccoli/distillati (es. DeepSeek-R1-Distill-1.5B).
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_penalties(
        /* penalty_last_n */ 64,
        /* penalty_repeat */ 1.1f,
        /* penalty_freq   */ 0.0f,
        /* penalty_present*/ 0.0f));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_k(40));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_p(0.9f, 1));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(temperature));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

    int32_t n_cur = n_tokens;
    int32_t n_decode = 0;
    bool eos_reached = false;

    while (n_decode < std::min(max_tokens, kMaxGeneratedTokens)) {
        if (session->epoch.load(std::memory_order_acquire) != owner_epoch) {
            LOGI("[STALE_WORKER_EXIT] session=%" PRId64 " epoch=%" PRIu64 " reason=decode_loop_epoch_mismatch",
                 session->id,
                 owner_epoch);
            set_state_if_epoch(session, kStateCancelled, owner_epoch, "stale_worker_decode_loop");
            return;
        }
        if (session->cancel_requested.load(std::memory_order_acquire)) {
            set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancelled_decode_loop");
            LOGI("[CANCEL] session=%" PRId64 " epoch=%" PRIu64 " token_count=%d",
                 session->id,
                 owner_epoch,
                 n_decode);
            return;
        }

        const auto now = std::chrono::steady_clock::now();
        const auto stall_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            now - last_decode_progress_at
        ).count();
        if (stall_ms > kDecodeStallLogMillis) {
            LOGE("[STALL_WARNING] session=%" PRId64 " epoch=%" PRIu64 " stall_detected=true stall_ms=%lld"
                 " queue_size=%zu tokens=%d",
                 session->id,
                 owner_epoch,
                 static_cast<long long>(stall_ms),
                 session->queue_size_snapshot(),
                 n_decode);
            last_decode_progress_at = now;
        }

        llama_token next_token = llama_sampler_sample(sampler.get(), ctx, -1);
        if (next_token < 0) {
            if (!session->first_token_emitted.load(std::memory_order_acquire) &&
                initial_sample_retry_count < kMaxInitialSampleRetries) {
                ++initial_sample_retry_count;
                LOGI("[FIRST_TOKEN_RETRY] session=%" PRId64 " epoch=%" PRIu64
                     " reason=invalid_sample retry=%d",
                     session->id,
                     owner_epoch,
                     initial_sample_retry_count);
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
                continue;
            }
            session->set_error("Invalid sample after max retries before first token");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "invalid_sample_before_first_token");
            notify_first_token_waiters(session);
            return;
        }

        // llama_sampler_sample already accepts the selected token into the chain.
        // Accepting it again would halve the effective 64-token penalty history.

        if (llama_vocab_is_eog(vocab, next_token)) {
            if (!session->first_token_emitted.load(std::memory_order_acquire) &&
                initial_sample_retry_count < kMaxInitialSampleRetries) {
                ++initial_sample_retry_count;
                LOGI("[FIRST_TOKEN_RETRY] session=%" PRId64 " epoch=%" PRIu64
                     " reason=immediate_eos retry=%d",
                     session->id,
                     owner_epoch,
                     initial_sample_retry_count);
                continue;
            }
            if (!session->first_token_emitted.load(std::memory_order_acquire)) {
                session->set_error("EOS reached after max retries before first token");
                set_state_if_epoch(session, kStateFailed, owner_epoch, "eos_before_first_token");
                notify_first_token_waiters(session);
                return;
            }
            eos_reached = true;
            LOGI("[DECODE] session=%" PRId64 " epoch=%" PRIu64 " eos_reached=true generated=%d",
                 session->id,
                 owner_epoch,
                 n_decode);
            break;
        }

        if (is_chat_template_control_token(chat_template_control_tokens, next_token)) {
            eos_reached = true;
            LOGI("[DECODE] session=%" PRId64 " epoch=%" PRIu64
                 " eos_reached=true generated=%d reason=chat_template_control_token token_id=%d",
                 session->id,
                 owner_epoch,
                 n_decode,
                 static_cast<int>(next_token));
            break;
        }

        char piece_buf[256];
        const int32_t piece_len = decode_token_piece(
            vocab,
            next_token,
            piece_buf,
            static_cast<int32_t>(sizeof(piece_buf)) - 1
        );

        if (piece_len < 0) {
            session->set_error("Failed to decode token piece");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "token_to_piece_failed");
            return;
        }

        if (piece_len > 0) {
            piece_buf[piece_len] = '\0';
            if (looks_like_chat_template_control_piece(piece_buf, piece_len)) {
                eos_reached = true;
                LOGI("[DECODE] session=%" PRId64 " epoch=%" PRIu64
                     " eos_reached=true generated=%d reason=chat_template_control_piece token_id=%d piece=%s",
                     session->id,
                     owner_epoch,
                     n_decode,
                     static_cast<int>(next_token),
                     piece_buf);
                break;
            }
            const auto emit_now = std::chrono::steady_clock::now();
            const auto emit_interval_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                emit_now - last_token_emitted_at
            ).count();
            const size_t queue_size = enqueue_token(
                session,
                std::string(piece_buf, static_cast<size_t>(piece_len)),
                owner_epoch
            );
            last_token_emitted_at = emit_now;
            if (!session->first_token_emitted.exchange(true, std::memory_order_acq_rel)) {
                const auto first_token_latency_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                    emit_now - generation_started_at
                ).count();
                LOGI("[THREAD_FIRST_TOKEN] session=%" PRId64 " epoch=%" PRIu64 " latency_ms=%lld",
                     session->id,
                     owner_epoch,
                     static_cast<long long>(first_token_latency_ms));
                notify_first_token_waiters(session);
            }
            LOGI("[TOKEN_LATENCY] session=%" PRId64 " epoch=%" PRIu64 " token_interval_ms=%lld",
                 session->id,
                 owner_epoch,
                 static_cast<long long>(emit_interval_ms));
            const auto total_elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                emit_now - generation_started_at
            ).count();
            const int emitted_tokens = n_decode + 1;
            const double throughput = total_elapsed_ms > 0
                ? (static_cast<double>(emitted_tokens) * 1000.0 / static_cast<double>(total_elapsed_ms))
                : 0.0;
            LOGI("[TOKEN_THROUGHPUT] session=%" PRId64 " epoch=%" PRIu64 " tokens=%d elapsed_ms=%lld tokens_per_sec=%.3f",
                 session->id,
                 owner_epoch,
                 emitted_tokens,
                 static_cast<long long>(total_elapsed_ms),
                 throughput);
            LOGI("[TOKEN] session=%" PRId64 " epoch=%" PRIu64 " token_id=%d chars=%d"
                 " queue_size=%zu emit_interval_ms=%lld overflow_count=%" PRId64,
                 session->id,
                 owner_epoch,
                 static_cast<int>(next_token),
                 static_cast<int>(piece_len),
                 queue_size,
                 static_cast<long long>(emit_interval_ms),
                 session->queue_overflow_count.load(std::memory_order_acquire));
        }

        BatchGuard step_batch(1, 0, 1);
        if (!step_batch.initialized) {
            session->set_error("Failed to allocate decode batch");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "decode_batch_alloc_failed");
            return;
        }

        step_batch.batch.token[0] = next_token;
        step_batch.batch.pos[0] = n_cur;
        step_batch.batch.n_seq_id[0] = 1;
        step_batch.batch.seq_id[0][0] = 0;
        step_batch.batch.logits[0] = 1;
        step_batch.batch.n_tokens = 1;

        const int decode_status = llama_decode(ctx, step_batch.batch);
        if (decode_status == 0) session->telemetry_decode_calls.fetch_add(1, std::memory_order_relaxed);
        if (session->cancel_requested.load(std::memory_order_acquire)) {
            set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancelled_during_decode");
            return;
        }
        if (decode_status != 0) {
            session->set_error("Token decode step failed");
            set_state_if_epoch(session, kStateFailed, owner_epoch, "decode_step_failed");
            return;
        }

        kv_sequence_tokens.push_back(next_token);

        ++n_cur;
        ++n_decode;
        last_decode_progress_at = std::chrono::steady_clock::now();
        LOGI("[DECODE] session=%" PRId64 " epoch=%" PRIu64 " decode_step_ok token_index=%d",
             session->id,
             owner_epoch,
             n_decode);
    }

    if (session->cancel_requested.load(std::memory_order_acquire)) {
        set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancelled_before_cache_commit");
        session->invalidate_prompt_cache("cancelled_before_cache_commit");
        return;
    }

    if (cache_scope.empty()) {
        session->invalidate_prompt_cache("scope_missing");
    } else {
        session->store_prompt_cache(cache_scope, tokens, kv_sequence_tokens);
        LOGI("[KV_CACHE_STORE] session=%" PRId64
             " scope=logical_session prompt_tokens=%zu kv_tokens=%zu",
             session->id,
             tokens.size(),
             kv_sequence_tokens.size());
    }

    set_state_if_epoch(session, kStateCompleted, owner_epoch, "generation_completed");
    LOGI("[DECODE] session=%" PRId64 " epoch=%" PRIu64 " decode_loop_end eos=%s generated=%d",
         session->id,
         owner_epoch,
         eos_reached ? "true" : "false",
         n_decode);
}

}  // namespace

extern "C" {

void llb_init_backend(void) {
    std::call_once(g_backend_init_once, []() {
        llama_log_set(telemetry_log, nullptr);
        llama_backend_init();
        g_backend_initialized.store(true, std::memory_order_release);
        LOGI("[SESSION_CREATE_BEGIN] backend_initialized=true");
    });
}

const char* llb_gpu_backend_name(void) {
#if defined(GGML_USE_VULKAN) || defined(GGML_VULKAN)
    return "VULKAN";
#elif defined(GGML_USE_OPENCL) || defined(GGML_OPENCL)
    return "OPENCL";
#else
    return "CPU_FALLBACK";
#endif
}

const char* llb_gpu_backend_reason(void) {
#if defined(GGML_USE_VULKAN) || defined(GGML_VULKAN)
    return "reason=backend_vulkan_enabled";
#elif defined(GGML_USE_OPENCL) || defined(GGML_OPENCL)
    return "reason=backend_opencl_enabled";
#else
    return "reason=compile_without_vulkan";
#endif
}

int64_t llb_create_session(
    const char* model_path, int32_t n_ctx, int32_t n_threads, int32_t n_gpu_layers
) {
    return llb_create_session_ex(model_path, n_ctx, n_threads, n_gpu_layers, 512,
                                 n_gpu_layers > 0 ? 512 : 128);
}

static int64_t create_session_impl(
    const char* model_path, int32_t n_ctx, int32_t n_threads,
    int32_t n_gpu_layers, int32_t n_batch, int32_t n_ubatch,
    bool require_vulkan
) {
    llb_init_backend();
    set_global_error("");

    if (model_path == nullptr || std::strlen(model_path) == 0) {
        set_global_error("Model path is empty");
        // CORRETTO: Sostituito %[INCORRETTO] con macro standard PRId64 e rimosso l'ambiguità sullo stack.
        LOGE("[ERROR] [SESSION_CREATE_BEGIN] model_path_empty");
        return -1;
    }

    struct stat model_stat;
    const bool model_exists = stat(model_path, &model_stat) == 0;
    const bool model_readable = access(model_path, R_OK) == 0;
    const int64_t model_size = model_exists ? static_cast<int64_t>(model_stat.st_size) : -1;

    const int32_t effective_gpu_layers = n_gpu_layers < 0 ? 0 : n_gpu_layers;

    LOGI("[SESSION_CREATE_BEGIN] model_path=%s n_ctx=%d n_threads=%d n_gpu_layers=%d",
         model_path,
         n_ctx,
         n_threads,
         effective_gpu_layers);
    LOGI("[GPU_BEGIN] model_path=%s requested_gpu_layers=%d", model_path, effective_gpu_layers);
    LOGI("[SESSION_LOAD] model_exists=%s model_readable=%s model_size=%" PRId64,
         model_exists ? "true" : "false",
         model_readable ? "true" : "false",
         model_size);

#if defined(GGML_USE_VULKAN)
    LOGI("[GPU_DETECT] vulkan=enabled requested_gpu_layers=%d", effective_gpu_layers);
#else
    if (effective_gpu_layers > 0) {
        LOGI("[GPU_DETECT] vulkan=disabled requested_gpu_layers=%d effective_gpu_layers=0"
             " reason=GGML_USE_VULKAN_not_compiled fallback=cpu",
             effective_gpu_layers);
    } else {
        LOGI("[GPU_DETECT] vulkan=disabled gpu_layers=0 backend=cpu");
    }
#endif

    if (!model_exists || !model_readable || model_size <= 0) {
        set_global_error("Invalid model file path or unreadable file");
        LOGE("[ERROR] [SESSION_LOAD] invalid_model_file path=%s", model_path);
        return -2;
    }

    // Experimental ABI requires a real Vulkan device before reading weights.
    // Never use the compile-time backend name alone or select a CPU device.
    ggml_backend_dev_t experiment_devices[2] = {nullptr, nullptr};
    std::string experiment_buffer_name;
    if (require_vulkan) {
#if defined(GGML_USE_VULKAN)
        if (effective_gpu_layers <= 0) {
            set_global_error("Vulkan experiment requires positive GPU layers");
            return -7;
        }
        try {
            const auto reg = ggml_backend_reg_by_name("Vulkan");
            if (reg != nullptr) {
                for (size_t i = 0; i < ggml_backend_reg_dev_count(reg); ++i) {
                    const auto dev = ggml_backend_reg_dev_get(reg, i);
                    if (dev == nullptr) continue;
                    const auto type = ggml_backend_dev_type(dev);
                    if (type != GGML_BACKEND_DEVICE_TYPE_GPU &&
                        type != GGML_BACKEND_DEVICE_TYPE_IGPU) continue;
                    // A registered device alone is not proof it can initialize.
                    const auto probe = ggml_backend_dev_init(dev, nullptr);
                    if (probe == nullptr) {
                        set_global_error("Vulkan experiment GPU initialization failed");
                        return -7;
                    }
                    ggml_backend_free(probe);
                    const auto buft = ggml_backend_dev_buffer_type(dev);
                    if (buft == nullptr) {
                        set_global_error("Vulkan experiment GPU buffer type unavailable");
                        return -7;
                    }
                    const char* name = ggml_backend_buft_name(buft);
                    if (name == nullptr || *name == '\0') {
                        set_global_error("Vulkan experiment GPU buffer name unavailable");
                        return -7;
                    }
                    experiment_devices[0] = dev;
                    experiment_buffer_name = name;
                    break;
                }
            }
        } catch (...) {
            set_global_error("Vulkan experiment device preflight failed");
            return -7;
        }
#endif
        if (experiment_devices[0] == nullptr) {
            set_global_error("Vulkan experiment has no initialized GPU device");
            return -7;
        }
    }

    const int64_t session_id = g_next_session_id.fetch_add(1, std::memory_order_acq_rel);
    auto session = std::make_shared<RuntimeSession>(session_id);

    llama_model_params mparams = llama_model_default_params();
#if defined(GGML_USE_VULKAN)
    mparams.n_gpu_layers = effective_gpu_layers;
    LOGI("[GPU_ASSIGN] session=%" PRId64 " n_gpu_layers=%d backend=vulkan",
         session_id, mparams.n_gpu_layers);
#else
    mparams.n_gpu_layers = 0;
    if (effective_gpu_layers > 0) {
        LOGI("[GPU_ASSIGN] session=%" PRId64 " n_gpu_layers=0 requested=%d"
             " reason=vulkan_not_available fallback=cpu",
             session_id, effective_gpu_layers);
    }
#endif
    // An empty device list prevents GPU backend scheduling in CPU mode.
    // Zero model layers alone does not disable host-operation offload.
    static ggml_backend_dev_t cpu_only_devices[] = { nullptr };
    const bool gpu_enabled = mparams.n_gpu_layers > 0;
    if (require_vulkan) {
        mparams.devices = experiment_devices;
    } else if (!gpu_enabled) {
        mparams.devices = cpu_only_devices;
    }
    mparams.use_mmap = true;
    mparams.use_mlock = false;

    {
        std::lock_guard<std::mutex> lock(session->native_mutex);
        loading_gpu_layers = -1;
        required_vulkan_weight_buffer = experiment_buffer_name;
        allocated_vulkan_weights = false;
        struct WeightReceiptReset {
            ~WeightReceiptReset() { required_vulkan_weight_buffer.clear(); }
        } weight_receipt_reset;
        session->model = llama_model_load_from_file(model_path, mparams);
        session->telemetry_gpu_layers = gpu_enabled ? loading_gpu_layers : 0;
    }

    if (session->model == nullptr) {
        session->set_error("Failed to load model");
        LOGE("[ERROR] [SESSION_LOAD] llama_model_load_from_file_failed path=%s", model_path);
        return -3;
    }

    if (require_vulkan && !allocated_vulkan_weights) {
        // The upstream offloaded-layer log alone reflects requested geometry;
        // require a nonempty actual Vulkan weight buffer before creating context.
        session->destroy_native_resources();
        set_global_error("Vulkan experiment found no actual GPU weight buffer");
        return -7;
    }

    llama_context_params cparams = llama_context_default_params();
    const uint32_t effective_n_ctx = static_cast<uint32_t>(n_ctx > 0 ? n_ctx : 2048);
    const int32_t effective_n_threads = n_threads > 0 ? n_threads : 2;
    const uint32_t kPrefillBatchSize = static_cast<uint32_t>(std::clamp(n_batch, 32, 512));
    cparams.n_ctx = effective_n_ctx;
    cparams.n_threads = effective_n_threads;
    cparams.n_threads_batch = effective_n_threads;
    cparams.n_batch = kPrefillBatchSize;
    // Bound CPU compute workspace independently of the logical decode batch.
    // Keep context capacity and the prompt/token budget unchanged.
    cparams.n_ubatch = static_cast<uint32_t>(std::clamp(n_ubatch, 16, static_cast<int>(kPrefillBatchSize)));
    // RuntimeSession owns this atomic for the entire context lifetime. Release
    // joins the generation worker before freeing the context and its callback.
    cparams.abort_callback = [](void* data) -> bool {
        return static_cast<std::atomic<bool>*>(data)->load(std::memory_order_acquire);
    };
    cparams.abort_callback_data = &session->cancel_requested;
    cparams.embeddings = false;
    cparams.offload_kqv = gpu_enabled;
    cparams.op_offload = gpu_enabled;
    LOGI("[LOCAL_EXECUTION_CONFIG] backend=%s gpu_layers=%d n_ctx=%u n_batch=%u n_ubatch=%u",
         gpu_enabled ? "VULKAN" : "CPU", mparams.n_gpu_layers,
         cparams.n_ctx, cparams.n_batch, cparams.n_ubatch);
    LOGI("[FORENSIC_CTX_PARAMS] session=%" PRId64
         " requested_n_ctx=%d effective_n_ctx=%u requested_n_threads=%d effective_n_threads=%d"
         " n_batch=%u n_ubatch=%u",
         session_id,
         n_ctx,
         effective_n_ctx,
         n_threads,
         effective_n_threads,
         cparams.n_batch,
         cparams.n_ubatch);
    LOGI("[GPU_DEVICE_FOUND] backend=%s", llb_gpu_backend_name());
    LOGI("[GPU_BACKEND] type=%s %s", llb_gpu_backend_name(), llb_gpu_backend_reason());
    LOGI("[GPU_SELECTED] backend=%s requested_gpu_layers=%d", llb_gpu_backend_name(), effective_gpu_layers);
    LOGI("[GPU_MEMORY] backend=%s model_size=%" PRId64, llb_gpu_backend_name(), model_size);
    LOGI("[GPU_THREADS] backend=%s n_threads=%d", llb_gpu_backend_name(), effective_n_threads);

    {
        std::lock_guard<std::mutex> lock(session->native_mutex);
        session->ctx = llama_init_from_model(session->model, cparams);
    }

    if (session->ctx == nullptr) {
        session->set_error("Failed to create context");
        session->destroy_native_resources();
        LOGE("[ERROR] [SESSION_LOAD] llama_init_from_model_failed");
        return -4;
    }

    session->telemetry_ctx = static_cast<int>(llama_n_ctx(session->ctx));
    session->telemetry_batch = static_cast<int>(llama_n_batch(session->ctx));
    session->telemetry_ubatch = static_cast<int>(llama_n_ubatch(session->ctx));
    session->telemetry_threads = llama_n_threads(session->ctx);
    session->telemetry_batch_threads = llama_n_threads_batch(session->ctx);
    const llama_vocab* vocab = llama_model_get_vocab(session->model);
    const int ctx_size = llama_n_ctx(session->ctx);
    char model_desc[512] = {0};
    const int model_desc_len = llama_model_desc(session->model, model_desc, static_cast<int32_t>(sizeof(model_desc)));

    LOGI("[SESSION_LOAD] bootstrap_vocab=%s ctx_size=%d model_desc_len=%d",
         vocab != nullptr ? "ok" : "null",
         ctx_size,
         model_desc_len);

    if (vocab == nullptr || ctx_size <= 0 || model_desc_len <= 0) {
        session->set_error("Bootstrap verification failed");
        session->destroy_native_resources();
        LOGE("[ERROR] [SESSION_LOAD] bootstrap_verification_failed");
        return -5;
    }

    LOGI("[SESSION_LOAD] model_desc=%s", model_desc);
    LOGI("[SESSION_LOAD] bos_id=%d eos_id=%d",
         static_cast<int>(llama_vocab_bos(vocab)),
         static_cast<int>(llama_vocab_eos(vocab)));

    session->clear_error();
    session->gen_state.store(kStateCompleted, std::memory_order_release);

    {
        std::lock_guard<std::mutex> lock(g_registry_mutex);
        g_sessions[session_id] = session;
    }

    LOGI("[SESSION_CREATE_OK] session=%" PRId64 " created=true", session_id);
    LOGI("[GPU_EXIT] backend=%s", llb_gpu_backend_name());
    return session_id;
}

int64_t llb_create_session_ex(
    const char* model_path, int32_t n_ctx, int32_t n_threads,
    int32_t n_gpu_layers, int32_t n_batch, int32_t n_ubatch
) {
    return create_session_impl(model_path, n_ctx, n_threads, n_gpu_layers,
                               n_batch, n_ubatch, false);
}

int64_t llb_create_session_ex_vulkan_required(
    const char* model_path, int32_t n_ctx, int32_t n_threads,
    int32_t n_gpu_layers, int32_t n_batch, int32_t n_ubatch
) {
    return create_session_impl(model_path, n_ctx, n_threads, n_gpu_layers,
                               n_batch, n_ubatch, true);
}

static int32_t start_gen_scoped_impl(
    int64_t session_id,
    const char* prompt,
    const char* cache_scope,
    int32_t max_tokens,
    float temperature,
    bool four_thread_pilot
) {
    LOGI("[FORENSIC] [LLB_SESSION_START_GEN] before session=%" PRId64 " max_tokens=%d temp=%.3f",
         session_id,
         max_tokens,
         static_cast<double>(temperature));
    set_global_error("");
    auto session = find_session(session_id);
    if (session == nullptr) {
        set_global_error("Session not found");
        LOGE("[ERROR] [GEN_START] session_not_found session=%" PRId64, session_id);
        return -1;
    }

    if (!session->has_native_resources()) {
        session->set_error("Session native resources not active");
        return -2;
    }

    if (max_tokens <= 0) {
        session->set_error("max_tokens must be > 0");
        LOGE("[ERROR] [GEN_START] invalid_max_tokens session=%" PRId64 " value=%d",
             session_id,
             max_tokens);
        return -4;
    }

#ifndef NDEBUG
    log_prompt_forensics(prompt);
#endif
#ifndef NDEBUG
    LOGI("[FORENSIC_STOP_SEQUENCES] tokens=%s", format_stop_token_list().c_str());
#endif

    std::lock_guard<std::mutex> lock(session->generation_mutex);

    LOGI("[CANCEL_REQUEST] session=%" PRId64 " reason=restart_generation", session_id);
    const bool interrupted_previous_generation =
        session->worker_running.load(std::memory_order_acquire);
    session->cancel_requested.store(true, std::memory_order_release);
    if (session->gen_thread.joinable()) {
        LOGI("[CLEANUP_JOIN] session=%" PRId64 " join_previous_generation=true", session_id);
        session->gen_thread.join();
    }
    if (interrupted_previous_generation) {
        session->invalidate_prompt_cache("restart_interrupted_generation");
    }

    session->reset_prefill_decode_summary();
    session->clear_queue();
    session->cancel_requested.store(false, std::memory_order_release);
    session->first_token_emitted.store(false, std::memory_order_release);
    session->clear_error();

    const uint64_t owner_epoch = session->epoch.fetch_add(1, std::memory_order_acq_rel) + 1;
    session->gen_state.store(kStateGenerating, std::memory_order_release);
    notify_first_token_waiters(session);

    const std::string sanitized_prompt = sanitize_prompt_for_generation(prompt);
    const std::string normalized_cache_scope =
        cache_scope == nullptr ? std::string() : std::string(cache_scope);
    if (prompt == nullptr || sanitized_prompt != std::string(prompt)) {
        LOGI("[PROMPT_FALLBACK] session=%" PRId64 " reason=start_gen_sanitized fallback=%s",
             session_id,
             sanitized_prompt.c_str());
    }

    LOGI("[SESSION_START_GEN] session=%" PRId64 " epoch=%" PRIu64 " max_tokens=%d temp=%.3f",
         session_id,
         owner_epoch,
         max_tokens,
         static_cast<double>(temperature));

    try {
        LOGI("[FORENSIC] [RUN_GENERATION_SPAWN] before session=%" PRId64 " epoch=%" PRIu64,
             session_id,
             owner_epoch);
        // Publish before spawning: cancellation/shutdown must also see the
        // interval before the new thread reaches run_generation.
        session->worker_running.store(true, std::memory_order_release);
        session->gen_thread = std::thread(
            run_generation,
            session,
            sanitized_prompt,
            normalized_cache_scope,
            max_tokens,
            temperature,
            owner_epoch,
            four_thread_pilot
        );
        LOGI("[FORENSIC] [RUN_GENERATION_SPAWN] after session=%" PRId64 " epoch=%" PRIu64,
             session_id,
             owner_epoch);
    } catch (const std::exception& error) {
        session->worker_running.store(false, std::memory_order_release);
        session->set_error(error.what());
        session->gen_state.store(kStateFailed, std::memory_order_release);
        // CORRETTO: Cambiato da %ld a %" PRId64 " per impedire la corruzione dei caratteri iniziali nello stack
        LOGE("[ERROR] [THREAD_START] session=%" PRId64 " spawn_failed=%s",
             session_id,
             error.what());
        return -5;
    }

    LOGI("[FORENSIC] [LLB_SESSION_START_GEN] after session=%" PRId64 " epoch=%" PRIu64 " result=0",
         session_id,
         owner_epoch);
    return 0;
}

int32_t llb_session_start_gen_scoped(
    int64_t session_id, const char* prompt, const char* cache_scope,
    int32_t max_tokens, float temperature
) {
    return start_gen_scoped_impl(session_id, prompt, cache_scope, max_tokens, temperature, false);
}

int32_t llb_session_start_gen(
    int64_t session_id,
    const char* prompt,
    int32_t max_tokens,
    float temperature
) {
    // Legacy callers intentionally use a cold cache because they do not carry
    // logical-session identity.
    return llb_session_start_gen_scoped(
        session_id,
        prompt,
        nullptr,
        max_tokens,
        temperature
    );
}

int32_t llb_session_poll_token(
    int64_t session_id,
    char* buf,
    int32_t buf_size
) {
    auto session = find_session(session_id);
    if (session == nullptr) {
        set_global_error("Session not found");
        LOGE("[ERROR] [TOKEN] session_not_found session=%" PRId64, session_id);
        return -1;
    }

    if (buf == nullptr || buf_size <= 0) {
        session->set_error("Invalid token buffer");
        return -1;
    }

    const uint64_t current_epoch = session->epoch.load(std::memory_order_acquire);

    auto try_pop_token = [&]() -> int32_t {
        std::lock_guard<std::mutex> lock(session->queue_mutex);

        while (!session->token_queue.empty()) {
            const uint64_t entry_epoch = session->token_queue.front().epoch;
            if (entry_epoch == current_epoch) {
                break;
            }
            if (entry_epoch > current_epoch) {
                return 0;
            }
            session->token_queue.pop_front();
            const auto dropped = ++session->stale_drop_count;
            LOGI("[QUEUE_DROP_OLD_EPOCH] session=%" PRId64 " stale_drop_count=%" PRId64,
                 session_id,
                 dropped);
        }

        if (!session->token_queue.empty()) {
            TokenEntry entry = std::move(session->token_queue.front());
            session->token_queue.pop_front();

            const auto copy_len = static_cast<int32_t>(std::min(
                static_cast<size_t>(buf_size - 1),
                entry.piece.size()
            ));
            std::memcpy(buf, entry.piece.data(), static_cast<size_t>(copy_len));
            buf[copy_len] = '\0';

            const auto queued_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - entry.emitted_at
            ).count();
            LOGI("[TOKEN] session=%" PRId64 " polled=true chars=%d queue_size=%zu queued_ms=%lld"
                 " overflow_count=%" PRId64,
                 session_id,
                 copy_len,
                 session->token_queue.size(),
                 static_cast<long long>(queued_ms),
                 session->queue_overflow_count.load(std::memory_order_acquire));
            return 1;
        }
        return 0;
    };

    if (try_pop_token() == 1) {
        return 1;
    }

    if (!session->first_token_emitted.load(std::memory_order_acquire) &&
        session->gen_state.load(std::memory_order_acquire) == kStateGenerating &&
        session->epoch.load(std::memory_order_acquire) == current_epoch) {
        std::unique_lock<std::mutex> wait_lock(session->first_token_mutex);
        session->first_token_cv.wait_for(
            wait_lock,
            std::chrono::milliseconds(kFirstTokenPollWaitMillis),
            [&]() {
                return session->first_token_emitted.load(std::memory_order_acquire) ||
                       session->gen_state.load(std::memory_order_acquire) != kStateGenerating ||
                       session->epoch.load(std::memory_order_acquire) != current_epoch;
            }
        );
        if (try_pop_token() == 1) {
            return 1;
        }
    }

    const int state = session->gen_state.load(std::memory_order_acquire);
    if (state == kStateCompleted) {
        LOGI("[DECODE] session=%" PRId64 " poll_state=completed", session_id);
        return 2;
    }
    if (state == kStateCancelled) {
        LOGI("[CANCEL] session=%" PRId64 " poll_state=cancelled", session_id);
        return -99;
    }
    if (state == kStateFailed) {
        LOGE("[ERROR] [DECODE] session=%" PRId64 " poll_state=failed error=%s",
             session_id,
             session->get_error_copy().c_str());
        return -1;
    }

    return 0;
}

void llb_session_cancel(int64_t session_id) {
    auto session = find_session(session_id);
    if (session == nullptr) {
        LOGE("[ERROR] [CANCEL] session_not_found session=%" PRId64, session_id);
        return;
    }

    LOGI("[CANCEL_REQUEST] session=%" PRId64 " requested=true", session_id);
    session->invalidate_prompt_cache("explicit_cancel");
    session->cancel_requested.store(true, std::memory_order_release);
    const uint64_t owner_epoch = session->epoch.load(std::memory_order_acquire);
    set_state_if_epoch(session, kStateCancelled, owner_epoch, "cancel_requested_api");
    notify_first_token_waiters(session);
    LOGI("[CANCEL] session=%" PRId64 " requested=true epoch=%" PRIu64,
         session_id,
         owner_epoch);
}

void llb_release_session(int64_t session_id) {
    auto session = remove_session(session_id);
    if (session == nullptr) {
        LOGI("[SESSION_DESTROY] session=%" PRId64 " already_released=true", session_id);
        return;
    }

    LOGI("[SESSION_DESTROY] session=%" PRId64 " releasing=true", session_id);

    session->cancel_requested.store(true, std::memory_order_release);
    session->gen_state.store(kStateCancelled, std::memory_order_release);
    notify_first_token_waiters(session);

    LOGI("[SESSION_RELEASE_WAIT_BEGIN] session=%" PRId64, session_id);

    {
        std::lock_guard<std::mutex> lock(session->generation_mutex);
        if (session->gen_thread.joinable()) {
            LOGI("[SESSION_NATIVE_THREAD_JOIN] session=%" PRId64 " joining=true", session_id);
            session->gen_thread.join();
        }
    }

    session->clear_queue();
    session->destroy_native_resources();

    LOGI("[SESSION_RELEASE_WAIT_END] session=%" PRId64 " destroyed=true", session_id);
}

int32_t llb_session_is_active(int64_t session_id) {
    auto session = find_session(session_id);
    if (session == nullptr) {
        return 0;
    }
    return session->has_native_resources() ? 1 : 0;
}

int32_t llb_session_is_generating(int64_t session_id) {
    auto session = find_session(session_id);
    return session != nullptr &&
        session->worker_running.load(std::memory_order_acquire) ? 1 : 0;
}

const char* llb_session_last_error(int64_t session_id) {
    auto session = find_session(session_id);
    if (session == nullptr) {
        g_tls_error = get_global_error_copy();
        if (g_tls_error.empty()) {
            g_tls_error = "Session not found";
        }
        return g_tls_error.c_str();
    }

    g_tls_error = session->get_error_copy();
    return g_tls_error.c_str();
}

// Immutable configuration and atomic progress only: never lock a running decode
// or dereference a context that release could be destroying on another thread.
int64_t llb_session_metric(int64_t session_id, int32_t metric) {
    auto session = find_session(session_id);
    if (!session) return -1;
    switch (metric) {
        case 0: return session->telemetry_ctx;
        case 1: return session->telemetry_batch;
        case 2: return session->telemetry_ubatch;
        case 3: return session->telemetry_gpu_layers;
        case 4: return session->telemetry_decode_calls.load(std::memory_order_relaxed);
        case 5: return session->telemetry_reused_tokens.load(std::memory_order_relaxed);
        case 6: return session->telemetry_prefilled_tokens.load(std::memory_order_relaxed);
        case 7: return session->telemetry_prefill_ms.load(std::memory_order_relaxed);
        case 8: return session->telemetry_prefill_decode_count.load(std::memory_order_acquire);
        case 9: return session->telemetry_prefill_decode_total_us.load(std::memory_order_relaxed);
        case 10: return session->telemetry_prefill_decode_max_us.load(std::memory_order_relaxed);
        case 11: return session->telemetry_threads;
        case 12: return session->telemetry_batch_threads;
        default: return -1;
    }
}

}  // extern "C"
