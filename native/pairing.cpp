// SPDX-License-Identifier: Apache-2.0
#include "transport.h"

#include <mbedtls/ssl.h>
#include <openssl/rand.h>

namespace fd {
namespace {
// Mbed TLS implements the complete EC-JPAKE handshake, including key
// confirmation. Its transport is the already-established mutual TLS stream.
// No password, verifier or password-derived MAC is serialized by FossDrop.
struct Pairing {
  Channel& outer;
  Time until;
  mbedtls_ssl_config config;
  mbedtls_ssl_context session;

  Pairing(Channel& channel, Time deadline) : outer(channel), until(deadline) {
    mbedtls_ssl_config_init(&config);
    mbedtls_ssl_init(&session);
  }
  ~Pairing() {
    mbedtls_ssl_free(&session);
    mbedtls_ssl_config_free(&config);
  }

  static int write(void* ctx, const unsigned char* buf, size_t len) noexcept {
    try {
      auto& p = *static_cast<Pairing*>(ctx);
      if (Clock::now() >= p.until) return MBEDTLS_ERR_SSL_TIMEOUT;
      p.outer.writeBytes(buf, len);
      return static_cast<int>(len);
    } catch (...) { return MBEDTLS_ERR_SSL_CONN_EOF; }
  }
  static int read(void* ctx, unsigned char* buf, size_t len) noexcept {
    try {
      auto& p = *static_cast<Pairing*>(ctx);
      if (Clock::now() >= p.until) return MBEDTLS_ERR_SSL_TIMEOUT;
      p.outer.readBytes(buf, len, p.until);
      return static_cast<int>(len);
    } catch (...) { return MBEDTLS_ERR_SSL_CONN_EOF; }
  }
};
}  // namespace

void Channel::authenticateCode(bool host, const std::string& code, Time deadline) {
  constexpr auto error = "Wrong, expired or used code";
  Pairing p(*this, deadline);
  const int role = host ? MBEDTLS_SSL_IS_SERVER : MBEDTLS_SSL_IS_CLIENT;
  const int suites[] = {MBEDTLS_TLS_ECJPAKE_WITH_AES_128_CCM_8, 0};
  require(mbedtls_ssl_config_defaults(&p.config, role, MBEDTLS_SSL_TRANSPORT_STREAM,
                                      MBEDTLS_SSL_PRESET_DEFAULT) == 0, error);
  mbedtls_ssl_conf_ciphersuites(&p.config, suites);
  mbedtls_ssl_conf_rng(&p.config, [](void*, unsigned char* out, size_t size) {
    return RAND_bytes_ex(nullptr, out, size, 0) == 1 ? 0 : MBEDTLS_ERR_SSL_INTERNAL_ERROR;
  }, nullptr);
  require(mbedtls_ssl_setup(&p.session, &p.config) == 0, error);
  mbedtls_ssl_set_bio(&p.session, &p, Pairing::write, Pairing::read, nullptr);
  require(mbedtls_ssl_set_hs_ecjpake_password(&p.session,
          reinterpret_cast<const unsigned char*>(code.data()), code.size()) == 0, error);
  require(mbedtls_ssl_handshake(&p.session) == 0, error);

  // RFC 9266 tls-exporter channel binding. A relayed password exchange
  // across two distinct TLS connections must not authorize either of them.
  constexpr char label[] = "EXPORTER-Channel-Binding";
  unsigned char local[32], remote[32];
  require(SSL_export_keying_material(tls_.get(), local, sizeof local, label, sizeof label - 1,
                                     nullptr, 0, 1) == 1, error);
  require(mbedtls_ssl_write(&p.session, local, sizeof local) == sizeof local, error);
  require(mbedtls_ssl_read(&p.session, remote, sizeof remote) == sizeof remote, error);
  require(CRYPTO_memcmp(local, remote, sizeof local) == 0 && Clock::now() < deadline, error);
}
}  // namespace fd
