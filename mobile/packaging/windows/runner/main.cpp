#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"
#include "win32_window.h"

namespace {

class ScopedHandle {
 public:
  explicit ScopedHandle(HANDLE handle) : handle_(handle) {}
  ~ScopedHandle() {
    if (handle_ != nullptr && handle_ != INVALID_HANDLE_VALUE) {
      ::CloseHandle(handle_);
    }
  }
  ScopedHandle(const ScopedHandle&) = delete;
  ScopedHandle& operator=(const ScopedHandle&) = delete;

 private:
  HANDLE handle_;
};

struct FindExistingWindowContext {
  DWORD current_pid = 0;
  HWND found_hwnd = nullptr;
  DWORD found_pid = 0;
};

BOOL CALLBACK EnumExistingInstanceProc(HWND hwnd, LPARAM lparam) {
  auto* ctx = reinterpret_cast<FindExistingWindowContext*>(lparam);
  if (::GetPropW(hwnd, kSingleInstanceWindowProp) == nullptr) {
    return TRUE;
  }
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid != 0 && pid != ctx->current_pid) {
    ctx->found_hwnd = hwnd;
    ctx->found_pid = pid;
    return FALSE;
  }
  return TRUE;
}

bool FindExistingInstanceWindow(HWND* out_hwnd, DWORD* out_pid) {
  FindExistingWindowContext ctx{};
  ctx.current_pid = ::GetCurrentProcessId();
  ::EnumWindows(EnumExistingInstanceProc, reinterpret_cast<LPARAM>(&ctx));
  if (ctx.found_hwnd != nullptr) {
    if (out_hwnd != nullptr) {
      *out_hwnd = ctx.found_hwnd;
    }
    if (out_pid != nullptr) {
      *out_pid = ctx.found_pid;
    }
    return true;
  }
  return false;
}

void ActivateExistingInstance() {
  HWND existing_hwnd = nullptr;
  DWORD target_pid = 0;
  // Retry briefly in case the first instance is still creating its window.
  for (int attempt = 0; attempt < 20; ++attempt) {
    if (FindExistingInstanceWindow(&existing_hwnd, &target_pid)) {
      break;
    }
    ::Sleep(50);
  }
  if (existing_hwnd == nullptr) {
    return;
  }

  if (target_pid != 0) {
    ::AllowSetForegroundWindow(target_pid);
  }

  const UINT activate_msg = GetSingleInstanceActivateMessage();
  DWORD_PTR send_result = 0;
  const LRESULT ok =
      activate_msg != 0
          ? ::SendMessageTimeoutW(existing_hwnd, activate_msg, 0, 0,
                                  SMTO_ABORTIFHUNG | SMTO_NORMAL, 2000,
                                  &send_result)
          : 0;
  if (ok == 0) {
    if (!::IsWindowVisible(existing_hwnd)) {
      ::ShowWindow(existing_hwnd, SW_SHOW);
    }
    if (::IsIconic(existing_hwnd)) {
      ::ShowWindow(existing_hwnd, SW_RESTORE);
    }
    ::SetForegroundWindow(existing_hwnd);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, FALSE, kSingleInstanceMutexName);
  const DWORD mutex_error = ::GetLastError();
  ScopedHandle mutex_guard(instance_mutex);
  if ((instance_mutex != nullptr && mutex_error == ERROR_ALREADY_EXISTS) ||
      (instance_mutex == nullptr && mutex_error == ERROR_ACCESS_DENIED)) {
    ActivateExistingInstance();
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"jmlis", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
