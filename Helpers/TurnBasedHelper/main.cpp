#include "base64.hpp"
#include "chat.h"
#include "common.h"
#include "ggml.h"
#include "llama.h"
#include "mtmd-helper.h"
#include "mtmd.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <poll.h>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <unistd.h>
#include <utility>
#include <vector>

#ifdef __APPLE__
#include <mach/mach.h>
#endif

namespace {

using Json = nlohmann::json;
using Clock = std::chrono::steady_clock;

constexpr int kProtocolVersion = 1;
constexpr std::size_t kMaxLineBytes = 32 * 1024 * 1024; // Allow multi-frame base64 payloads in memory
constexpr int32_t kDefaultCtx = 8192;
constexpr int32_t kDefaultMaxTokens = 2048;
constexpr int32_t kDefaultBatch = 512;
constexpr double kDefaultOcrConfidenceThreshold = 0.85;

std::atomic<bool> g_verbose_logs{false};

void helper_log_callback(ggml_log_level level, const char * text, void * /*user_data*/) {
    if (!text) return;
    if (level == GGML_LOG_LEVEL_ERROR || g_verbose_logs.load(std::memory_order_relaxed)) {
        (void)std::fputs(text, stderr);
        (void)std::fflush(stderr);
    }
}

std::optional<uint64_t> current_footprint_bytes() {
#ifdef __APPLE__
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS &&
        count >= TASK_VM_INFO_REV1_COUNT) {
        return info.phys_footprint;
    }
#endif
    return std::nullopt;
}

void add_footprint(Json & out, const char * key = "footprint_bytes") {
    if (const auto bytes = current_footprint_bytes()) {
        out[key] = *bytes;
    }
}

double elapsed_ms(Clock::time_point start, Clock::time_point end) {
    return std::chrono::duration<double, std::milli>(end - start).count();
}

std::string require_string(const Json & obj, const char * key) {
    const auto it = obj.find(key);
    if (it == obj.end() || !it->is_string()) {
        throw std::invalid_argument(std::string("missing or non-string field: ") + key);
    }
    auto value = it->get<std::string>();
    if (value.find('\0') != std::string::npos) {
        throw std::invalid_argument(std::string("embedded NUL in field: ") + key);
    }
    return value;
}

std::optional<std::string> optional_string(const Json & obj, const char * key) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return std::nullopt;
    if (!it->is_string()) {
        throw std::invalid_argument(std::string("expected string for field: ") + key);
    }
    auto value = it->get<std::string>();
    if (value.find('\0') != std::string::npos) {
        throw std::invalid_argument(std::string("embedded NUL in field: ") + key);
    }
    return value;
}

int32_t optional_int(const Json & obj, const char * key, int32_t fallback) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (!it->is_number_integer()) {
        throw std::invalid_argument(std::string("expected integer for field: ") + key);
    }
    const auto val = it->get<int64_t>();
    if (val < std::numeric_limits<int32_t>::min() || val > std::numeric_limits<int32_t>::max()) {
        throw std::invalid_argument(std::string("integer out of range: ") + key);
    }
    return static_cast<int32_t>(val);
}

std::optional<int32_t> optional_int_opt(const Json & obj, const char * key) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return std::nullopt;
    return optional_int(obj, key, 0);
}

bool optional_bool(const Json & obj, const char * key, bool fallback) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (!it->is_boolean()) {
        throw std::invalid_argument(std::string("expected boolean for field: ") + key);
    }
    return it->get<bool>();
}

std::optional<bool> optional_bool_opt(const Json & obj, const char * key) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return std::nullopt;
    if (!it->is_boolean()) {
        throw std::invalid_argument(std::string("expected boolean for field: ") + key);
    }
    return it->get<bool>();
}

double optional_double(const Json & obj, const char * key, double fallback) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (!it->is_number()) {
        throw std::invalid_argument(std::string("expected number for field: ") + key);
    }
    const double val = it->get<double>();
    if (!std::isfinite(val)) {
        throw std::invalid_argument(std::string("non-finite number for field: ") + key);
    }
    return val;
}

std::optional<double> optional_double_opt(const Json & obj, const char * key) {
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return std::nullopt;
    return optional_double(obj, key, 0.0);
}

std::vector<std::string> optional_string_array(const Json & obj, const char * key) {
    std::vector<std::string> result;
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return result;
    if (!it->is_array()) {
        throw std::invalid_argument(std::string("expected array for field: ") + key);
    }
    result.reserve(it->size());
    for (const auto & item : *it) {
        if (!item.is_string()) {
            throw std::invalid_argument(std::string("non-string element in array: ") + key);
        }
        auto s = item.get<std::string>();
        if (s.find('\0') != std::string::npos) {
            throw std::invalid_argument(std::string("embedded NUL in array element: ") + key);
        }
        result.push_back(std::move(s));
    }
    return result;
}

// Isolate JSON-lines stdout from any library/Metal diagnostics routed to STDOUT_FILENO.
class JsonLineWriter {
public:
    JsonLineWriter() {
        protocol_fd_ = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3);
        if (protocol_fd_ < 0 || dup2(STDERR_FILENO, STDOUT_FILENO) < 0) {
            throw std::runtime_error("failed to isolate helper stdio pipes");
        }
    }

    ~JsonLineWriter() {
        if (protocol_fd_ >= 0) {
            close(protocol_fd_);
            protocol_fd_ = -1;
        }
    }

    JsonLineWriter(const JsonLineWriter &) = delete;
    JsonLineWriter & operator=(const JsonLineWriter &) = delete;

    void emit(std::string_view event_name, Json payload = Json::object()) {
        payload["v"] = kProtocolVersion;
        payload["event"] = event_name;
        std::string line = payload.dump(-1, ' ', false, Json::error_handler_t::replace);
        line.push_back('\n');

        std::lock_guard<std::mutex> lock(write_mutex_);
        const char * ptr = line.data();
        std::size_t remaining = line.size();
        while (remaining > 0) {
            const ssize_t n = write(protocol_fd_, ptr, remaining);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) {
                std::_Exit(EXIT_FAILURE);
            }
            ptr += n;
            remaining -= static_cast<std::size_t>(n);
        }
    }

private:
    int protocol_fd_ = -1;
    std::mutex write_mutex_;
};

// Buffers partial multi-byte UTF-8 sequences across BPE token pieces so every streamed delta is valid UTF-8.
class Utf8StreamBuffer {
public:
    std::string push(std::string_view chunk) {
        pending_.append(chunk.data(), chunk.size());
        std::size_t valid_end = 0;
        const std::size_t n = pending_.size();
        while (valid_end < n) {
            const auto c = static_cast<unsigned char>(pending_[valid_end]);
            std::size_t need = 0;
            if ((c & 0x80u) == 0x00u) need = 1;
            else if ((c & 0xE0u) == 0xC0u) need = 2;
            else if ((c & 0xF0u) == 0xE0u) need = 3;
            else if ((c & 0xF8u) == 0xF0u) need = 4;
            else {
                // Invalid leading byte; emit it so JSON replacer handles it cleanly instead of stalling.
                valid_end += 1;
                continue;
            }
            if (valid_end + need > n) {
                break; // Wait for remaining continuation bytes.
            }
            valid_end += need;
        }
        std::string ready = pending_.substr(0, valid_end);
        pending_.erase(0, valid_end);
        return ready;
    }

    std::string flush() {
        std::string tail = std::move(pending_);
        pending_.clear();
        return tail;
    }

private:
    std::string pending_;
};

// Splits <think>...</think> tags cleanly across arbitrary token boundaries.
class ThinkingTagSplitter {
public:
    explicit ThinkingTagSplitter(bool initially_thinking) : in_thinking_(initially_thinking) {}

    struct Segment {
        std::string text;
        bool is_thinking = false;
    };

    std::vector<Segment> push(std::string_view chunk) {
        buffer_.append(chunk.data(), chunk.size());
        return drain(false);
    }

    std::vector<Segment> flush() {
        return drain(true);
    }

private:
    static constexpr std::string_view kOpenTag = "<think>";
    static constexpr std::string_view kCloseTag = "</think>";

    static std::size_t partial_suffix_match(std::string_view text, std::string_view tag) {
        const std::size_t max_len = std::min(text.size(), tag.size() - 1);
        for (std::size_t len = max_len; len > 0; --len) {
            if (text.substr(text.size() - len) == tag.substr(0, len)) {
                return len;
            }
        }
        return 0;
    }

    std::vector<Segment> drain(bool final_flush) {
        std::vector<Segment> out;
        while (!buffer_.empty()) {
            const std::string_view target = in_thinking_ ? kCloseTag : kOpenTag;
            const std::size_t pos = buffer_.find(target);
            if (pos != std::string::npos) {
                if (pos > 0) {
                    out.push_back({buffer_.substr(0, pos), in_thinking_});
                }
                std::size_t erase_len = pos + target.size();
                const bool closing_think = in_thinking_;
                if (closing_think) {
                    while (erase_len < buffer_.size() && (buffer_[erase_len] == '\n' || buffer_[erase_len] == '\r')) {
                        erase_len += 1;
                    }
                } else if (erase_len < buffer_.size() && buffer_[erase_len] == '\n') {
                    erase_len += 1;
                }
                buffer_.erase(0, erase_len);
                in_thinking_ = !in_thinking_;
                continue;
            }

            if (final_flush) {
                out.push_back({std::move(buffer_), in_thinking_});
                buffer_.clear();
                break;
            }

            const std::size_t keep = partial_suffix_match(buffer_, target);
            const std::size_t emit_len = buffer_.size() - keep;
            if (emit_len > 0) {
                out.push_back({buffer_.substr(0, emit_len), in_thinking_});
                buffer_.erase(0, emit_len);
            }
            break;
        }
        return out;
    }

    bool in_thinking_ = false;
    std::string buffer_;
};

// Tracks minimum token softmax probability for numeric spans in OCR output (for amber verification).
struct OcrNumericSpan {
    std::string text;
    std::size_t utf8_start = 0;
    std::size_t utf8_end = 0;
    double min_prob = 1.0;
    bool low_confidence = false;
};

class OcrNumericSpanTracker {
public:
    explicit OcrNumericSpanTracker(double threshold) : threshold_(threshold) {}

    void push(std::string_view visible_text, double token_prob) {
        for (const char ch : visible_text) {
            const bool numeric_char = is_numeric_span_char(ch);
            if (numeric_char) {
                if (run_.empty()) {
                    run_start_ = utf8_offset_;
                }
                run_.push_back(ch);
                run_probs_.push_back(token_prob);
            } else {
                flush_run();
            }
            utf8_offset_ += 1;
        }
    }

    std::vector<OcrNumericSpan> finalize() {
        flush_run();
        return spans_;
    }

private:
    static bool is_digit(char ch) {
        return ch >= '0' && ch <= '9';
    }

    static bool is_numeric_span_char(char ch) {
        return is_digit(ch) || ch == '.' || ch == ',' || ch == '%' || ch == '-' || ch == '+';
    }

    void flush_run() {
        if (run_.empty()) return;

        std::size_t lo = 0;
        std::size_t hi = run_.size();
        while (lo < hi && (run_[lo] == '.' || run_[lo] == ',' || run_[lo] == '%')) {
            lo += 1;
        }
        while (hi > lo && (run_[hi - 1] == '.' || run_[hi - 1] == ',' || run_[hi - 1] == '-' || run_[hi - 1] == '+')) {
            hi -= 1;
        }

        bool has_digit = false;
        double min_p = 1.0;
        for (std::size_t i = lo; i < hi; ++i) {
            if (is_digit(run_[i])) has_digit = true;
            if (run_probs_[i] < min_p) min_p = run_probs_[i];
        }

        if (has_digit && hi > lo) {
            OcrNumericSpan span;
            span.text = run_.substr(lo, hi - lo);
            span.utf8_start = run_start_ + lo;
            span.utf8_end = run_start_ + hi;
            span.min_prob = min_p;
            span.low_confidence = min_p < threshold_;
            spans_.push_back(std::move(span));
        }

        run_.clear();
        run_probs_.clear();
    }

    double threshold_ = kDefaultOcrConfidenceThreshold;
    std::size_t utf8_offset_ = 0;
    std::size_t run_start_ = 0;
    std::string run_;
    std::vector<double> run_probs_;
    std::vector<OcrNumericSpan> spans_;
};

std::string strip_data_url_prefix(const std::string & encoded) {
    if (encoded.rfind("data:", 0) == 0) {
        const auto comma = encoded.find(',');
        if (comma != std::string::npos) {
            return encoded.substr(comma + 1);
        }
    }
    return encoded;
}

std::string strip_whitespace(const std::string & raw) {
    std::string clean;
    clean.reserve(raw.size());
    for (char c : raw) {
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n') {
            clean.push_back(c);
        }
    }
    return clean;
}

bool ends_with(std::string_view str, std::string_view suffix) {
    return str.size() >= suffix.size() && str.compare(str.size() - suffix.size(), suffix.size(), suffix) == 0;
}

// Ensures thinking_keep protects runtime toggling even on GGUFs whose template baked a default suffix.
std::string apply_thinking_keep_guard(std::string prompt, std::optional<bool> deep_thinking, bool thinking_keep) {
    if (!thinking_keep || !deep_thinking.has_value()) {
        return prompt;
    }
    constexpr std::string_view kBakedOff1 = "<think>\n\n</think>\n\n";
    constexpr std::string_view kBakedOff2 = "<think>\n</think>\n\n";
    constexpr std::string_view kBakedOn = "<think>\n";
    constexpr std::string_view kBakedOnBare = "<think>";

    if (*deep_thinking) {
        if (ends_with(prompt, kBakedOff1)) {
            prompt.replace(prompt.size() - kBakedOff1.size(), kBakedOff1.size(), kBakedOn);
        } else if (ends_with(prompt, kBakedOff2)) {
            prompt.replace(prompt.size() - kBakedOff2.size(), kBakedOff2.size(), kBakedOn);
        }
    } else {
        if (ends_with(prompt, kBakedOn)) {
            prompt.append("\n</think>\n\n");
        } else if (ends_with(prompt, kBakedOnBare)) {
            prompt.append("\n\n</think>\n\n");
        }
    }
    return prompt;
}

bool prompt_opens_thinking_block(std::string_view prompt) {
    const auto last_open = prompt.rfind("<think>");
    if (last_open == std::string_view::npos) return false;
    const auto last_close = prompt.rfind("</think>");
    return last_close == std::string_view::npos || last_close < last_open;
}

double compute_selected_token_softmax_prob(const float * logits, int32_t n_vocab, llama_token selected) {
    if (!logits || n_vocab <= 0 || selected < 0 || selected >= n_vocab) {
        return 0.0;
    }
    double max_logit = -std::numeric_limits<double>::infinity();
    for (int32_t i = 0; i < n_vocab; ++i) {
        const double v = static_cast<double>(logits[i]);
        if (v > max_logit) max_logit = v;
    }
    if (!std::isfinite(max_logit)) return 0.0;
    double sum_exp = 0.0;
    for (int32_t i = 0; i < n_vocab; ++i) {
        sum_exp += std::exp(static_cast<double>(logits[i]) - max_logit);
    }
    if (sum_exp <= 0.0 || !std::isfinite(sum_exp)) return 0.0;
    return std::exp(static_cast<double>(logits[selected]) - max_logit) / sum_exp;
}

int32_t default_thread_count() {
    const unsigned int hw = std::thread::hardware_concurrency();
    if (hw == 0) return 4;
    return static_cast<int32_t>(std::min<unsigned int>(hw, 8));
}

class TurnBasedHelper {
public:
    explicit TurnBasedHelper(JsonLineWriter & writer) : writer_(writer) {
        if (pipe(shutdown_pipe_) != 0) {
            throw std::runtime_error("failed to create helper shutdown pipe");
        }
        for (int fd : shutdown_pipe_) {
            const int fl = fcntl(fd, F_GETFL);
            if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 || fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) != 0) {
                close(shutdown_pipe_[0]);
                close(shutdown_pipe_[1]);
                throw std::runtime_error("failed to configure helper shutdown pipe");
            }
        }
        // Default to LLAMA_MOE_F_NOCACHE=auto before llama-moe-slot caches the env var.
        setenv("LLAMA_MOE_F_NOCACHE", "auto", 0);
        llama_log_set(helper_log_callback, nullptr);
        mtmd_helper_log_set(helper_log_callback, nullptr);
        ggml_backend_load_all();
        llama_backend_init();

        worker_ = std::thread([this] { worker_loop(); });
    }

    ~TurnBasedHelper() {
        {
            std::lock_guard<std::mutex> lock(queue_mutex_);
            shutdown_queued_ = true;
            cancel_requested_.store(true, std::memory_order_release);
            queue_cv_.notify_all();
        }
        signal_shutdown_pipe();
        if (worker_.joinable()) {
            worker_.join();
        }
        unload_locked();
        llama_backend_free();
        if (shutdown_pipe_[0] >= 0) close(shutdown_pipe_[0]);
        if (shutdown_pipe_[1] >= 0) close(shutdown_pipe_[1]);
    }

    TurnBasedHelper(const TurnBasedHelper &) = delete;
    TurnBasedHelper & operator=(const TurnBasedHelper &) = delete;

    void emit_startup_hello() {
        Json payload = {
            {"helper", "sidelamp-turnbased-helper"},
            {"pid", static_cast<int64_t>(getpid())},
            {"gpu_offload", llama_supports_gpu_offload()},
            {"startup", true},
        };
        add_footprint(payload);
        writer_.emit("hello", std::move(payload));
    }

    int run_stdio_loop() {
        std::string pending;
        std::vector<char> buf(65536);

        for (;;) {
            if (shutdown_completed_.load(std::memory_order_acquire)) {
                break;
            }
            struct pollfd pfds[2]{};
            pfds[0].fd = STDIN_FILENO;
            pfds[0].events = POLLIN;
            pfds[1].fd = shutdown_pipe_[0];
            pfds[1].events = POLLIN;

            const int prc = poll(pfds, 2, -1);
            if (prc < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (pfds[1].revents & (POLLIN | POLLHUP | POLLERR)) {
                break;
            }
            if (pfds[0].revents & (POLLIN | POLLHUP | POLLERR)) {
                const ssize_t n = read(STDIN_FILENO, buf.data(), buf.size());
                if (n > 0) {
                    pending.append(buf.data(), static_cast<std::size_t>(n));
                    if (pending.size() > kMaxLineBytes) {
                        emit_rejected("protocol", std::nullopt, "command line exceeds maximum allowed size");
                        return EXIT_FAILURE;
                    }
                    std::size_t start = 0;
                    for (;;) {
                        const std::size_t nl = pending.find('\n', start);
                        if (nl == std::string::npos) break;
                        std::string line = pending.substr(start, nl - start);
                        if (!line.empty() && line.back() == '\r') line.pop_back();
                        start = nl + 1;
                        if (!line.empty()) {
                            handle_command_line(line);
                        }
                    }
                    if (start > 0) {
                        pending.erase(0, start);
                    }
                } else if (n == 0) {
                    if (!pending.empty()) {
                        if (pending.back() == '\r') pending.pop_back();
                        if (!pending.empty()) {
                            handle_command_line(pending);
                        }
                        pending.clear();
                    }
                    break;
                } else if (errno == EINTR) {
                    continue;
                } else {
                    break;
                }
            }
        }

        bool clean_shutdown = false;
        {
            std::lock_guard<std::mutex> lock(queue_mutex_);
            stdin_eof_ = true;
            clean_shutdown = shutdown_queued_ || shutdown_completed_.load(std::memory_order_acquire);
            if (!clean_shutdown) {
                // Parent closed stdin unexpectedly without sending shutdown; abort immediately.
                cancel_requested_.store(true, std::memory_order_release);
            }
            queue_cv_.notify_all();
        }
        if (worker_.joinable()) {
            worker_.join();
        }
        return clean_shutdown ? EXIT_SUCCESS : EXIT_FAILURE;
    }

private:
    struct QueuedCommand {
        std::string op;
        Json payload;
    };

    void emit_rejected(const std::string & op, const std::optional<std::string> & request_id, const std::string & reason) {
        Json payload = {
            {"op", op},
            {"reason", reason},
        };
        if (request_id.has_value()) {
            payload["request_id"] = *request_id;
        }
        add_footprint(payload);
        writer_.emit("rejected", std::move(payload));
    }

    void handle_command_line(const std::string & line) {
        Json cmd;
        try {
            cmd = Json::parse(line);
        } catch (const std::exception & e) {
            emit_rejected("parse", std::nullopt, std::string("invalid JSON: ") + e.what());
            return;
        }
        if (!cmd.is_object()) {
            emit_rejected("parse", std::nullopt, "command must be a JSON object");
            return;
        }

        std::string op;
        std::optional<std::string> request_id;
        try {
            op = require_string(cmd, "op");
            request_id = optional_string(cmd, "request_id");
        } catch (const std::exception & e) {
            emit_rejected("parse", std::nullopt, e.what());
            return;
        }

        if (op == "hello") {
            Json payload = {
                {"helper", "sidelamp-turnbased-helper"},
                {"pid", static_cast<int64_t>(getpid())},
                {"gpu_offload", llama_supports_gpu_offload()},
            };
            if (request_id.has_value()) payload["request_id"] = *request_id;
            add_footprint(payload);
            writer_.emit("hello", std::move(payload));
            return;
        }

        if (op == "get_status") {
            emit_status(request_id);
            return;
        }

        if (op == "cancel_turn") {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (!request_id.has_value() || active_request_id_ == *request_id) {
                cancel_requested_.store(true, std::memory_order_release);
            }
            Json payload = Json::object();
            if (request_id.has_value()) {
                payload["request_id"] = *request_id;
            } else if (!active_request_id_.empty()) {
                payload["request_id"] = active_request_id_;
            }
            add_footprint(payload);
            writer_.emit("cancel_acked", std::move(payload));
            return;
        }

        if (op == "load_model" || op == "generate_turn" || op == "unload_model" || op == "shutdown") {
            std::lock_guard<std::mutex> lock(queue_mutex_);
            if (shutdown_queued_) {
                emit_rejected(op, request_id, "helper is shutting down");
                return;
            }
            if (op == "shutdown") {
                shutdown_queued_ = true;
            }
            queue_.push_back({std::move(op), std::move(cmd)});
            queue_cv_.notify_one();
            return;
        }

        emit_rejected(op, request_id, "unknown command op");
    }

    void emit_status(const std::optional<std::string> & request_id) {
        Json payload = Json::object();
        if (request_id.has_value()) payload["request_id"] = *request_id;
        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            payload["state"] = state_name_;
            payload["model_loaded"] = model_loaded_;
            if (model_loaded_) {
                payload["model_path"] = loaded_model_path_;
                payload["has_mmproj"] = has_mmproj_;
                payload["les_active"] = les_active_;
                payload["thinking_keep"] = thinking_keep_;
                if (loaded_n_ctx_ > 0) payload["n_ctx"] = loaded_n_ctx_;
                if (moe_slot_bank_ > 0) payload["moe_slot_bank"] = moe_slot_bank_;
                if (has_moe_geometry_) {
                    payload["moe_geometry"] = {
                        {"n_layer", moe_geometry_.n_layer},
                        {"n_expert", moe_geometry_.n_expert},
                        {"n_expert_used", moe_geometry_.n_expert_used},
                        {"bytes_per_slot", static_cast<uint64_t>(moe_geometry_.bytes_per_slot)},
                    };
                }
            }
            if (!active_request_id_.empty()) {
                payload["active_request_id"] = active_request_id_;
            }
        }
        add_footprint(payload);
        writer_.emit("status", std::move(payload));
    }

    void set_state(std::string next_state, std::string active_req = {}) {
        std::lock_guard<std::mutex> lock(state_mutex_);
        state_name_ = std::move(next_state);
        active_request_id_ = std::move(active_req);
    }

    void worker_loop() {
        for (;;) {
            QueuedCommand cmd;
            {
                std::unique_lock<std::mutex> lock(queue_mutex_);
                queue_cv_.wait(lock, [this] {
                    return !queue_.empty() || stdin_eof_;
                });
                if (queue_.empty()) {
                    if (stdin_eof_) break;
                    continue;
                }
                cmd = std::move(queue_.front());
                queue_.pop_front();
            }

            if (cmd.op == "load_model") {
                execute_load_model(cmd.payload);
            } else if (cmd.op == "generate_turn") {
                execute_generate_turn(cmd.payload);
            } else if (cmd.op == "unload_model") {
                execute_unload_model(cmd.payload);
            } else if (cmd.op == "shutdown") {
                execute_shutdown(cmd.payload);
                break;
            }
        }
    }

    struct ProgressContext {
        TurnBasedHelper * self = nullptr;
        std::optional<std::string> request_id;
        float last_emitted = -1.0f;
    };

    static bool model_progress_cb(float progress, void * user_data) {
        auto * pctx = static_cast<ProgressContext *>(user_data);
        if (!pctx || !pctx->self) return true;
        if (pctx->self->cancel_requested_.load(std::memory_order_acquire)) {
            return false;
        }
        if (progress - pctx->last_emitted >= 0.05f || progress >= 1.0f) {
            pctx->last_emitted = progress;
            Json ev = {
                {"stage", "llm"},
                {"progress", static_cast<double>(progress)},
            };
            if (pctx->request_id.has_value()) ev["request_id"] = *pctx->request_id;
            pctx->self->writer_.emit("loading", std::move(ev));
        }
        return true;
    }

    static bool abort_cb(void * user_data) {
        auto * self = static_cast<TurnBasedHelper *>(user_data);
        return self && self->cancel_requested_.load(std::memory_order_acquire);
    }

    void unload_locked() {
        if (ctx_) {
            llama_moe_park_expert_memory(ctx_);
        }
        if (mtmd_ctx_) {
            mtmd_free(mtmd_ctx_);
            mtmd_ctx_ = nullptr;
        }
        chat_templates_.reset();
        if (ctx_) {
            llama_free(ctx_);
            ctx_ = nullptr;
        }
        if (model_) {
            llama_model_free(model_);
            model_ = nullptr;
        }
        vocab_ = nullptr;

        std::lock_guard<std::mutex> lock(state_mutex_);
        model_loaded_ = false;
        has_mmproj_ = false;
        les_active_ = false;
        has_moe_geometry_ = false;
        moe_geometry_ = {};
        moe_slot_bank_ = 0;
        loaded_n_ctx_ = 0;
        loaded_model_path_.clear();
        supports_thinking_ = false;
    }

    void execute_load_model(const Json & req) {
        std::optional<std::string> request_id;
        try {
            request_id = optional_string(req, "request_id");
            const std::string model_path = require_string(req, "model_path");
            if (model_path.empty()) {
                throw std::invalid_argument("model_path must not be empty");
            }
            const auto mmproj_path = optional_string(req, "mmproj_path");
            const int32_t n_ctx = optional_int(req, "n_ctx", kDefaultCtx);
            const int32_t n_gpu_layers = optional_int(req, "n_gpu_layers", -1);
            const bool enable_les = optional_bool(req, "enable_les", true);
            const auto f_nocache = optional_string(req, "f_nocache");
            const auto req_slot_bank = optional_int_opt(req, "moe_slot_bank");
            const auto req_decode_window = optional_int_opt(req, "decode_window");
            const bool thinking_keep = optional_bool(req, "thinking_keep", true);
            const int32_t n_threads = optional_int(req, "n_threads", 0);

            if (n_ctx <= 0 || n_ctx > 262144) {
                throw std::invalid_argument("n_ctx out of valid range");
            }

            cancel_requested_.store(false, std::memory_order_release);
            set_state("loading");

            const auto t0 = Clock::now();
            {
                Json ev = {{"stage", "validating"}};
                if (request_id.has_value()) ev["request_id"] = *request_id;
                writer_.emit("loading", std::move(ev));
            }

            // Always release any previously loaded specialist cleanly first (I4).
            unload_locked();

            // Configure LES environment knobs before loading model/context.
            if (f_nocache.has_value()) {
                setenv("LLAMA_MOE_F_NOCACHE", f_nocache->c_str(), 1);
            } else if (enable_les) {
                setenv("LLAMA_MOE_F_NOCACHE", "auto", 1);
            } else {
                setenv("LLAMA_MOE_F_NOCACHE", "0", 1);
            }

            llama_moe_experts_geometry geom{};
            const bool has_les_layout = llama_moe_experts_geometry_from_file(model_path.c_str(), &geom);

            int32_t slot_bank = 0;
            if (has_les_layout && enable_les) {
                const int32_t max_bank = std::max<int32_t>(geom.n_expert_used, 32 * std::max<int32_t>(1, geom.n_layer));
                if (req_slot_bank.has_value() && *req_slot_bank > 0) {
                    slot_bank = std::clamp(*req_slot_bank, geom.n_expert_used, max_bank);
                } else {
                    // Size shared bank to cover full unique expert fan-out in prefill without OOM.
                    slot_bank = std::clamp(geom.n_expert, geom.n_expert_used, max_bank);
                }
                if (req_decode_window.has_value()) {
                    setenv("LLAMA_MOE_DECODE_WINDOW", std::to_string(*req_decode_window).c_str(), 1);
                } else if (std::getenv("LLAMA_MOE_DECODE_WINDOW") == nullptr) {
                    // Default per-layer decode window for 32 GiB+ UMA; freed cleanly by llama_moe_park_expert_memory().
                    const int32_t default_win = std::max<int32_t>(geom.n_expert_used, 32);
                    setenv("LLAMA_MOE_DECODE_WINDOW", std::to_string(default_win).c_str(), 1);
                }
            }

            llama_model_params mparams = llama_model_default_params();
            mparams.n_gpu_layers = n_gpu_layers;
            mparams.moe_slot_bank = slot_bank;
            ProgressContext pctx{this, request_id, -1.0f};
            mparams.progress_callback = model_progress_cb;
            mparams.progress_callback_user_data = &pctx;

            llama_model * loaded_model = llama_model_load_from_file(model_path.c_str(), mparams);
            if (!loaded_model) {
                set_state("idle");
                emit_rejected("load_model", request_id, "failed to load GGUF model file");
                return;
            }

            const int32_t threads = n_threads > 0 ? n_threads : default_thread_count();
            llama_context_params cparams = llama_context_default_params();
            cparams.n_ctx = static_cast<uint32_t>(n_ctx);
            cparams.n_batch = static_cast<uint32_t>(std::min<int32_t>(kDefaultBatch, n_ctx));
            cparams.n_ubatch = cparams.n_batch;
            cparams.n_threads = threads;
            cparams.n_threads_batch = threads;
            cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO;
            cparams.no_perf = true;
            cparams.abort_callback = abort_cb;
            cparams.abort_callback_data = this;

            llama_context * loaded_ctx = llama_init_from_model(loaded_model, cparams);
            if (!loaded_ctx) {
                llama_model_free(loaded_model);
                set_state("idle");
                emit_rejected("load_model", request_id, "failed to initialize llama_context");
                return;
            }

            mtmd_context * loaded_mtmd = nullptr;
            if (mmproj_path.has_value() && !mmproj_path->empty()) {
                Json ev = {{"stage", "vision"}};
                if (request_id.has_value()) ev["request_id"] = *request_id;
                writer_.emit("loading", std::move(ev));

                mtmd_context_params mtmd_params = mtmd_context_params_default();
                mtmd_params.use_gpu = (n_gpu_layers != 0);
                mtmd_params.print_timings = false;
                mtmd_params.n_threads = threads;
                mtmd_params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO;
                mtmd_params.warmup = false;
                loaded_mtmd = mtmd_init_from_file(mmproj_path->c_str(), loaded_model, mtmd_params);
                if (!loaded_mtmd) {
                    llama_free(loaded_ctx);
                    llama_model_free(loaded_model);
                    set_state("idle");
                    emit_rejected("load_model", request_id, "failed to initialize vision mmproj context");
                    return;
                }
            }

            common_chat_templates_ptr tmpls;
            bool supports_thinking = false;
            try {
                tmpls = common_chat_templates_init(loaded_model, "");
                if (tmpls) {
                    supports_thinking = common_chat_templates_support_enable_thinking(tmpls.get());
                }
            } catch (...) {
                tmpls.reset();
            }

            model_ = loaded_model;
            ctx_ = loaded_ctx;
            mtmd_ctx_ = loaded_mtmd;
            vocab_ = llama_model_get_vocab(model_);
            chat_templates_ = std::move(tmpls);
            n_batch_ = static_cast<int32_t>(llama_n_batch(ctx_));

            const uint32_t actual_ctx = llama_n_ctx(ctx_);
            const double load_ms = elapsed_ms(t0, Clock::now());

            {
                std::lock_guard<std::mutex> lock(state_mutex_);
                state_name_ = "ready";
                model_loaded_ = true;
                loaded_model_path_ = model_path;
                loaded_n_ctx_ = static_cast<int32_t>(actual_ctx);
                has_mmproj_ = (mtmd_ctx_ != nullptr);
                les_active_ = (slot_bank > 0);
                thinking_keep_ = thinking_keep;
                supports_thinking_ = supports_thinking;
                moe_slot_bank_ = slot_bank;
                has_moe_geometry_ = has_les_layout;
                moe_geometry_ = geom;
            }

            Json ev = {
                {"model_path", model_path},
                {"n_ctx", actual_ctx},
                {"has_mmproj", mtmd_ctx_ != nullptr},
                {"les_active", slot_bank > 0},
                {"thinking_keep", thinking_keep},
                {"supports_thinking", supports_thinking},
                {"load_ms", load_ms},
            };
            if (request_id.has_value()) ev["request_id"] = *request_id;
            if (slot_bank > 0) ev["moe_slot_bank"] = slot_bank;
            if (has_les_layout) {
                ev["moe_geometry"] = {
                    {"n_layer", geom.n_layer},
                    {"n_expert", geom.n_expert},
                    {"n_expert_used", geom.n_expert_used},
                    {"bytes_per_slot", static_cast<uint64_t>(geom.bytes_per_slot)},
                };
            }
            add_footprint(ev);
            writer_.emit("model_loaded", std::move(ev));
        } catch (const std::exception & e) {
            set_state(model_ ? "ready" : "idle");
            emit_rejected("load_model", request_id, e.what());
        }
    }

    std::string build_formatted_prompt(
        const std::optional<std::string> & system_prompt,
        const std::vector<common_chat_msg> & history,
        const std::string & user_content,
        std::optional<bool> deep_thinking,
        bool thinking_keep) const {

        std::vector<common_chat_msg> msgs;
        if (system_prompt.has_value() && !system_prompt->empty()) {
            common_chat_msg sys;
            sys.role = "system";
            sys.content = *system_prompt;
            msgs.push_back(std::move(sys));
        }
        for (const auto & item : history) {
            msgs.push_back(item);
        }
        common_chat_msg user;
        user.role = "user";
        user.content = user_content;
        msgs.push_back(std::move(user));

        if (chat_templates_) {
            try {
                common_chat_templates_inputs inputs;
                inputs.messages = msgs;
                inputs.add_generation_prompt = true;
                inputs.use_jinja = true;
                if (deep_thinking.has_value()) {
                    inputs.enable_thinking = *deep_thinking;
                } else {
                    inputs.enable_thinking = false;
                }
                const auto params = common_chat_templates_apply(chat_templates_.get(), inputs);
                if (!params.prompt.empty()) {
                    return apply_thinking_keep_guard(params.prompt, deep_thinking, thinking_keep);
                }
            } catch (...) {
                // Fall back to llama_chat_apply_template below.
            }
        }

        const char * tmpl = llama_model_chat_template(model_, nullptr);
        if (tmpl) {
            std::vector<llama_chat_message> c_msgs;
            c_msgs.reserve(msgs.size());
            for (const auto & m : msgs) {
                c_msgs.push_back({m.role.c_str(), m.content.c_str()});
            }
            int32_t needed = llama_chat_apply_template(tmpl, c_msgs.data(), c_msgs.size(), true, nullptr, 0);
            if (needed > 0) {
                std::string formatted(static_cast<std::size_t>(needed), '\0');
                int32_t written = llama_chat_apply_template(
                    tmpl, c_msgs.data(), c_msgs.size(), true, formatted.data(), needed + 1);
                if (written > 0) {
                    formatted.resize(static_cast<std::size_t>(written));
                    return apply_thinking_keep_guard(std::move(formatted), deep_thinking, thinking_keep);
                }
            }
        }

        // Plain fallback when model carries no chat template.
        std::string plain;
        for (const auto & m : msgs) {
            plain += m.role + ": " + m.content + "\n";
        }
        plain += "assistant: ";
        return plain;
    }

    void execute_generate_turn(const Json & req) {
        std::optional<std::string> request_id;
        try {
            request_id = require_string(req, "request_id");
            if (!model_ || !ctx_ || !vocab_) {
                emit_rejected("generate_turn", request_id, "no model is currently loaded");
                return;
            }

            const std::string prompt = optional_string(req, "prompt").value_or("");
            const auto system_prompt = optional_string(req, "system_prompt");
            const auto image_paths = optional_string_array(req, "image_paths");
            const auto images_base64 = optional_string_array(req, "images_base64");
            const auto max_slice_nums = optional_int_opt(req, "max_slice_nums");
            const auto deep_thinking = optional_bool_opt(req, "deep_thinking");
            const int32_t max_tokens = optional_int(req, "max_tokens", kDefaultMaxTokens);
            const bool record_ocr_confidence = optional_bool(req, "record_ocr_confidence", false);
            const double ocr_threshold = optional_double(req, "ocr_confidence_threshold", kDefaultOcrConfidenceThreshold);
            const bool park_after_turn = optional_bool(req, "park_after_turn", true);
            const auto temp_opt = optional_double_opt(req, "temperature");
            const double temperature = temp_opt.value_or(record_ocr_confidence ? 0.0 : 0.7);
            const double top_p = optional_double(req, "top_p", 0.9);
            const int32_t top_k = optional_int(req, "top_k", 40);

            if (max_tokens <= 0 || max_tokens > 65536) {
                throw std::invalid_argument("max_tokens out of range");
            }

            std::vector<common_chat_msg> history;
            if (const auto hit = req.find("history"); hit != req.end() && !hit->is_null()) {
                if (!hit->is_array()) throw std::invalid_argument("history must be an array");
                for (const auto & item : *hit) {
                    if (!item.is_object()) throw std::invalid_argument("history entry must be an object");
                    common_chat_msg m;
                    m.role = require_string(item, "role");
                    m.content = optional_string(item, "content").value_or("");
                    if (!m.content.empty()) {
                        history.push_back(std::move(m));
                    }
                }
            }

            const std::size_t total_images = image_paths.size() + images_base64.size();
            if (total_images > 0 && !mtmd_ctx_) {
                emit_rejected("generate_turn", request_id, "images provided but no vision mmproj is loaded");
                return;
            }

            bool thinking_keep_local = true;
            {
                std::lock_guard<std::mutex> lock(state_mutex_);
                thinking_keep_local = thinking_keep_;
            }

            cancel_requested_.store(false, std::memory_order_release);
            set_state("generating", *request_id);

            const auto t_turn_start = Clock::now();
            std::optional<double> vision_encode_ms;
            std::optional<double> prefill_ms;
            std::optional<double> decode_ms;
            std::optional<double> ttft_ms;
            int32_t output_tokens = 0;
            bool cancelled = false;
            bool fatal_error = false;
            std::string error_reason;
            std::optional<uint64_t> peak_footprint = current_footprint_bytes();

            auto update_peak = [&peak_footprint]() {
                if (const auto cur = current_footprint_bytes()) {
                    if (!peak_footprint.has_value() || *cur > *peak_footprint) {
                        peak_footprint = *cur;
                    }
                }
            };

            // Clear KV cache per turn so cross-model switches never leak stale model-private KV.
            llama_memory_clear(llama_get_memory(ctx_), true);

            // Load image bitmaps strictly in memory (zero temp files).
            mtmd::bitmaps bitmaps;
            if (total_images > 0) {
                if (max_slice_nums.has_value() && *max_slice_nums > 0) {
                    mtmd_set_image_max_slice_nums(mtmd_ctx_, *max_slice_nums);
                }
                for (const auto & path : image_paths) {
                    mtmd::bitmap bmp(mtmd_helper_bitmap_init_from_file(mtmd_ctx_, path.c_str()));
                    if (!bmp.ptr) {
                        throw std::runtime_error("failed to decode image file");
                    }
                    bitmaps.entries.push_back(std::move(bmp));
                }
                for (const auto & encoded : images_base64) {
                    const std::string clean = strip_whitespace(strip_data_url_prefix(encoded));
                    const std::string decoded = base64::decode(clean);
                    mtmd::bitmap bmp(mtmd_helper_bitmap_init_from_buf(
                        mtmd_ctx_,
                        reinterpret_cast<const unsigned char *>(decoded.data()),
                        decoded.size()));
                    if (!bmp.ptr) {
                        throw std::runtime_error("failed to decode base64 image frame");
                    }
                    bitmaps.entries.push_back(std::move(bmp));
                }
            }

            std::string user_content = prompt;
            if (total_images > 0) {
                const std::string marker = mtmd_default_marker();
                std::size_t existing_markers = 0;
                std::size_t search_pos = 0;
                while ((search_pos = user_content.find(marker, search_pos)) != std::string::npos) {
                    existing_markers += 1;
                    search_pos += marker.size();
                }
                if (existing_markers < total_images) {
                    std::string prefix;
                    for (std::size_t i = existing_markers; i < total_images; ++i) {
                        prefix += marker;
                    }
                    user_content = prefix + user_content;
                }
            }

            const std::string formatted_prompt = build_formatted_prompt(
                system_prompt, history, user_content, deep_thinking, thinking_keep_local);

            llama_pos n_past = 0;
            const auto t_prefill_start = Clock::now();

            if (total_images > 0) {
                mtmd_input_text input_text{};
                input_text.text = formatted_prompt.c_str();
                input_text.add_special = true;
                input_text.parse_special = true;

                mtmd::input_chunks chunks(mtmd_input_chunks_init());
                auto bitmap_ptrs = bitmaps.c_ptr();
                const int32_t tok_rc = mtmd_tokenize(
                    mtmd_ctx_, chunks.ptr.get(), &input_text, bitmap_ptrs.data(), bitmap_ptrs.size());
                if (tok_rc != 0) {
                    throw std::runtime_error("mtmd_tokenize failed with code " + std::to_string(tok_rc));
                }

                double accum_vision_ms = 0.0;
                double accum_text_prefill_ms = 0.0;
                const std::size_t n_chunks = chunks.size();
                for (std::size_t i = 0; i < n_chunks; ++i) {
                    if (cancel_requested_.load(std::memory_order_acquire)) {
                        cancelled = true;
                        break;
                    }
                    const mtmd_input_chunk * chunk = chunks[i];
                    const bool is_media = mtmd_input_chunk_get_type(chunk) != MTMD_INPUT_CHUNK_TYPE_TEXT;
                    const bool logits_last = (i + 1 == n_chunks);
                    const auto tc0 = Clock::now();
                    llama_pos next_past = n_past;
                    const int32_t rc = mtmd_helper_eval_chunk_single(
                        mtmd_ctx_, ctx_, chunk, n_past, 0, n_batch_, logits_last, &next_past);
                    const double dt = elapsed_ms(tc0, Clock::now());
                    if (is_media) accum_vision_ms += dt;
                    else accum_text_prefill_ms += dt;

                    if (rc != 0) {
                        if (cancel_requested_.load(std::memory_order_acquire)) {
                            cancelled = true;
                        } else {
                            fatal_error = true;
                            error_reason = "multimodal prefill failed";
                        }
                        break;
                    }
                    n_past = next_past;
                    update_peak();
                }
                if (accum_vision_ms > 0.0) vision_encode_ms = accum_vision_ms;
                if (accum_text_prefill_ms > 0.0) prefill_ms = accum_text_prefill_ms;
            } else {
                const int32_t n_needed = -llama_tokenize(
                    vocab_, formatted_prompt.c_str(), static_cast<int32_t>(formatted_prompt.size()),
                    nullptr, 0, true, true);
                if (n_needed <= 0) {
                    throw std::runtime_error("failed to tokenize prompt");
                }
                std::vector<llama_token> prompt_tokens(static_cast<std::size_t>(n_needed));
                const int32_t n_tok = llama_tokenize(
                    vocab_, formatted_prompt.c_str(), static_cast<int32_t>(formatted_prompt.size()),
                    prompt_tokens.data(), n_needed, true, true);
                if (n_tok <= 0) {
                    throw std::runtime_error("prompt tokenization returned no tokens");
                }
                prompt_tokens.resize(static_cast<std::size_t>(n_tok));

                const uint32_t ctx_limit = llama_n_ctx(ctx_);
                if (static_cast<uint32_t>(n_tok) >= ctx_limit) {
                    throw std::runtime_error("prompt length exceeds loaded context window");
                }

                for (int32_t offset = 0; offset < n_tok; offset += n_batch_) {
                    if (cancel_requested_.load(std::memory_order_acquire)) {
                        cancelled = true;
                        break;
                    }
                    const int32_t chunk_len = std::min<int32_t>(n_batch_, n_tok - offset);
                    llama_batch batch = llama_batch_init(chunk_len, 0, 1);
                    for (int32_t i = 0; i < chunk_len; ++i) {
                        batch.token[i] = prompt_tokens[static_cast<std::size_t>(offset + i)];
                        batch.pos[i] = n_past + i;
                        batch.n_seq_id[i] = 1;
                        batch.seq_id[i][0] = 0;
                        batch.logits[i] = (offset + i + 1 == n_tok) ? 1 : 0;
                    }
                    batch.n_tokens = chunk_len;
                    const int32_t rc = llama_decode(ctx_, batch);
                    llama_batch_free(batch);
                    if (rc != 0) {
                        if (rc == 2 || cancel_requested_.load(std::memory_order_acquire)) {
                            cancelled = true;
                        } else {
                            fatal_error = true;
                            error_reason = "prefill llama_decode failed with code " + std::to_string(rc);
                        }
                        break;
                    }
                    n_past += chunk_len;
                    update_peak();
                }
                if (!fatal_error) {
                    prefill_ms = elapsed_ms(t_prefill_start, Clock::now());
                }
            }

            OcrNumericSpanTracker ocr_tracker(ocr_threshold);

            if (!cancelled && !fatal_error) {
                llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
                sparams.no_perf = true;
                llama_sampler * smpl = llama_sampler_chain_init(sparams);
                if (temperature <= 0.0) {
                    llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
                } else {
                    if (top_k > 0) llama_sampler_chain_add(smpl, llama_sampler_init_top_k(top_k));
                    if (top_p > 0.0 && top_p < 1.0) llama_sampler_chain_add(smpl, llama_sampler_init_top_p(static_cast<float>(top_p), 1));
                    llama_sampler_chain_add(smpl, llama_sampler_init_temp(static_cast<float>(temperature)));
                    llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
                }

                const int32_t n_vocab = llama_vocab_n_tokens(vocab_);
                const uint32_t ctx_limit = llama_n_ctx(ctx_);
                Utf8StreamBuffer utf8_buf;
                ThinkingTagSplitter tag_splitter(prompt_opens_thinking_block(formatted_prompt));
                llama_batch next_batch = llama_batch_init(1, 0, 1);

                const auto t_decode_start = Clock::now();
                std::vector<char> piece_buf(256);

                for (int32_t step = 0; step < max_tokens; ++step) {
                    if (cancel_requested_.load(std::memory_order_acquire)) {
                        cancelled = true;
                        break;
                    }
                    if (static_cast<uint32_t>(n_past) >= ctx_limit) {
                        break;
                    }

                    const float * logits = record_ocr_confidence ? llama_get_logits_ith(ctx_, -1) : nullptr;
                    const llama_token token_id = llama_sampler_sample(smpl, ctx_, -1);
                    const double token_prob = record_ocr_confidence
                        ? compute_selected_token_softmax_prob(logits, n_vocab, token_id)
                        : 1.0;

                    if (llama_vocab_is_eog(vocab_, token_id)) {
                        break;
                    }

                    if (!ttft_ms.has_value()) {
                        ttft_ms = elapsed_ms(t_turn_start, Clock::now());
                    }
                    output_tokens += 1;

                    int32_t n_chars = llama_token_to_piece(
                        vocab_, token_id, piece_buf.data(), static_cast<int32_t>(piece_buf.size()), 0, false);
                    if (n_chars < 0) {
                        piece_buf.resize(static_cast<std::size_t>(-n_chars));
                        n_chars = llama_token_to_piece(
                            vocab_, token_id, piece_buf.data(), static_cast<int32_t>(piece_buf.size()), 0, false);
                    }
                    if (n_chars > 0) {
                        const std::string ready = utf8_buf.push(std::string_view(piece_buf.data(), static_cast<std::size_t>(n_chars)));
                        if (!ready.empty()) {
                            for (const auto & seg : tag_splitter.push(ready)) {
                                if (!seg.text.empty()) {
                                    if (record_ocr_confidence && !seg.is_thinking) {
                                        ocr_tracker.push(seg.text, token_prob);
                                    }
                                    writer_.emit("turn_delta", {
                                        {"request_id", *request_id},
                                        {"delta", seg.text},
                                        {"is_thinking", seg.is_thinking},
                                    });
                                }
                            }
                        }
                    }

                    if (cancel_requested_.load(std::memory_order_acquire)) {
                        cancelled = true;
                        break;
                    }

                    next_batch.n_tokens = 1;
                    next_batch.token[0] = token_id;
                    next_batch.pos[0] = n_past++;
                    next_batch.n_seq_id[0] = 1;
                    next_batch.seq_id[0][0] = 0;
                    next_batch.logits[0] = 1;

                    const int32_t rc = llama_decode(ctx_, next_batch);
                    if (rc != 0) {
                        if (rc == 2 || cancel_requested_.load(std::memory_order_acquire)) {
                            cancelled = true;
                        } else {
                            fatal_error = true;
                            error_reason = "decode llama_decode failed with code " + std::to_string(rc);
                        }
                        break;
                    }
                    if ((step & 7) == 0) update_peak();
                }

                // Flush remaining UTF-8 / tag buffers cleanly.
                const std::string rem_utf8 = utf8_buf.flush();
                if (!rem_utf8.empty()) {
                    for (const auto & seg : tag_splitter.push(rem_utf8)) {
                        if (!seg.text.empty()) {
                            if (record_ocr_confidence && !seg.is_thinking) {
                                ocr_tracker.push(seg.text, 1.0);
                            }
                            writer_.emit("turn_delta", {
                                {"request_id", *request_id},
                                {"delta", seg.text},
                                {"is_thinking", seg.is_thinking},
                            });
                        }
                    }
                }
                for (const auto & seg : tag_splitter.flush()) {
                    if (!seg.text.empty()) {
                        if (record_ocr_confidence && !seg.is_thinking) {
                            ocr_tracker.push(seg.text, 1.0);
                        }
                        writer_.emit("turn_delta", {
                            {"request_id", *request_id},
                            {"delta", seg.text},
                            {"is_thinking", seg.is_thinking},
                        });
                    }
                }

                if (output_tokens > 0) {
                    decode_ms = elapsed_ms(t_decode_start, Clock::now());
                }
                llama_batch_free(next_batch);
                llama_sampler_free(smpl);
            }

            // Always synchronize and park MoE expert memory after completed or cancelled turns.
            update_peak();
            const auto footprint_before_park = current_footprint_bytes();
            bool parked_expert_memory = false;
            if (ctx_ && park_after_turn) {
                if (!fatal_error) {
                    llama_synchronize(ctx_);
                }
                llama_moe_park_expert_memory(ctx_);
                parked_expert_memory = true;
            }
            const auto footprint_after_park = current_footprint_bytes();

            set_state("ready");

            if (fatal_error) {
                emit_rejected("generate_turn", request_id, error_reason);
                return;
            }

            Json done = {
                {"request_id", *request_id},
                {"cancelled", cancelled},
                {"output_tokens", output_tokens},
                {"parked_expert_memory", parked_expert_memory},
            };
            if (prefill_ms.has_value()) done["prefill_ms"] = *prefill_ms;
            if (vision_encode_ms.has_value()) done["vision_encode_ms"] = *vision_encode_ms;
            if (decode_ms.has_value()) done["decode_ms"] = *decode_ms;
            if (ttft_ms.has_value()) done["ttft_ms"] = *ttft_ms;
            if (decode_ms.has_value() && *decode_ms > 0.0 && output_tokens > 0) {
                done["tokens_per_sec"] = (static_cast<double>(output_tokens) * 1000.0) / *decode_ms;
            }
            if (peak_footprint.has_value()) done["peak_footprint_bytes"] = *peak_footprint;
            if (footprint_before_park.has_value()) done["footprint_before_park_bytes"] = *footprint_before_park;
            if (footprint_after_park.has_value()) {
                done["footprint_after_park_bytes"] = *footprint_after_park;
                done["footprint_bytes"] = *footprint_after_park;
            }
            if (record_ocr_confidence) {
                Json spans_json = Json::array();
                for (const auto & span : ocr_tracker.finalize()) {
                    spans_json.push_back({
                        {"text", span.text},
                        {"utf8_start", span.utf8_start},
                        {"utf8_end", span.utf8_end},
                        {"min_prob", span.min_prob},
                        {"low_confidence", span.low_confidence},
                    });
                }
                done["ocr_numeric_spans"] = std::move(spans_json);
            }
            writer_.emit("turn_completed", std::move(done));
        } catch (const std::exception & e) {
            if (ctx_) {
                llama_moe_park_expert_memory(ctx_);
            }
            set_state(model_ ? "ready" : "idle");
            emit_rejected("generate_turn", request_id, e.what());
        }
    }

    void execute_unload_model(const Json & req) {
        std::optional<std::string> request_id;
        try {
            request_id = optional_string(req, "request_id");
            set_state("unloading");
            unload_locked();
            set_state("idle");
            Json ev = Json::object();
            if (request_id.has_value()) ev["request_id"] = *request_id;
            add_footprint(ev);
            writer_.emit("model_unloaded", std::move(ev));
        } catch (const std::exception & e) {
            set_state(model_ ? "ready" : "idle");
            emit_rejected("unload_model", request_id, e.what());
        }
    }

    void execute_shutdown(const Json & req) {
        const auto request_id = optional_string(req, "request_id");
        set_state("stopping");
        unload_locked();
        Json ev = Json::object();
        if (request_id.has_value()) ev["request_id"] = *request_id;
        add_footprint(ev);
        writer_.emit("bye", std::move(ev));
        shutdown_completed_.store(true, std::memory_order_release);
        signal_shutdown_pipe();
    }

    void signal_shutdown_pipe() {
        if (shutdown_pipe_[1] >= 0) {
            const uint8_t b = 1;
            (void)write(shutdown_pipe_[1], &b, 1);
        }
    }

    JsonLineWriter & writer_;
    int shutdown_pipe_[2] = {-1, -1};
    std::atomic<bool> shutdown_completed_{false};

    // Command queue (reader -> worker)
    std::mutex queue_mutex_;
    std::condition_variable queue_cv_;
    std::deque<QueuedCommand> queue_;
    bool stdin_eof_ = false;
    bool shutdown_queued_ = false;
    std::thread worker_;

    // Shared observable state for out-of-band get_status / cancel_turn
    std::mutex state_mutex_;
    std::string state_name_ = "idle";
    std::string active_request_id_;
    bool model_loaded_ = false;
    std::string loaded_model_path_;
    int32_t loaded_n_ctx_ = 0;
    bool has_mmproj_ = false;
    bool les_active_ = false;
    bool thinking_keep_ = true;
    bool supports_thinking_ = false;
    int32_t moe_slot_bank_ = 0;
    bool has_moe_geometry_ = false;
    llama_moe_experts_geometry moe_geometry_{};

    std::atomic<bool> cancel_requested_{false};

    // Worker-owned inference handles
    llama_model * model_ = nullptr;
    llama_context * ctx_ = nullptr;
    const llama_vocab * vocab_ = nullptr;
    mtmd_context * mtmd_ctx_ = nullptr;
    common_chat_templates_ptr chat_templates_;
    int32_t n_batch_ = kDefaultBatch;
};

} // namespace

int main(int argc, char ** argv) {
    std::signal(SIGPIPE, SIG_IGN);
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--verbose") == 0) {
            g_verbose_logs.store(true, std::memory_order_relaxed);
        }
    }

    try {
        JsonLineWriter writer;
        TurnBasedHelper helper(writer);
        helper.emit_startup_hello();
        return helper.run_stdio_loop();
    } catch (const std::exception & e) {
        std::fprintf(stderr, "sidelamp-turnbased-helper fatal: %s\n", e.what());
        return EXIT_FAILURE;
    }
}
