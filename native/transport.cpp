// SPDX-License-Identifier: Apache-2.0
#include "transport.h"

#include <openssl/err.h>
#include <openssl/rand.h>
#include <openssl/sha.h>
#include <algorithm>
#include <cstring>
#include <limits>
#include <utility>
#ifndef _WIN32
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#else
using socklen_t = int;
#endif

namespace fd {
void require(bool condition, const char* message) {
  if (!condition) throw Error(message);
}

std::string hex(const unsigned char* data, size_t size) {
  static constexpr char alphabet[] = "0123456789abcdef";
  std::string result;
  result.reserve(size * 2);
  for (size_t i = 0; i < size; ++i) {
    result += alphabet[data[i] >> 4];
    result += alphabet[data[i] & 15];
  }
  return result;
}

static Bytes unhex(const std::string& text) {
  require(text.size() % 2 == 0 && text.size() <= 8192);
  Bytes bytes(text.size() / 2);
  for (size_t i = 0; i < bytes.size(); ++i) {
    bytes[i] = static_cast<unsigned char>(std::stoi(text.substr(2 * i, 2), nullptr, 16));
  }
  require(hex(bytes.data(), bytes.size()) == text);
  return bytes;
}

std::string randomId() {
  unsigned char bytes[16];
  require(RAND_bytes(bytes, sizeof bytes) == 1, "Secure randomness unavailable");
  return hex(bytes, sizeof bytes);
}

std::string randomCode() {
  std::string result;
  while (result.size() != 8) {
    unsigned char digit;
    require(RAND_bytes(&digit, 1) == 1, "Secure randomness unavailable");
    if (digit < 250) result += static_cast<char>('0' + digit % 10);
  }
  return result;
}

std::string digest(const std::string& value) {
  unsigned char hash[SHA256_DIGEST_LENGTH];
  require(SHA256(reinterpret_cast<const unsigned char*>(value.data()), value.size(), hash));
  return hex(hash, sizeof hash);
}

uint64_t number(const std::string& value, uint64_t max) {
  require(!value.empty() && value.size() <= 20);
  uint64_t n = 0;
  for (char c : value) {
    require(c >= '0' && c <= '9');
    const auto digit = static_cast<unsigned>(c - '0');
    require(digit <= max && n <= (max - digit) / 10);
    n = n * 10 + digit;
  }
  return n;
}

Fields unpack(const std::string& data) {
  require(data.find('\0') == std::string::npos);
  Fields fields;
  size_t start = 0;
  while (true) {
    require(fields.size() < 16);
    auto end = data.find('\n', start);
    fields.push_back(data.substr(start, end - start));
    if (end == std::string::npos) return fields;
    start = end + 1;
  }
}

std::string pack(const Fields& fields) {
  std::string data;
  for (size_t i = 0; i < fields.size(); ++i) {
    require(fields[i].find_first_of("\n\0", 0, 2) == std::string::npos);
    if (i) data += '\n';
    data += fields[i];
  }
  return data;
}

bool safeText(const std::string& text, size_t limit, bool plainBody) {
  if (text.empty() || text.size() > limit) return false;
  const auto* ptr = reinterpret_cast<const unsigned char*>(text.data());
  const auto* end = ptr + text.size();
  while (ptr < end) {
    unsigned c = *ptr++;
    if (c >= 128) {
      if (c < 0xc2 || c > 0xf4) return false;
      int extra = c < 0xe0 ? 1 : (c < 0xf0 ? 2 : 3);
      if (end - ptr < extra) return false;
      c &= 0x7f >> (extra + 1);
      for (int i = 0; i < extra; ++i) {
        if ((*ptr & 0xc0) != 0x80) return false;
        c = (c << 6) | (*ptr++ & 63);
      }
      if ((extra == 2 && c < 0x800) || (extra == 3 && c < 0x10000) ||
          (c >= 0xd800 && c <= 0xdfff) || c > 0x10ffff) return false;
    }
    if (c < 32 && !(plainBody && (c == '\t' || c == '\n' || c == '\r'))) return false;
    if ((c >= 127 && c <= 159) || (!plainBody && ((c >= 0x2028 && c <= 0x202e) ||
        (c >= 0x2066 && c <= 0x2069)))) return false;
  }
  return true;
}

static std::string fingerprint(const X509* cert) {
  require(cert != nullptr, "Missing certificate");
  auto* key = X509_get0_pubkey(cert);
  require(key != nullptr, "Missing public key");
  int size = i2d_PUBKEY(key, nullptr);
  require(size > 0 && size < 8192, "Invalid public key");
  std::string der(size, '\0');
  auto* out = reinterpret_cast<unsigned char*>(der.data());
  require(i2d_PUBKEY(key, &out) == size, "Cannot encode public key");
  return digest(der);
}

Identity::Identity(const std::string& saved) {
#ifdef _WIN32
  static const int startup = [] { WSADATA wsa; return WSAStartup(MAKEWORD(2, 2), &wsa); }();
  require(startup == 0, "Network initialization failed");
#endif
  std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key(nullptr, EVP_PKEY_free);
  std::unique_ptr<X509, decltype(&X509_free)> cert(nullptr, X509_free);
  if (saved.empty()) {
    key.reset(EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "prime256v1"));
    cert.reset(X509_new());
    require(key && cert && X509_set_version(cert.get(), 2) &&
            ASN1_INTEGER_set(X509_get_serialNumber(cert.get()), 1) &&
            X509_gmtime_adj(X509_getm_notBefore(cert.get()), -86400) &&
            X509_gmtime_adj(X509_getm_notAfter(cert.get()), 20L * 365 * 86400) &&
            X509_set_pubkey(cert.get(), key.get()), "Could not create identity");
    std::unique_ptr<X509_NAME, decltype(&X509_NAME_free)> name(X509_NAME_new(), X509_NAME_free);
    require(name && X509_NAME_add_entry_by_txt(name.get(), "CN", MBSTRING_ASC,
            reinterpret_cast<const unsigned char*>("FossDrop"), -1, -1, 0) &&
            X509_set_subject_name(cert.get(), name.get()) && X509_set_issuer_name(cert.get(), name.get()) &&
            X509_sign(cert.get(), key.get(), EVP_sha256()) > 0);
    int k = i2d_PrivateKey(key.get(), nullptr), c = i2d_X509(cert.get(), nullptr);
    require(k > 0 && c > 0);
    Bytes bytes(k + c);
    auto* p = bytes.data();
    require(i2d_PrivateKey(key.get(), &p) == k && i2d_X509(cert.get(), &p) == c);
    secret = hex(bytes.data(), bytes.size());
    OPENSSL_cleanse(bytes.data(), bytes.size());
  } else {
    auto bytes = unhex(saved);
    const auto* p = bytes.data();
    const auto* end = p + bytes.size();
    key.reset(d2i_AutoPrivateKey(nullptr, &p, static_cast<long>(bytes.size())));
    cert.reset(d2i_X509(nullptr, &p, static_cast<long>(end - p)));
    OPENSSL_cleanse(bytes.data(), bytes.size());
    require(key && cert && p == end, "Invalid stored identity");
    secret = saved;
  }
  id = fingerprint(cert.get());
  context.reset(SSL_CTX_new(TLS_method()));
  auto* ctx = context.get();
  require(ctx && SSL_CTX_set_min_proto_version(ctx, TLS1_3_VERSION) &&
          SSL_CTX_use_certificate(ctx, cert.get()) && SSL_CTX_use_PrivateKey(ctx, key.get()) &&
          SSL_CTX_check_private_key(ctx), "Could not initialize TLS 1.3");
  SSL_CTX_set_session_cache_mode(ctx, SSL_SESS_CACHE_OFF);
  SSL_CTX_set_num_tickets(ctx, 0);
  // No CA authority: TLS proves possession of each leaf's private key. Trust
  // is decided by the SPKI pin in Engine, or by PAKE and both confirmations.
  SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT,
                     [](int, X509_STORE_CTX*) { return 1; });
  SSL_CTX_set_verify_depth(ctx, 1);
  SSL_CTX_set_max_cert_list(ctx, 16384);
}

void prepareWorker() {
#ifndef _WIN32
  sigset_t set;
  sigemptyset(&set);
  sigaddset(&set, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &set, nullptr);
#endif
}

static void closeHandle(Handle handle) {
#ifdef _WIN32
  closesocket(handle);
#else
  close(handle);
#endif
}

Socket::Socket(Handle h) : handle(h) {
  require(h != invalid, "Cannot create socket");
#ifdef _WIN32
  u_long on = 1;
  const bool ok = ioctlsocket(h, FIONBIO, &on) == 0;
#else
  const bool ok = fcntl(h, F_SETFL, O_NONBLOCK) == 0 && fcntl(h, F_SETFD, FD_CLOEXEC) == 0;
#endif
  if (!ok) {
    closeHandle(h);
    throw Error("Cannot configure socket");
  }
}
Socket::Socket(Socket&& other) noexcept : handle(std::exchange(other.handle, invalid)) {}
Socket::~Socket() { if (handle != invalid) closeHandle(handle); }

bool Socket::ready(bool write) const {
#ifdef _WIN32
  WSAPOLLFD p{handle, static_cast<short>(write ? POLLWRNORM : POLLRDNORM), 0};
  return WSAPoll(&p, 1, 150) > 0;
#else
  pollfd p{handle, static_cast<short>(write ? POLLOUT : POLLIN), 0};
  return poll(&p, 1, 150) > 0;
#endif
}

static bool local(in_addr address) {
  const uint32_t ip = ntohl(address.s_addr);
  return (ip >> 24) == 10 || (ip >> 24) == 127 || (ip >> 20) == 0xac1 ||
         (ip >> 16) == 0xc0a8 || (ip >> 16) == 0xa9fe;
}

Socket Socket::listenOn(int& port) {
  Socket s(socket(AF_INET, SOCK_STREAM, 0));
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  socklen_t size = sizeof addr;
  require(bind(s.handle, reinterpret_cast<sockaddr*>(&addr), size) == 0 &&
          listen(s.handle, 8) == 0 && getsockname(s.handle, reinterpret_cast<sockaddr*>(&addr), &size) == 0,
          "Cannot listen on the local network");
  port = ntohs(addr.sin_port);
  return s;
}

Handle Socket::acceptOne() const {
  if (!ready(false)) return invalid;
  sockaddr_in addr{};
  socklen_t len = sizeof addr;
  Handle h = accept(handle, reinterpret_cast<sockaddr*>(&addr), &len);
  if (h != invalid && !local(addr.sin_addr)) {
    closeHandle(h);
    return invalid;
  }
  return h;
}

Socket Socket::dial(const std::string& ip, int port, const Check& check) {
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(static_cast<uint16_t>(port));
  require(port > 0 && inet_pton(AF_INET, ip.c_str(), &addr.sin_addr) == 1 && local(addr.sin_addr),
          "Use a private LAN address");
  Socket s(socket(AF_INET, SOCK_STREAM, 0));
  if (connect(s.handle, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0) {
#ifdef _WIN32
    require(WSAGetLastError() == WSAEWOULDBLOCK, "Could not connect");
#else
    require(errno == EINPROGRESS, "Could not connect");
#endif
    const auto deadline = Clock::now() + 8s;
    while (!s.ready(true)) {
      check();
      require(Clock::now() < deadline, "Connection timed out");
    }
    int err = 0;
    socklen_t len = sizeof err;
    require(getsockopt(s.handle, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&err), &len) == 0 && err == 0,
            "Could not connect");
  }
  return s;
}

Channel::Channel(Socket socket, const Identity& identity, bool client, Check check)
    : socket_(std::move(socket)), tls_(SSL_new(identity.context.get()), SSL_free), check_(std::move(check)) {
  require(tls_ && SSL_set_fd(tls_.get(), static_cast<int>(socket_.handle)), "TLS unavailable");
  if (client) SSL_set_connect_state(tls_.get());
  else SSL_set_accept_state(tls_.get());
  const auto deadline = Clock::now() + 8s;
  for (;;) {
    ERR_clear_error();
    int result = SSL_do_handshake(tls_.get());
    if (result == 1) break;
    retry(result, deadline);
  }
  peer = fingerprint(SSL_get0_peer_certificate(tls_.get()));
  require(peer != identity.id, "This is your own device");
}

std::string Channel::comparison() const {
  constexpr char label[] = "EXPORTER-FossDrop-pair-v1";
  unsigned char value[4];
  require(SSL_export_keying_material(tls_.get(), value, sizeof value, label, sizeof label - 1,
                                     nullptr, 0, 0) == 1, "Cannot compare identities");
  return hex(value, sizeof value);
}

std::string Channel::opticalKey() const {
  constexpr char label[] = "EXPORTER-FossDrop-optical-v1";
  unsigned char value[32];
  require(SSL_export_keying_material(tls_.get(), value, sizeof value, label, sizeof label - 1,
                                     nullptr, 0, 0) == 1, "Cannot initialize optical sharing");
  auto result = hex(value, sizeof value);
  OPENSSL_cleanse(value, sizeof value);
  return result;
}

void Channel::retry(int result, Time deadline) {
  int reason = SSL_get_error(tls_.get(), result);
  require(reason == SSL_ERROR_WANT_WRITE || reason == SSL_ERROR_WANT_READ,
          "Connection interrupted");
  do {
    check_();
    require(Clock::now() < deadline, "Connection timed out");
  } while (!socket_.ready(reason == SSL_ERROR_WANT_WRITE));
}

void Channel::writeBytes(const void* buffer, size_t len) {
  auto* src = static_cast<const unsigned char*>(buffer);
  const auto deadline = Clock::now() + 60s;
  while (len) {
    check_();
    ERR_clear_error();
    size_t count = 0;
    int result = SSL_write_ex(tls_.get(), src, len, &count);
    if (!result) retry(result, deadline);
    else { src += count; len -= count; }
  }
}

void Channel::readBytes(void* buffer, size_t len, Time deadline) {
  auto* dest = static_cast<unsigned char*>(buffer);
  while (len) {
    check_();
    ERR_clear_error();
    size_t count = 0;
    int result = SSL_read_ex(tls_.get(), dest, len, &count);
    if (!result) retry(result, deadline);
    else { dest += count; len -= count; }
  }
}

void Channel::send(const Fields& fields) {
  auto data = pack(fields);
  require(!data.empty() && data.size() <= 1024);
  uint32_t size = htonl(static_cast<uint32_t>(data.size()));
  writeBytes(&size, sizeof size);
  writeBytes(data.data(), data.size());
}

Fields Channel::read(std::chrono::seconds wait) {
  const auto deadline = Clock::now() + wait;
  uint32_t size;
  readBytes(&size, sizeof size, deadline);
  size = ntohl(size);
  require(size && size <= 1024, "Invalid message size");
  std::string data(size, '\0');
  readBytes(data.data(), size, deadline);
  return unpack(data);
}

void Channel::finish() { SSL_shutdown(tls_.get()); }
}  // namespace fd
