// Compiles the platform-independent core (../../native/core) into the macOS
// pod. CocoaPods only picks up sources below the podspec directory, so the
// shared sources are pulled in through this unity file.
#include "../../native/core/bcef_json.cc"
#include "../../native/core/bcef_browser.cc"
#include "../../native/core/bcef_engine.cc"
