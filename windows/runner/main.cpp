#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cwchar>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr ULONG_PTR kExternalOpenCopyDataId = 0x54414348;  // "TACH"

std::vector<std::string> ResolveStartupCommandLineArguments() {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return GetCommandLineArguments();
  }

  std::vector<std::string> resolved;
  for (int i = 1; i < argc; ++i) {
    const wchar_t* arg = argv[i];
    if (arg == nullptr || arg[0] == L'\0') {
      continue;
    }
    if (arg[0] == L'-' ||
        ::_wcsnicmp(arg, L"http://", 7) == 0 ||
        ::_wcsnicmp(arg, L"https://", 8) == 0 ||
        ::_wcsnicmp(arg, L"file://", 7) == 0) {
      std::string utf8 = Utf8FromUtf16(arg);
      if (!utf8.empty()) {
        resolved.push_back(std::move(utf8));
      }
      continue;
    }

    DWORD needed = ::GetFullPathNameW(arg, 0, nullptr, nullptr);
    if (needed > 0) {
      std::wstring full_path(needed, L'\0');
      DWORD written =
          ::GetFullPathNameW(arg, needed, full_path.data(), nullptr);
      if (written > 0 && written < needed) {
        full_path.resize(written);
        std::string utf8 = Utf8FromUtf16(full_path.c_str());
        if (!utf8.empty()) {
          resolved.push_back(std::move(utf8));
          continue;
        }
      }
    }

    std::string fallback = Utf8FromUtf16(arg);
    if (!fallback.empty()) {
      resolved.push_back(std::move(fallback));
    }
  }

  ::LocalFree(argv);
  return resolved;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Optimize default process heap allocation behavior
  HANDLE process_heap = ::GetProcessHeap();
  if (process_heap != NULL) {
    ::HeapSetInformation(process_heap, HeapEnableTerminationOnCorruption, nullptr, 0);
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments =
      ResolveStartupCommandLineArguments();

  HANDLE instance_mutex = ::CreateMutexW(
      nullptr, FALSE, L"Local\\dev.chomusuke.tachyon.single_instance");
  if (instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing =
        ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"tachyon");
    if (existing != nullptr) {
      std::string payload;
      for (const auto& arg : command_line_arguments) {
        if (arg.empty() || arg[0] == '-') {
          continue;
        }
        if (!payload.empty()) {
          payload.push_back('\n');
        }
        payload.append(arg);
      }
      COPYDATASTRUCT cds{};
      cds.dwData = kExternalOpenCopyDataId;
      cds.cbData = static_cast<DWORD>(payload.size());
      cds.lpData =
          payload.empty() ? nullptr : const_cast<char*>(payload.data());
      ::SendMessageW(existing, WM_COPYDATA, 0,
                     reinterpret_cast<LPARAM>(&cds));
      ::CloseHandle(instance_mutex);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"tachyon", origin, size)) {
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
