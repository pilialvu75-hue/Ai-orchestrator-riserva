#pragma once
// Host qualification ONLY. No Android headers or behavior are replaced in APKs.
#include <cstdarg>
#include <cstdio>

constexpr int ANDROID_LOG_INFO = 4;
constexpr int ANDROID_LOG_ERROR = 6;
inline int __android_log_print(int priority, const char* tag, const char* format, ...) {
    if (priority < ANDROID_LOG_ERROR) return 0;
    std::fprintf(stderr, "[%s] ", tag);
    va_list args;
    va_start(args, format);
    const int count = std::vfprintf(stderr, format, args);
    va_end(args);
    std::fputc('\n', stderr);
    return count;
}
inline int __android_log_write(int priority, const char* tag, const char* text) {
    if (priority < ANDROID_LOG_ERROR) return 0;
    return std::fprintf(stderr, "[%s] %s", tag, text);
}
