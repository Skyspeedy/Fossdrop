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

## Phase 2 lifecycle

Background receiving is opt-in. Its preference is stored separately from each
peer's consent policy. Only file offers can be answered from notifications;
pairing always requires the app. The same session handles foreground and
background events. Returning to the app dismisses pending offer alerts and
shows the pending requests in the UI. Files are never opened by a notification.
Notification content includes sender, file name and size for offers. Delivery
and lock-screen visibility depend on system settings.

On Android, `ReceiverHost` retains the first activity's Flutter engine in the
app process. A subsequent activity reattaches without starting another session.
The attached activity launches native pickers and owns the camera lifecycle;
document and folder result state lives with the retained engine. Notification
actions go through a separate engine channel. `ReceiveService` runs as a
`connectedDevice` foreground service with an ongoing notification. Startup
requires notifications to be allowed. Once Android receives the service start
request, the retained engine receives the result even if the activity is
recreated. The service is not sticky. Force-stop,
process loss and reboot require reopening the app. Battery policies may still
restrict networking. With the switch off, leaving the foreground pauses mDNS
and rejects new connections without terminating an existing transfer.

An unexported receiver handles immutable, single-use Accept and Decline intents
while unlocked. Each is bound to a specific pending offer with a fresh random
token. Dart also checks the live request before answering. Expiry, removal or
answering dismisses the alert. Notification delivery uses local OS APIs only.

Windows uses a shell notification icon; Linux uses Ayatana AppIndicator and
libnotify, minimizing instead of hiding when there is no tray host. With the
switch enabled, closing retains the event loop, Dart isolate and listener.
Tray Open restores the window; Quit exits. Desktop notifications bring the
user back to the app for decisions. An ordinary open desktop window can still
receive while unfocused, regardless of the close-to-tray setting.

## Phase 3 content

The wire format stays file-based. Text is staged as UTF-8 in a random private
draft directory, retained for retry and removed on success, dismissal or next
startup. The offer and notifications contain a fixed filename, never the note.
Android prioritizes an attached stream over caption text. Images use the
original file stream. Suffixes are UI hints only. Preview is explicitly invoked
and restricted by decoder, dimensions and byte count. Flutter produces a
thumbnail directly when the codec supports it; PNG has a smaller pixel budget
because it can require a full decode. Preview images are released when the
dialog closes. No preview is needed to receive, verify, save or clear an item.

### Android file manager

The Android browser accepts individual local document trees with persisted
read/write grants. Each action rechecks the grant. Android 11+ can also grant
all-files access through system settings to browse primary shared storage.
FossDrop checks this separately, uses relative paths under the canonical shared
root, and passes a read-only content URI to the selected viewer. Direct previews
read the original; only staged preview files are removed after viewing.

The file bridge serializes edits off the UI thread. Direct moves use the file
system's move operation; copies and provider moves stream through a 256 KiB
buffer and check the destination SHA-256. Provider moves recheck the source
before deletion. A failed removal may leave two copies. Single-file operations
do not recursively delete directories. File selection and receipt remain
separate from file management.

## Phase 4 Android radio experiments

The attached Activity owns the radio channel. Permission requests occur on
explicit start only. BLE uses non-connectable service data: four bytes of
public pin prefix, private IPv4 and big-endian TCP port. This exposes a
correlatable identifier and local address to nearby observers. Only one
unambiguous saved pin can resolve a hint. Unknown, self, expired and malformed
hints are dropped. Manual and mDNS routes take precedence. A spoofed hint can
disrupt discovery but cannot change the full pin passed to the TLS client.

Android Wi-Fi P2P discovers devices and requests a group after a user choice.
OS device names are untrusted. Group formation refreshes mDNS and shows the
local address for manual routing. A group is only a network; device selection,
pairing, policy and the native transfer protocol are unchanged. No global
process network binding or persistent radio preference is installed.

## Phase 5 optical file transfer

The standard QR and eight-digit code are single-use pairing invitations.
Only the invitation parser consumes those payloads. The existing screenshot
round-trip test covers this path.

Optical file transfer is an opt-in, per-session experiment. All three builds
can display a repeating sequence; Android can scan it. It borrows the RGB layer
technique from [optical-transfer wire v4](https://github.com/KrisCris/optical-transfer/blob/main/docs/wire-v4.md)
and uses FossDrop's own framing: one standard QR layer in black-and-white or
three independent QR layers in red, green and blue, with shared finder and
timing patterns. Indexed blocks repeat; the receiver ignores duplicates and
can fill gaps on later passes in either mode. The receiver processes one
bounded camera image at a time and discards frames while busy.

Optical sharing is direct and unpaired. The display carries a 128 KiB maximum
file as visible plaintext QR frames; anyone who can see the display can read
and reproduce them. Filename, SHA-256 and creation time accompany the file.
The SHA-256 check detects accidental corruption but is not authentication: a
malicious sender can replace the file and checksum. The five-minute transfer
expiry and clock-skew check limit stale transfers but do not establish sender
identity. There is no sender delivery receipt.

The receiver always asks for confirmation, regardless of paired-device
auto-accept policy, then checks the checksum and native filename rules. It
reserves a replay marker before publishing into a new private inbox directory
by rename. Clearing the inbox does not clear replay markers; expired markers
are pruned on subsequent receipts. See the [camera benchmark](qr-benchmark.md)
for the real-device verification protocol.

## Phase 5 Android file selection

The lightweight browser lists explicitly granted local document trees and
does not mix them with **Recently received**. It does not generate thumbnails
and limits provider listings to 1,000 entries at a time. Android decides which
folders can be granted. A
selection from the system picker or document tree is copied off the UI thread
to cache in 256 KiB chunks. Where a document provider permits it, FossDrop
holds a read grant during the copy so it can recover on process restart.
Removing a folder revokes its persisted grant; cache copies are private and
old copies are pruned on later staging.
