// SPDX-License-Identifier: Apache-2.0
#include "engine.h"
#include "transport.h"

#include <algorithm>
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <fstream>
#include <future>
#include <map>
#include <mutex>
#include <set>
#include <thread>

namespace fd {
namespace fs = std::filesystem;
using std::to_string;
using Lock = std::unique_lock<std::mutex>;
constexpr size_t chunk = 256 * 1024;
constexpr uint64_t reserve = 64 * 1024 * 1024;
constexpr uint64_t textLimit = 64 * 1024;
constexpr auto invitationLife = 120s;

static bool validPin(const std::string& pin) {
  return pin.size() == 64 && pin.find_first_not_of("0123456789abcdef") == std::string::npos;
}

static bool validName(const std::string& name) {
  if (!safeText(name, 240) || name.find_first_of("/\\:*?\"<>|") != std::string::npos ||
      name.back() == '.' || name.back() == ' ' || name.front() == ' ') return false;
  auto base = name.substr(0, name.find('.'));
  while (!base.empty() && base.back() == ' ') base.pop_back();
  for (char& c : base) if (c >= 'a' && c <= 'z') c -= 'a' - 'A';
  if (base == "AUX" || base == "CON" || base == "PRN" || base == "NUL" ||
      base == "CONIN$" || base == "CONOUT$") return false;
  if (base.size() >= 4 && (base.substr(0, 3) == "COM" || base.substr(0, 3) == "LPT")) {
    const auto digit = base.substr(3);
    if ((digit.size() == 1 && digit[0] >= '0' && digit[0] <= '9') ||
        digit == "\xc2\xb9" || digit == "\xc2\xb2" || digit == "\xc2\xb3") return false;
  }
  return true;
}

static std::string fileHash(const fs::path& path, uint64_t count, const Check& check) {
  std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> hash(EVP_MD_CTX_new(), EVP_MD_CTX_free);
  require(hash && EVP_DigestInit_ex(hash.get(), EVP_sha256(), nullptr), "Hash unavailable");
  if (count) {
    std::ifstream input(path, std::ios::binary);
    Bytes block(chunk);
    while (count) {
      check();
      auto len = static_cast<size_t>(std::min<uint64_t>(count, block.size()));
      require(input.read(reinterpret_cast<char*>(block.data()), len) &&
              EVP_DigestUpdate(hash.get(), block.data(), len), "Cannot read file");
      count -= len;
    }
  }
  unsigned char bytes[EVP_MAX_MD_SIZE];
  unsigned n = 0;
  require(EVP_DigestFinal_ex(hash.get(), bytes, &n));
  return hex(bytes, n);
}

struct Job {
  std::string id;
  std::string pin;  // guarded by Engine::mutex
  std::atomic<bool> cancelled{false};
  bool waiting = false;
  bool approved = false;
  bool visible = false;
  bool receiving = false;
  Time lastUpdate{};
};

struct Invitation {
  std::string code;
  Time expires{};
  int attempts = 0;
  uint64_t generation = 0;
};

class Engine {
 public:
  Engine(const char* path, const char* device, const char* saved)
      : identity(saved), root(fs::u8path(path)), name(device), listener(Socket::listenOn(port)) {
    require(root.is_absolute() && safeText(device, 80));
    for (auto dir : {root, root / "Partial", root / "Inbox"}) {
      fs::create_directories(dir);
      require(!fs::is_symlink(dir) && fs::is_directory(dir));
#ifndef _WIN32
      fs::permissions(dir, fs::perms::owner_all);
#endif
    }
    server = std::thread([this] {
      while (!stopping) {
        auto handle = listener.acceptOne();
        if (handle == invalid) continue;
        try {
          Socket connection(handle);
          if (!listening) continue;
          launch({}, [this, socket = std::move(connection)](Job& job) mutable {
            Channel channel(std::move(socket), identity, false, guard(job));
            incoming(job, channel);
            channel.finish();
          });
        } catch (const std::exception&) { /* Busy: the socket closes on scope exit. */ }
      }
    });
  }

  ~Engine() {
    stopping = true;
    changed.notify_all();
    server.join();
    for (auto& worker : workers) worker.wait();
    OPENSSL_cleanse(identity.secret.data(), identity.secret.size());
  }

  Fields call(const Fields& command);

 private:
  Identity identity;
  fs::path root;
  std::string name;
  int port = 0;
  Socket listener;
  std::thread server;
  std::atomic<bool> stopping{false};
  std::atomic<bool> listening{true};
  std::atomic<bool> acceptText{true};
  std::mutex mutex;
  std::condition_variable changed;
  Invitation invite;
  uint64_t invitationNumber = 0;
  std::deque<Fields> events;
  std::map<std::string, bool> contacts;
  std::vector<std::future<void>> workers;
  std::map<std::string, std::shared_ptr<Job>> jobs;
  uint64_t sequence = 0;

  Check guard(Job& job) {
    return [this, &job] { require(!stopping && !job.cancelled, "Cancelled"); };
  }

  void emit(Job& job, Fields event) {
    Lock lock(mutex);
    job.visible = true;
    events.push_back(std::move(event));
  }

  void progress(Job& job, uint64_t amount, uint64_t size) {
    auto now = Clock::now();
    if (now - job.lastUpdate < 100ms && amount != size) return;
    job.lastUpdate = now;
    Lock lock(mutex);
    if (events.size() < 128) events.push_back({"progress", job.id, to_string(amount), to_string(size)});
  }

  bool ask(Job& job, Fields event, Time until) {
    Lock lock(mutex);
    job.waiting = true;
    job.visible = true;
    events.push_back(std::move(event));
    changed.wait_until(lock, until, [&] { return !job.waiting || stopping || job.cancelled; });
    job.waiting = false;
    guard(job)();
    return job.approved && Clock::now() < until;
  }

  template<class Work>
  std::string launch(const std::string& pin, Work work) {
    Lock lock(mutex);
    require(!stopping && jobs.size() < 8 && events.size() < 256, "Busy, try again shortly");
    workers.erase(std::remove_if(workers.begin(), workers.end(), [](auto& w) {
      return w.wait_for(0s) == std::future_status::ready;
    }), workers.end());
    auto job = std::make_shared<Job>();
    job->id = to_string(++sequence);
    job->pin = pin;
    job->visible = !pin.empty();
    jobs[job->id] = job;
    try {
      workers.emplace_back(std::async(std::launch::async, [this, job, work = std::move(work)]() mutable {
        prepareWorker();
        std::string failure;
        try { work(*job); }
        catch (const Error& err) { failure = err.what(); }
        catch (const std::exception&) { failure = "File or connection unavailable"; }
        Lock lock(mutex);
        if (!failure.empty() && job->visible) events.push_back({"failed", job->id, failure});
        jobs.erase(job->id);
      }));
    } catch (...) {
      jobs.erase(job->id);
      throw;
    }
    return job->id;
  }

  void removeLocked(const std::string& pin) {
    if (!contacts.erase(pin)) return;
    for (auto& entry : jobs) if (entry.second->pin == pin) entry.second->cancelled = true;
    changed.notify_all();
    events.push_back({"removed", "0", pin});
  }

  void incoming(Job&, Channel&);
  void pair(Job&, Channel&, const std::string& remoteName, Time until, bool host);
  void receive(Job&, Channel&, bool automatic);
  void send(Job&, Channel&, const fs::path&, const std::string&, uint64_t, const std::string&);
};

Fields Engine::call(const Fields& c) {
  if (c[0] == "info") return {identity.id, to_string(port), identity.secret};
  if (c[0] == "checkName") {
    require(c.size() == 2 && validName(c[1]), "Unsupported file name");
    return {};
  }
  if (c[0] == "listen") {
    listening = c.at(1) == "on";
    return {};
  }
  if (c[0] == "textPolicy") {
    require(c.size() == 2 && (c[1] == "auto" || c[1] == "ask"));
    acceptText = c[1] == "auto";
    return {};
  }
  if (c[0] == "poll") {
    Lock lock(mutex);
    if (events.empty()) return {};
    Fields event = std::move(events.front());
    events.pop_front();
    return event;
  }
  if (c[0] == "invite") {
    Lock lock(mutex);
    invite = {randomCode(), Clock::now() + invitationLife, 5, ++invitationNumber};
    return {invite.code};
  }
  if (c[0] == "withdraw") {
    Lock lock(mutex);
    invite = {};
    return {};
  }
  if (c[0] == "reply" || c[0] == "cancel") {
    Lock lock(mutex);
    auto item = jobs.find(c.at(1));
    if (item == jobs.end()) return {};
    auto& job = *item->second;
    if (c[0] == "cancel") job.cancelled = true;
    else if (job.waiting) {
      job.approved = c.at(2) == "yes";
      job.waiting = false;
    }
    changed.notify_all();
    return {};
  }
  // Manual address entry may lack a discovery pin only for initial pairing.
  require(c.size() >= 2 && (validPin(c[1]) || (c[0] == "pair" && c[1] == "manual")) && c[1] != identity.id);
  auto pin = c[1];
  if (c[0] == "trust" || c[0] == "policy") {
    Lock lock(mutex);
    require(c[0] == "trust" || contacts.count(pin), "Device removed");
    contacts[pin] = c.at(2) == "auto";
    return {};
  }
  if (c[0] == "forget") {
    Lock lock(mutex);
    removeLocked(pin);
    if (c.size() == 2) return {};
  } else if (c[0] == "send") {
    Lock lock(mutex);
    require(c.size() == 6 && contacts.count(pin), "Pair this device first");
    require(validName(c[5]), "Unsupported file name");
  } else {
    require(c[0] == "pair" && c.size() == 5 && c[4].size() == 8);
    number(c[4], 99999999);
  }
  require(c.size() >= 4);
  const auto portNumber = static_cast<int>(number(c[3], 65535));
  return {launch(pin, [this, c, pin, portNumber](Job& job) {
    auto check = guard(job);
    fs::path path;
    uint64_t size = 0;
    std::string sum;
    if (c[0] == "send") {
      path = fs::u8path(c[4]);
      require(fs::is_regular_file(path) && !fs::is_symlink(path), "Choose a regular file");
      size = fs::file_size(path);
      sum = fileHash(path, size, check);
      emit(job, {"stage", job.id, "Connecting"});
    }
    auto socket = Socket::dial(c[2], portNumber, check);
    Channel channel(std::move(socket), identity, true, check);
    require(channel.peer == pin || (c[0] == "pair" && pin == "manual"), "Device identity changed");
    if (c[0] == "pair") {
      channel.send({"FD1", "pair"});
      require(channel.read(8s) == Fields{"pake"}, "Wrong, expired or used code");
      channel.authenticateCode(false, c[4], Clock::now() + 15s);
      channel.send({"compare", name});
      auto offer = channel.read();
      require(offer.size() == 2 && offer[0] == "compare", "Wrong, expired or used code");
      pair(job, channel, offer[1], Clock::now() + invitationLife, false);
    } else if (c[0] == "forget") {
      channel.send({"FD1", "forget"});
    } else {
      {
        Lock lock(mutex);
        require(contacts.count(pin), "Device removed");
      }
      send(job, channel, path, c[5], size, sum);
    }
    channel.finish();
  })};
}

void Engine::incoming(Job& job, Channel& ch) {
  auto request = ch.read(8s);
  require(request.size() >= 2 && request[0] == "FD1");
  Lock lock(mutex);
  require(listening, "Receiver paused");
  job.pin = ch.peer;
  if (request[1] == "pair") {
    require(request.size() == 2);
    if (Clock::now() >= invite.expires || !invite.attempts) {
      lock.unlock();
      ch.send({"invalid"});
      return;
    }
    // Charge attempts before entering the handshake, including concurrent ones.
    const auto generation = invite.generation;
    const auto deadline = invite.expires;
    const auto password = invite.code;
    --invite.attempts;
    lock.unlock();
    ch.send({"pake"});
    try {
      ch.authenticateCode(true, password, std::min(Clock::now() + 15s, deadline));
    } catch (...) {
      lock.lock();
      if (invite.generation == generation && !invite.attempts) events.push_back({"expired", "0"});
      throw;
    }
    auto hello = ch.read(5s);
    require(hello.size() == 2 && hello[0] == "compare" && safeText(hello[1], 80));
    lock.lock();
    require(invite.generation == generation && Clock::now() < deadline, "Invitation expired");
    invite = {};  // consume under the lock, before either confirmation prompt
    events.push_back({"expired", "0"});
    lock.unlock();
    ch.send({"compare", name});
    pair(job, ch, hello[1], deadline, true);
    return;
  }
  if (request[1] == "forget") {
    removeLocked(ch.peer);
    return;
  }
  require(request == Fields{"FD1", "send"});
  if (!contacts.count(ch.peer)) {
    lock.unlock();
    ch.send({"unpaired"});
    return;
  }
  for (const auto& item : jobs) {
    if (item.second->receiving && item.second->pin == ch.peer) {
      lock.unlock();
      ch.send({"busy"});
      return;
    }
  }
  job.receiving = true;
  const bool automatic = contacts.at(ch.peer);
  lock.unlock();
  ch.send({"ready"});
  receive(job, ch, automatic);
}

void Engine::pair(Job& job, Channel& ch, const std::string& remoteName, Time until, bool host) {
  require(safeText(remoteName, 80));
  bool yes = ask(job, {"confirm", job.id, ch.peer, remoteName, ch.comparison()}, until);
  ch.send({yes ? "yes" : "no"});
  require(yes, "Pairing declined or expired");
  emit(job, {"stage", job.id, "Waiting for confirmation"});
  auto decision = ch.read(std::chrono::duration_cast<std::chrono::seconds>(until - Clock::now()) + 1s);
  require(decision == Fields{"yes"} && Clock::now() < until, "Pairing declined or expired");
  // The device issuing the invitation owns the absolute two-minute deadline.
  auto optical = ch.opticalKey();
  if (host) ch.send({"paired"});
  else require(ch.read(5s) == Fields{"paired"}, "Pairing expired");
  Lock lock(mutex);
  guard(job)();
  contacts[ch.peer] = false;
  events.push_back({"paired", job.id, ch.peer, remoteName, std::move(optical)});
}

void Engine::send(Job& job, Channel& ch, const fs::path& path, const std::string& file,
                  uint64_t size, const std::string& sum) {
  ch.send({"FD1", "send"});
  auto response = ch.read();
  if (response == Fields{"unpaired"}) {
    Lock lock(mutex);
    removeLocked(ch.peer);
    throw Error("Pairing removed by the other device");
  }
  require(response == Fields{"ready"}, "Receiver busy");
  emit(job, {"stage", job.id, "Waiting for acceptance"});
  ch.send({"file", file, to_string(size), sum});
  response = ch.read(130s);
  require(response == Fields{"accepted"}, "Transfer declined or storage full");
  emit(job, {"stage", job.id, "Checking resume point"});
  auto resume = ch.read(1800s);
  require(resume.size() == 3 && resume[0] == "offset" && validPin(resume[2]));
  auto offset = number(resume[1], size);
  if (fileHash(path, offset, guard(job)) != resume[2]) offset = 0;
  ch.send({"start", to_string(offset)});
  emit(job, {"begin", job.id, ch.peer, "send", file, to_string(size), to_string(offset)});
  std::ifstream input(path, std::ios::binary);
  require(static_cast<bool>(input.seekg(static_cast<std::streamoff>(offset))), "Cannot read file");
  Bytes block(chunk);
  while (offset < size) {
    auto len = static_cast<size_t>(std::min<uint64_t>(size - offset, block.size()));
    require(static_cast<bool>(input.read(reinterpret_cast<char*>(block.data()), len)), "Source changed");
    ch.writeBytes(block.data(), len);
    offset += len;
    progress(job, offset, size);
  }
  emit(job, {"stage", job.id, "Verifying checksum"});
  auto verification = ch.read(1800s);
  require(verification != Fields{"invalid-text"}, "Recipient rejected invalid plain text");
  require(verification == Fields{"verified", sum}, "Checksum mismatch");
  emit(job, {"sent", job.id});
}

void Engine::receive(Job& job, Channel& ch, bool automatic) {
  auto offer = ch.read();
  require(offer.size() == 4 && offer[0] == "file" && validName(offer[1]) && validPin(offer[3]));
  const auto& file = offer[1];
  auto size = number(offer[2], INT64_MAX);
  const auto& sum = offer[3];
  // The text composer and plain-text share action already use this name on
  // the wire. Keep older senders compatible and verify the body before saving.
  const bool text = file == "Shared text.txt" && size > 0 && size <= textLimit;
  const bool autoText = text && acceptText;
  if (!(text ? autoText : automatic) &&
      !ask(job, {"offer", job.id, ch.peer, file, offer[2]}, Clock::now() + 120s)) {
    ch.send({"declined"});
    throw Error("Declined");
  }
  // The remote name is only used after verification inside a fresh directory.
  // A sender cannot discover or reuse a different device's partial files.
  const auto partial = root / "Partial" / (digest(ch.peer + sum) + ".part");
  require(!fs::is_symlink(partial));
  uint64_t offset = fs::exists(partial) ? fs::file_size(partial) : 0;
  if (offset > size) offset = 0;
  if (fs::space(root).available < size - offset + reserve) {
    ch.send({"full"});
    throw Error("Not enough free space");
  }
  ch.send({"accepted"});
  emit(job, {"stage", job.id, "Checking resume point"});
  ch.send({"offset", to_string(offset), fileHash(partial, offset, guard(job))});
  auto start = ch.read(1800s);
  require(start.size() == 2 && start[0] == "start" && (start[1] == "0" || start[1] == to_string(offset)));
  if (start[1] == "0") offset = 0;
  emit(job, {"begin", job.id, ch.peer, "receive", file, offer[2], to_string(offset)});
  {
    std::ofstream output(partial, std::ios::binary | (offset ? std::ios::app : std::ios::trunc));
    require(static_cast<bool>(output), "Cannot save file");
    Bytes block(chunk);
    while (offset < size) {
      auto len = static_cast<size_t>(std::min<uint64_t>(size - offset, block.size()));
      ch.readBytes(block.data(), len, Clock::now() + 60s);
      output.write(reinterpret_cast<char*>(block.data()), len);
      require(static_cast<bool>(output), "Storage full");
      offset += len;
      progress(job, offset, size);
    }
    output.close();
    require(static_cast<bool>(output), "Cannot finish saving file");
  }
  emit(job, {"stage", job.id, "Verifying checksum"});
  if (fs::file_size(partial) != size || fileHash(partial, size, guard(job)) != sum) {
    fs::remove(partial);
    ch.send({"corrupt"});
    throw Error("Checksum mismatch");
  }
  if (autoText) {
    std::string body(static_cast<size_t>(size), '\0');
    bool valid = false;
    {
      std::ifstream input(partial, std::ios::binary);
      valid = static_cast<bool>(input.read(body.data(), body.size())) && safeText(body, textLimit, true);
    }
    if (!valid) {
      fs::remove(partial);
      ch.send({"invalid-text"});
      throw Error("Invalid plain text");
    }
  }
  guard(job)();
  auto folder = root / "Inbox" / randomId();
  require(fs::create_directory(folder), "Cannot create inbox folder");
  auto destination = folder / fs::u8path(file);
  require(destination.parent_path() == folder);
  fs::rename(partial, destination);
  emit(job, {"received", job.id, file, destination.u8string()});
  ch.send({"verified", sum});
}
}  // namespace fd

extern "C" void* fd_start(const char* directory, const char* name, const char* identity) {
  try { return new fd::Engine(directory, name, identity); }
  catch (...) { return nullptr; }
}

extern "C" const char* fd_call(void* engine, const char* command) {
  static thread_local std::string result;
  try {
    auto fields = static_cast<fd::Engine*>(engine)->call(fd::unpack(command));
    fields.insert(fields.begin(), "ok");
    result = fd::pack(fields);
  } catch (const fd::Error& e) { result = fd::pack({"error", e.what()}); }
  catch (...) { result = "error\nOperation failed"; }
  return result.c_str();
}

extern "C" void fd_stop(void* engine) { delete static_cast<fd::Engine*>(engine); }
