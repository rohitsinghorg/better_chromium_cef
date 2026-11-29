Pod::Spec.new do |s|
  s.name             = 'better_chromium_cef'
  s.version          = '0.3.0'
  s.summary          = 'Chromium (CEF) browser engine for Flutter desktop.'
  s.description      = <<-DESC
Chromium tabs, spaces, profiles, history, bookmarks, passwords and AI agent
support (MCP, CLI, function calling) for Flutter on macOS and Windows.
                       DESC
  s.homepage         = 'https://github.com/rohitsinghorg/better_chromium_cef'
  s.license          = { :file => '../LICENSE' }
  s.author           = 'Rohit Singh'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.{h,mm,cc}'
  s.dependency 'FlutterMacOS'
  s.platform         = :osx, '13.0'
  s.frameworks       = 'Cocoa', 'CoreVideo', 'IOSurface', 'Metal', 'Security', 'FlutterMacOS'
  s.libraries        = 'c++'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++20',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'ENABLE_USER_SCRIPT_SANDBOXING' => 'NO',
    # CEF's own headers trip -Wcomma.
    'WARNING_CFLAGS' => '$(inherited) -Wno-comma',
    # The wrapper library is always built in Release; keep the ABI identical.
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) NDEBUG=1',
    'HEADER_SEARCH_PATHS[arch=arm64]' => '$(inherited) "${PODS_TARGET_SRCROOT}/third_party/cef/arm64"',
    'HEADER_SEARCH_PATHS[arch=x86_64]' => '$(inherited) "${PODS_TARGET_SRCROOT}/third_party/cef/x86_64"',
    'OTHER_LDFLAGS[arch=arm64]' => '$(inherited) "${PODS_TARGET_SRCROOT}/third_party/cef/arm64-build/libcef_dll_wrapper.a"',
    'OTHER_LDFLAGS[arch=x86_64]' => '$(inherited) "${PODS_TARGET_SRCROOT}/third_party/cef/x86_64-build/libcef_dll_wrapper.a"',
  }

  # Downloads + verifies CEF and builds libcef_dll_wrapper before compiling.
  s.script_phase = {
    :name => 'Prepare Chromium Embedded Framework',
    :script => '"${PODS_TARGET_SRCROOT}/scripts/bcef_prepare.sh" ${ARCHS}',
    :execution_position => :before_compile,
  }
end
