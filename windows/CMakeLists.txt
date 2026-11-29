# better_chromium_cef — Windows build.
#
# 1. Downloads the pinned CEF "minimal" distribution (native/cef_version.env),
#    verifies its SHA-1 and extracts it into a per-user cache.
# 2. Builds libcef_dll_wrapper with the /MD runtime used by Flutter plugins.
# 3. Builds the plugin DLL and better_chromium_cef_helper.exe (CEF
#    sub-processes), and bundles libcef.dll + resources next to the app.
#
# file(ARCHIVE_EXTRACT) needs CMake 3.18; Visual Studio 2022 ships 3.2x.
cmake_minimum_required(VERSION 3.18)

set(PROJECT_NAME "better_chromium_cef")
project(${PROJECT_NAME} LANGUAGES C CXX)

set(PLUGIN_NAME "better_chromium_cef_plugin")
set(HELPER_NAME "better_chromium_cef_helper")
get_filename_component(BCEF_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)

# --- Pinned CEF version -------------------------------------------------------
file(STRINGS "${BCEF_ROOT}/native/cef_version.env" _bcef_lines REGEX "^CEF_")
foreach(_line IN LISTS _bcef_lines)
  if(_line MATCHES "^([A-Za-z0-9_]+)=(.*)$")
    set(${CMAKE_MATCH_1} "${CMAKE_MATCH_2}")
  endif()
endforeach()

# Optional per-app override (e.g. a CEF build with proprietary codecs, see
# tool/cef_codecs): windows/better_chromium_cef.env in the app, or the file
# named by BETTER_CHROMIUM_CEF_CONFIG.
if(DEFINED ENV{BETTER_CHROMIUM_CEF_CONFIG})
  set(_bcef_app_config "$ENV{BETTER_CHROMIUM_CEF_CONFIG}")
else()
  set(_bcef_app_config "${CMAKE_SOURCE_DIR}/better_chromium_cef.env")
endif()
if(EXISTS "${_bcef_app_config}")
  message(STATUS "[better_chromium_cef] Using CEF configuration from ${_bcef_app_config}")
  file(STRINGS "${_bcef_app_config}" _bcef_app_lines REGEX "^CEF_")
  foreach(_line IN LISTS _bcef_app_lines)
    if(_line MATCHES "^([A-Za-z0-9_]+)=(.*)$")
      set(${CMAKE_MATCH_1} "${CMAKE_MATCH_2}")
    endif()
  endforeach()
endif()

if(NOT CMAKE_SIZEOF_VOID_P EQUAL 8 OR CMAKE_GENERATOR_PLATFORM MATCHES "ARM64")
  message(FATAL_ERROR "better_chromium_cef currently supports Windows x64 only.")
endif()
set(BCEF_DIST_NAME "cef_binary_${CEF_VERSION}_windows64_minimal")
if(DEFINED CEF_URL_windows64)
  if(NOT DEFINED CEF_SHA1_windows64)
    message(FATAL_ERROR "[better_chromium_cef] CEF_URL_windows64 needs CEF_SHA1_windows64")
  endif()
  set(_bcef_url "${CEF_URL_windows64}")
  string(SUBSTRING "${CEF_SHA1_windows64}" 0 10 _bcef_sha_short)
  set(BCEF_DIR_NAME "${BCEF_DIST_NAME}-custom-${_bcef_sha_short}")
else()
  string(REPLACE "+" "%2B" _bcef_url_name "${BCEF_DIST_NAME}")
  set(_bcef_url "https://cef-builds.spotifycdn.com/${_bcef_url_name}.tar.bz2")
  set(BCEF_DIR_NAME "${BCEF_DIST_NAME}")
endif()

if(DEFINED ENV{BETTER_CHROMIUM_CEF_CACHE})
  set(BCEF_CACHE "$ENV{BETTER_CHROMIUM_CEF_CACHE}")
elseif(DEFINED ENV{LOCALAPPDATA})
  set(BCEF_CACHE "$ENV{LOCALAPPDATA}/better_chromium_cef")
else()
  set(BCEF_CACHE "${CMAKE_BINARY_DIR}/better_chromium_cef")
endif()
file(TO_CMAKE_PATH "${BCEF_CACHE}" BCEF_CACHE)

if(DEFINED ENV{BETTER_CHROMIUM_CEF_DIST_x64})
  file(TO_CMAKE_PATH "$ENV{BETTER_CHROMIUM_CEF_DIST_x64}" CEF_ROOT)
else()
  set(CEF_ROOT "${BCEF_CACHE}/${BCEF_DIR_NAME}")
  if(NOT EXISTS "${CEF_ROOT}/.bcef_complete")
    set(_bcef_archive "${BCEF_CACHE}/${BCEF_DIR_NAME}.tar.bz2")
    message(STATUS "[better_chromium_cef] Downloading CEF ${CEF_VERSION} from ${_bcef_url} (once)")
    file(DOWNLOAD "${_bcef_url}" "${_bcef_archive}"
      EXPECTED_HASH SHA1=${CEF_SHA1_windows64}
      SHOW_PROGRESS
      STATUS _bcef_status)
    list(GET _bcef_status 0 _bcef_code)
    if(NOT _bcef_code EQUAL 0)
      file(REMOVE "${_bcef_archive}")
      message(FATAL_ERROR "[better_chromium_cef] CEF download failed: ${_bcef_status}")
    endif()
    message(STATUS "[better_chromium_cef] Extracting ${BCEF_DIST_NAME}")
    file(REMOVE_RECURSE "${CEF_ROOT}" "${BCEF_CACHE}/extract")
    file(ARCHIVE_EXTRACT INPUT "${_bcef_archive}" DESTINATION "${BCEF_CACHE}/extract")
    file(GLOB _bcef_top LIST_DIRECTORIES true "${BCEF_CACHE}/extract/*")
    list(GET _bcef_top 0 _bcef_top)
    if(NOT EXISTS "${_bcef_top}/include")
      message(FATAL_ERROR "[better_chromium_cef] ${_bcef_url} is not a CEF binary distribution")
    endif()
    file(RENAME "${_bcef_top}" "${CEF_ROOT}")
    file(REMOVE_RECURSE "${BCEF_CACHE}/extract")
    file(REMOVE "${_bcef_archive}")
    file(WRITE "${CEF_ROOT}/.bcef_complete" "${CEF_VERSION}")
  endif()
endif()

# --- libcef_dll_wrapper -------------------------------------------------------
# - /MD(d) to match the CRT used by Flutter plugins and runners.
# - No sandbox/bootstrap: CEF runs with no_sandbox and a separate helper exe.
#   (USE_SANDBOX=ON would also compile the wrapper against
#   CEF_API_VERSION_LAST, which must then match every TU that includes CEF.)
set(CEF_RUNTIME_LIBRARY_FLAG "/MD" CACHE STRING "CEF runtime library" FORCE)
set(USE_SANDBOX OFF CACHE BOOL "CEF sandbox" FORCE)
set(USE_ATL OFF CACHE BOOL "CEF ATL" FORCE)
list(APPEND CMAKE_MODULE_PATH "${CEF_ROOT}/cmake")
find_package(CEF REQUIRED)
add_subdirectory("${CEF_LIBCEF_DLL_WRAPPER_PATH}" libcef_dll_wrapper)

set(BCEF_CEF_LIB "${CEF_ROOT}/Release/libcef.lib")
set(BCEF_COMMON_DEFINES NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE
  WINVER=0x0A00 _WIN32_WINNT=0x0A00)

# --- Sub-process helper -------------------------------------------------------
add_executable(${HELPER_NAME} WIN32
  "${BCEF_ROOT}/native/helper/bcef_helper_main.cc"
  "helper/bcef_helper.exe.manifest"
)
target_compile_features(${HELPER_NAME} PRIVATE cxx_std_20)
target_compile_definitions(${HELPER_NAME} PRIVATE ${BCEF_COMMON_DEFINES})
target_compile_options(${HELPER_NAME} PRIVATE /utf-8 /EHsc)
set_target_properties(${HELPER_NAME} PROPERTIES
  MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
target_include_directories(${HELPER_NAME} PRIVATE "${CEF_ROOT}")
target_link_libraries(${HELPER_NAME} PRIVATE libcef_dll_wrapper "${BCEF_CEF_LIB}")

# --- Plugin -------------------------------------------------------------------
add_library(${PLUGIN_NAME} SHARED
  "include/better_chromium_cef/better_chromium_cef_plugin_c_api.h"
  "better_chromium_cef_plugin.cpp"
  "${BCEF_ROOT}/native/core/bcef_json.cc"
  "${BCEF_ROOT}/native/core/bcef_browser.cc"
  "${BCEF_ROOT}/native/core/bcef_engine.cc"
)
# apply_standard_settings() is intentionally not used: its /W4 /WX would turn
# warnings inside CEF headers into build errors.
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_20)
target_compile_options(${PLUGIN_NAME} PRIVATE /utf-8 /EHsc /W3)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL
  ${BCEF_COMMON_DEFINES} "$<$<CONFIG:Debug>:_DEBUG>")
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CEF_ROOT}"
  "${BCEF_ROOT}/native/core")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin
  libcef_dll_wrapper "${BCEF_CEF_LIB}" advapi32 shell32 credui)
add_dependencies(${PLUGIN_NAME} ${HELPER_NAME})

# --- Runtime files bundled next to the app executable --------------------------
file(GLOB BCEF_RUNTIME_BINARIES
  "${CEF_ROOT}/Release/*.dll"
  "${CEF_ROOT}/Release/*.bin"
  "${CEF_ROOT}/Release/*.json")
file(GLOB BCEF_RUNTIME_RESOURCES
  "${CEF_ROOT}/Resources/*.pak"
  "${CEF_ROOT}/Resources/*.dat")

set(better_chromium_cef_bundled_libraries
  ${BCEF_RUNTIME_BINARIES}
  ${BCEF_RUNTIME_RESOURCES}
  "$<TARGET_FILE:${HELPER_NAME}>"
  PARENT_SCOPE
)

# Locale packs live in a sub-directory next to the app .exe. Plugins are
# configured before the runner sets CMAKE_INSTALL_PREFIX (to the generator
# expression $<TARGET_FILE_DIR:...>), so a relative DESTINATION would resolve
# against the unexpanded expression. Name the runner's folder directly instead.
if(DEFINED BINARY_NAME)
  set(_bcef_locales_dest "$<TARGET_FILE_DIR:${BINARY_NAME}>")
else()
  set(_bcef_locales_dest ".")
endif()
install(DIRECTORY "${CEF_ROOT}/Resources/locales"
  DESTINATION "${_bcef_locales_dest}" COMPONENT Runtime)
