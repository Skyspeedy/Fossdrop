# Architecture and trust boundaries

The process owns one Dart `Session`, independent of the widget tree. It stores
the installation identity and trusted peer settings using the OS credential
store, manages mDNS and passes commands to a C++17 library via a narrow C ABI.
One native listener and bounded worker threads perform blocking file operations,
checksums, socket I/O and TLS. Dart drains the event queue; reply and cancel
commands are keyed by job ID. There is no Internet service, account or relay.

## Pairing and transport

* Discovery is an **untrusted** hint. The local service advertises a generated
  label, port, protocol version and public identity. These can be observed and
  correlated by LAN participants. No file metadata or pairing code is advertised.
  The manual route is a private IPv4 address and listening port.
* OpenSSL requires TLS 1.3 and client and server certificates on each connection.
  TLS verifies possession of the keys. These are private self-signed identities,
  not Web PKI names. The trust decision is SHA-256 over DER SubjectPublicKeyInfo
  on both ends. A server checks its saved pins before accepting file metadata;
  the client also checks the server pin and waits for authorization before
  sending any metadata. No tickets or session resumption. No fallback to HTTP.
* A fresh QR contains the inviter pin and eight-digit random code. A code-only
  join can start without a known pin. During pairing only, both sides run the
  complete Mbed TLS EC-JPAKE handshake (Thread EC-JPAKE AES-128-CCM-8 suite,
  inner TLS 1.2) over the mutually authenticated but as-yet-untrusted TLS 1.3
  stream. Only that password-authenticated suite is enabled for this step.
  The application never sends the password. Inside the PAKE channel both ends
  compare the RFC 9266 `tls-exporter` binding of the outer session. This binds
  password authentication to the exact TLS connection. The inner channel is
  discarded after this check; files use the outer TLS 1.3 channel exclusively.
* The inviter charges up to five attempts **before** running handshakes. A
  monotonic two-minute deadline applies to both the exchange and confirmations.
  Invitations are consumed atomically before prompting. Both people must compare
  the displayed value and confirm. Reject unknown requests even if names match.
  A photographed invitation or someone with physical access can use the code;
  an active LAN participant can exhaust attempts. This composition has functional
  tests, not an independent security review.
* Removing a peer cancels local access and any active jobs. Removal is signaled
  over the pinned channel when reachable. An offline stale peer learns on its
  next send, before disclosing file metadata. Loss of identity requires re-pairing.

## Transfer lifecycle

Offer name, size and SHA-256, then wait for Accept (default) or per-peer auto
accept. A decline creates no file. Private partial names are scoped to the
sender pin and content digest. The sender checks the existing prefix hash before
seeking; stale or damaged partials restart at zero. Retries reapply permission.
A 256 KiB buffer bounds the application file stream. After final verification,
publish by rename inside a new random inbox folder. The receiver rejects paths,
reserved Windows device names, control characters and bidi overrides. Files are
never launched. Received bytes are ordinary app-private files, not encrypted at
rest by the protocol. A trusted sender can consume disk space; the engine checks
free space and leaves a reserve. File hashing and prefix verification cost I/O.

## Phase 2 lifecycle (design only)

On Android a Kotlin foreground service, started while the activity is visible,
will own a single cached `FlutterEngine`. It starts the Dart entry point and
`Session` once. The activity attaches a view to that engine and detaches without
destroying it. Service-safe channels for notification actions and the network
listener must stay registered without an activity. File pickers and camera
remain activity-only. The event queue feeds notification actions even without
a rendered frame. The service will need a persistent notification, appropriate
foreground-service permissions and restart handling. A force-stop prevents
reception until relaunch. Platform power policies can interrupt it too.

Desktop will hide the window while retaining the event loop, Dart isolate,
tray controls and native listener. Quitting ends reception. None of these
background guarantees apply to the foreground-only first phase.
