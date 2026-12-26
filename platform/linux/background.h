// SPDX-License-Identifier: Apache-2.0
#pragma once
#include <libayatana-appindicator/app-indicator.h>
#include <libnotify/notify.h>
#include <map>
#include <string>

// Owned by the channel for the lifetime of this single-window application.
class BackgroundReceiver {
  GtkWindow* window;
  AppIndicator* icon;
  GtkWidget* menu;
  bool enabled = false;
  std::map<std::string, NotifyNotification*> notifications;

  static void show(gpointer data) {
    auto* self = static_cast<BackgroundReceiver*>(data);
    gtk_widget_show(GTK_WIDGET(self->window));
    gtk_window_present(self->window);
  }

  static void quit(gpointer data) {
    auto* self = static_cast<BackgroundReceiver*>(data);
    self->disable();
    gtk_window_close(self->window);
  }

  static gboolean closing(GtkWidget* widget, GdkEvent*, gpointer data) {
    auto* self = static_cast<BackgroundReceiver*>(data);
    if (!self->enabled) return FALSE;
    // Without a tray host, keep the taskbar entry available for restoring.
    gboolean connected = FALSE;
    g_object_get(self->icon, "connected", &connected, nullptr);
    if (connected) gtk_widget_hide(widget);
    else gtk_window_iconify(self->window);
    return TRUE;
  }

  void dismiss(const std::string& key) {
    auto item = notifications.find(key);
    if (item == notifications.end()) return;
    notify_notification_close(item->second, nullptr);
    g_object_unref(item->second);
    notifications.erase(item);
  }

  void disable() {
    enabled = false;
    app_indicator_set_status(icon, APP_INDICATOR_STATUS_PASSIVE);
    while (!notifications.empty()) dismiss(notifications.begin()->first);
  }

  static void handle(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* self = static_cast<BackgroundReceiver*>(data);
    const std::string method = fl_method_call_get_name(call);
    if (method == "enable" || method == "disable") {
      if (method == "enable") {
        self->enabled = notify_init(gtk_window_get_title(self->window));
        if (self->enabled) app_indicator_set_status(self->icon, APP_INDICATOR_STATUS_ACTIVE);
      } else self->disable();
      g_autoptr(FlValue) ok = fl_value_new_bool(method == "disable" || self->enabled);
      fl_method_call_respond_success(call, ok, nullptr);
      return;
    }
    if (self->enabled) {
      auto field = [call](const char* key) {
        return fl_value_get_string(fl_value_lookup_string(fl_method_call_get_args(call), key));
      };
      const std::string key = method == "result" ? "result" : field("job");
      self->dismiss(key);
      if (method == "result" || method == "offer") {
        g_autofree gchar* body = g_markup_escape_text(field("body"), -1);
        auto* item = notify_notification_new(field("title"), body, "folder-download");
        notify_notification_add_action(item, "default", "Open",
            [](NotifyNotification*, char*, gpointer receiver) { show(receiver); }, self, nullptr);
        notify_notification_set_timeout(item, method == "offer" ? 120000 : 8000);
        if (!notify_notification_show(item, nullptr)) {
          g_object_unref(item);
          fl_method_call_respond_error(call, "notification", "No notification daemon", nullptr, nullptr);
          return;
        }
        self->notifications[key] = item;
      }
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  }

 public:
  BackgroundReceiver(GtkWindow* host, FlView* view) : window(host) {
    icon = app_indicator_new(APPLICATION_ID, "folder-download", APP_INDICATOR_CATEGORY_APPLICATION_STATUS);
    app_indicator_set_title(icon, gtk_window_get_title(window));
    menu = gtk_menu_new();
    g_object_ref_sink(menu);
    for (const auto* label : {"Open", "Quit"}) {
      GtkWidget* item = gtk_menu_item_new_with_label(label);
      g_signal_connect_swapped(item, "activate", label[0] == 'O' ? G_CALLBACK(show) : G_CALLBACK(quit), this);
      gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
    }
    gtk_widget_show_all(menu);
    app_indicator_set_menu(icon, GTK_MENU(menu));
    g_signal_connect(window, "delete-event", G_CALLBACK(closing), this);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
        fl_engine_get_binary_messenger(fl_view_get_engine(view)),
        "org.fossdrop/background", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel, handle, this,
        [](gpointer data) { delete static_cast<BackgroundReceiver*>(data); });
  }

  ~BackgroundReceiver() {
    disable();
    g_object_unref(icon);
    g_object_unref(menu);
  }
};
