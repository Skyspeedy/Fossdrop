// SPDX-License-Identifier: Apache-2.0
#pragma once

#ifdef _WIN32
#define FD_API __declspec(dllexport)
#else
#define FD_API __attribute__((visibility("default"))) __attribute__((used))
#endif

// Calls borrow UTF-8 input only until return. Output belongs to the caller's
// thread and remains valid until its next call. Use one owner per engine.
extern "C" {
FD_API void* fd_start(const char* directory, const char* name, const char* identity);
FD_API const char* fd_call(void* engine, const char* command);
FD_API void fd_stop(void* engine);
}
