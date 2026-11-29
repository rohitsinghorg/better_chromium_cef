// Entry point of the CEF sub-process helper (renderer, GPU, utility...).
//
// The main Flutter process never runs as a CEF sub-process: CefSettings points
// `browser_subprocess_path` at this executable on Windows, and on macOS the
// same binary is packaged as "<App> Helper.app", "<App> Helper (GPU).app", etc.
// so no change to the host app's own main() is required.

#include "include/cef_app.h"

#if defined(OS_MAC)
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) return 1;
  CefMainArgs main_args(argc, argv);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}

#elif defined(OS_WIN)
#include <windows.h>

int APIENTRY wWinMain(HINSTANCE instance, HINSTANCE, LPWSTR, int) {
  CefMainArgs main_args(instance);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}
#endif
