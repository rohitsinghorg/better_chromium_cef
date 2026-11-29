// Small JSON helpers shared by the macOS and Windows plugins.
//
// Every message between Dart and native code is a JSON string. Arguments are
// parsed with CEF's own JSON parser (CefParseJSON); replies and events are
// produced with the tiny writer below so raw CDP payloads can be embedded
// without a parse/serialize round trip.

#ifndef BETTER_CHROMIUM_CEF_CORE_BCEF_JSON_H_
#define BETTER_CHROMIUM_CEF_CORE_BCEF_JSON_H_

#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "include/cef_parser.h"
#include "include/cef_values.h"

namespace bcef {

// UTF-8 <-> std::filesystem::path without the C++20 char8_t friction.
inline std::filesystem::path PathFromUtf8(const std::string& s) {
  return std::filesystem::path(std::u8string(s.begin(), s.end()));
}
inline std::string PathToUtf8(const std::filesystem::path& p) {
  const std::u8string u = p.u8string();
  return std::string(u.begin(), u.end());
}

// Escapes |s| (UTF-8) as a JSON string literal, including the quotes.
std::string JsonQuote(const std::string& s);

// Incrementally builds a JSON object: Json().Str("a", "b").Int("n", 1).Build().
class Json {
 public:
  Json& Str(const char* key, const std::string& value);
  Json& Int(const char* key, int64_t value);
  Json& Num(const char* key, double value);
  Json& Bool(const char* key, bool value);
  Json& Null(const char* key);
  // |raw_json| must already be valid JSON (object, array, literal...).
  Json& Raw(const char* key, const std::string& raw_json);
  Json& StrList(const char* key, const std::vector<std::string>& values);
  std::string Build() const;

 private:
  void Key(const char* key);
  std::string body_;
};

// Parses |json| into a dictionary. Returns an empty dictionary on failure.
CefRefPtr<CefDictionaryValue> ParseObject(const std::string& json);

// Typed accessors that tolerate missing keys and int/double confusion (CEF's
// parser produces VTYPE_INT or VTYPE_DOUBLE depending on the literal).
std::string GetString(CefRefPtr<CefDictionaryValue> d, const char* key,
                      const std::string& fallback = std::string());
int64_t GetInt(CefRefPtr<CefDictionaryValue> d, const char* key,
               int64_t fallback = 0);
double GetDouble(CefRefPtr<CefDictionaryValue> d, const char* key,
                 double fallback = 0.0);
bool GetBool(CefRefPtr<CefDictionaryValue> d, const char* key,
             bool fallback = false);
bool Has(CefRefPtr<CefDictionaryValue> d, const char* key);
CefRefPtr<CefDictionaryValue> GetDict(CefRefPtr<CefDictionaryValue> d,
                                      const char* key);
std::vector<std::string> GetStringList(CefRefPtr<CefDictionaryValue> d,
                                       const char* key);

}  // namespace bcef

#endif  // BETTER_CHROMIUM_CEF_CORE_BCEF_JSON_H_
