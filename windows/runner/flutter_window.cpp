#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr wchar_t kOriginalFlutterViewWndProcProp[] =
    L"CCS_fMRIStudio_OrigFlutterViewWndProc";

bool IsWindowsAccessibilityEnabled() {
  wchar_t value[8] = {};
  const DWORD len = GetEnvironmentVariableW(
      L"CCS_ENABLE_WINDOWS_A11Y", value,
      static_cast<DWORD>(sizeof(value) / sizeof(value[0])));
  return len == 1 && value[0] == L'1';
}

// Guards against upstream Flutter Windows AccessibilityBridge null-parent
// crashes (flutter/flutter#175041) triggered when UIAutomation/file dialogs
// send WM_GETOBJECT to the Flutter view window.
LRESULT CALLBACK FlutterViewA11yGuardWndProc(HWND hwnd, UINT message,
                                             WPARAM wparam, LPARAM lparam) {
  auto orig = reinterpret_cast<WNDPROC>(
      GetPropW(hwnd, kOriginalFlutterViewWndProcProp));
  if (message == WM_GETOBJECT) {
    return 0;
  }
  if (message == WM_NCDESTROY) {
    if (orig) {
      SetWindowLongPtrW(hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(orig));
    }
    RemovePropW(hwnd, kOriginalFlutterViewWndProcProp);
  }
  if (orig) {
    return CallWindowProcW(orig, hwnd, message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void InstallA11yGuardSubclass(HWND hwnd) {
  if (!hwnd || GetPropW(hwnd, kOriginalFlutterViewWndProcProp) != nullptr) {
    return;
  }
  auto prev = SetWindowLongPtrW(
      hwnd, GWLP_WNDPROC,
      reinterpret_cast<LONG_PTR>(FlutterViewA11yGuardWndProc));
  if (prev != 0) {
    SetPropW(hwnd, kOriginalFlutterViewWndProcProp,
             reinterpret_cast<HANDLE>(prev));
  }
}

void RemoveA11yGuardSubclass(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) {
    return;
  }
  auto orig = reinterpret_cast<WNDPROC>(
      GetPropW(hwnd, kOriginalFlutterViewWndProcProp));
  if (orig) {
    SetWindowLongPtrW(hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(orig));
    RemovePropW(hwnd, kOriginalFlutterViewWndProcProp);
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  allow_windows_a11y_ = IsWindowsAccessibilityEnabled();

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  flutter_view_hwnd_ = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(flutter_view_hwnd_);
  if (!allow_windows_a11y_) {
    InstallA11yGuardSubclass(flutter_view_hwnd_);
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveA11yGuardSubclass(flutter_view_hwnd_);
  flutter_view_hwnd_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_GETOBJECT && !allow_windows_a11y_) {
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
