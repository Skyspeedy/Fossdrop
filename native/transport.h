// SPDX-License-Identifier: Apache-2.0
#pragma once

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#endif
#include <openssl/ssl.h>
#include <array>
#include <atomic>
#include <chrono>
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace fd {
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Time = Clock::time_point;
using Fields = std::vector<std::string>;
using Check = std::function<void()>;
using Bytes = std::vector<unsigned char>;
using Context = std::unique_ptr<SSL_CTX, decltype(&SSL_CTX_free)>;
using Session = std::unique_ptr<SSL, decltype(&SSL_free)>;
using Error = std::runtime_error;

void require(bool condition, const char* message = "Invalid request");
std::string hex(const unsigned char* data, size_t size);
std::string randomId();
std::string randomCode();
std::string digest(const std::string& value);
uint64_t number(const std::string& value, uint64_t max);
Fields unpack(const std::string& data);
std::string pack(const Fields& fields);
bool safeText(const std::string& text, size_t limit, bool plainBody = false);
void prepareWorker();

// Both TLS roles use the same installation certificate. The serialized secret
// goes only to the OS credential store, never to discovery or the wire.
class Identity {
 public:
  explicit Identity(const std::string& saved);
  Context context{nullptr, SSL_CTX_free};
  std::string id;
  std::string secret;
};

#ifdef _WIN32
using Handle = SOCKET;
constexpr Handle invalid = INVALID_SOCKET;
#else
using Handle = int;
constexpr Handle invalid = -1;
#endif

class Socket {
 public:
  explicit Socket(Handle handle);
  Socket(Socket&& other) noexcept;
  Socket(const Socket&) = delete;
  ~Socket();
  static Socket listenOn(int& port);
  static Socket dial(const std::string& ip, int port, const Check& check);
  Handle acceptOne() const;
  bool ready(bool write) const;
  Handle handle;
};

class Channel {
 public:
  Channel(Socket socket, const Identity& identity, bool client, Check check);
  std::string peer;
  std::string comparison() const;
  std::string opticalKey() const;
  void authenticateCode(bool host, const std::string& code, Time deadline);
  void send(const Fields& fields);
  Fields read(std::chrono::seconds wait = 30s);
  void writeBytes(const void* buffer, size_t len);
  void readBytes(void* buffer, size_t len, Time deadline);
  void finish();

 private:
  void retry(int result, Time deadline);
  Socket socket_;
  Session tls_{nullptr, SSL_free};
  Check check_;
};
}  // namespace fd
