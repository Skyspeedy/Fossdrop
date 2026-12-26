// SPDX-License-Identifier: Apache-2.0
#pragma once
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <shellapi.h>
#include <string>
#include "resource.h"

class BackgroundReceiver {
  using Value = flutter::EncodableValue;
  using Map = flutter::EncodableMap;
  using Channel = flutter::MethodChannel<Value>;
  static constexpr UINT callback = WM_APP + 421;
  NOTIFYICONDATAW icon_{};
  bool enabled_ = false;
  UINT restart_ = RegisterWindowMessageW(L"TaskbarCreated");
  std::unique_ptr<Channel> channel_;
  std::wstring last_offer_;

  static std::wstring field(const Map& args, const char* key) {
    const auto& s = std::get<std::string>(args.at(Value(key)));
    int size = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    if (size <= 0) return {};
    std::wstring result(static_cast<size_t>(size), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, result.data(), size);
    result.pop_back();
    return result;
  }

  bool add() {
    icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    enabled_ = Shell_NotifyIconW(NIM_ADD, &icon_) != FALSE;
    return enabled_;
  }

  void show() {
    ShowWindow(icon_.hWnd, SW_RESTORE);
    SetForegroundWindow(icon_.hWnd);
  }

  void remove() {
    if (enabled_) Shell_NotifyIconW(NIM_DELETE, &icon_);
    enabled_ = false;
    last_offer_.clear();
  }

 public:
  void attach(HWND hwnd, flutter::BinaryMessenger* messenger) {
    icon_.cbSize = sizeof(icon_);
    icon_.hWnd = hwnd;
    icon_.uID = 1;
    icon_.uCallbackMessage = callback;
    icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
    GetWindowTextW(hwnd, icon_.szTip, static_cast<int>(_countof(icon_.szTip)));
    channel_ = std::make_unique<Channel>(messenger, "org.fossdrop/background",
                                          &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler([this](const flutter::MethodCall<Value>& call,
                                           std::unique_ptr<flutter::MethodResult<Value>> result) {
      const auto& method = call.method_name();
      if (method == "enable") {
        result->Success(Value(enabled_ || add()));
        return;
      }
      if (method == "disable") {
        remove();
        result->Success(Value(true));
        return;
      }
      if (enabled_) {
        const auto& args = std::get<Map>(*call.arguments());
        const auto job = field(args, "job");
        icon_.uFlags = NIF_INFO;
        if (method == "dismiss" && last_offer_ == job) {
          last_offer_.clear();
          icon_.szInfo[0] = L'\0';
          Shell_NotifyIconW(NIM_MODIFY, &icon_);
        } else if (method == "offer" || method == "result") {
          last_offer_ = method == "offer" ? job : L"";
          wcsncpy_s(icon_.szInfoTitle, field(args, "title").c_str(), _TRUNCATE);
          wcsncpy_s(icon_.szInfo, field(args, "body").c_str(), _TRUNCATE);
          icon_.dwInfoFlags = NIIF_INFO;
          if (!Shell_NotifyIconW(NIM_MODIFY, &icon_)) {
            result->Error("notification", "Windows tray unavailable");
            return;
          }
        }
      }
      result->Success();
    });
  }

  bool handle(UINT message, LPARAM param) {
    if (message == WM_DESTROY) {
      remove();
      channel_.reset();
    }
    if (!enabled_) return false;
    if (message == restart_ && restart_ != 0) {
      if (!add()) {
        show();
        channel_->InvokeMethod("stopped", nullptr);
      }
    } else if (message == WM_CLOSE) {
      ShowWindow(icon_.hWnd, SW_HIDE);
      return true;
    } else if (message == callback) {
      if (param == WM_LBUTTONUP || param == NIN_BALLOONUSERCLICK) {
        show();
      } else if (param == WM_RBUTTONUP) {
        POINT pt{};
        GetCursorPos(&pt);
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"Open");
        AppendMenuW(menu, MF_STRING, 2, L"Quit");
        SetForegroundWindow(icon_.hWnd);
        int command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                    pt.x, pt.y, 0, icon_.hWnd, nullptr);
        DestroyMenu(menu);
        if (command == 1) show();
        if (command == 2) {
          remove();
          PostMessageW(icon_.hWnd, WM_CLOSE, 0, 0);
        }
      }
      return true;
    }
    return false;
  }
};
