#include "bcef_json.h"

#include <cmath>
#include <cstdio>

namespace bcef {

std::string JsonQuote(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 2);
  out.push_back('"');
  for (unsigned char c : s) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\b':
        out += "\\b";
        break;
      case '\f':
        out += "\\f";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
    }
  }
  out.push_back('"');
  return out;
}

void Json::Key(const char* key) {
  if (!body_.empty()) body_.push_back(',');
  body_ += JsonQuote(key);
  body_.push_back(':');
}

Json& Json::Str(const char* key, const std::string& value) {
  Key(key);
  body_ += JsonQuote(value);
  return *this;
}

Json& Json::Int(const char* key, int64_t value) {
  Key(key);
  body_ += std::to_string(value);
  return *this;
}

Json& Json::Num(const char* key, double value) {
  Key(key);
  if (!std::isfinite(value)) {
    body_ += "null";
  } else {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%.17g", value);
    body_ += buf;
  }
  return *this;
}

Json& Json::Bool(const char* key, bool value) {
  Key(key);
  body_ += value ? "true" : "false";
  return *this;
}

Json& Json::Null(const char* key) {
  Key(key);
  body_ += "null";
  return *this;
}

Json& Json::Raw(const char* key, const std::string& raw_json) {
  Key(key);
  body_ += raw_json.empty() ? "null" : raw_json;
  return *this;
}

Json& Json::StrList(const char* key, const std::vector<std::string>& values) {
  Key(key);
  body_.push_back('[');
  for (size_t i = 0; i < values.size(); ++i) {
    if (i) body_.push_back(',');
    body_ += JsonQuote(values[i]);
  }
  body_.push_back(']');
  return *this;
}

std::string Json::Build() const { return "{" + body_ + "}"; }

CefRefPtr<CefDictionaryValue> ParseObject(const std::string& json) {
  if (!json.empty()) {
    CefRefPtr<CefValue> value = CefParseJSON(json, JSON_PARSER_RFC);
    if (value && value->GetType() == VTYPE_DICTIONARY) {
      return value->GetDictionary();
    }
  }
  return CefDictionaryValue::Create();
}

bool Has(CefRefPtr<CefDictionaryValue> d, const char* key) {
  return d && d->HasKey(key) && d->GetType(key) != VTYPE_NULL;
}

std::string GetString(CefRefPtr<CefDictionaryValue> d, const char* key,
                      const std::string& fallback) {
  if (!Has(d, key) || d->GetType(key) != VTYPE_STRING) return fallback;
  return d->GetString(key).ToString();
}

int64_t GetInt(CefRefPtr<CefDictionaryValue> d, const char* key,
               int64_t fallback) {
  if (!Has(d, key)) return fallback;
  switch (d->GetType(key)) {
    case VTYPE_INT:
      return d->GetInt(key);
    case VTYPE_DOUBLE:
      return static_cast<int64_t>(d->GetDouble(key));
    case VTYPE_BOOL:
      return d->GetBool(key) ? 1 : 0;
    default:
      return fallback;
  }
}

double GetDouble(CefRefPtr<CefDictionaryValue> d, const char* key,
                 double fallback) {
  if (!Has(d, key)) return fallback;
  switch (d->GetType(key)) {
    case VTYPE_INT:
      return d->GetInt(key);
    case VTYPE_DOUBLE:
      return d->GetDouble(key);
    default:
      return fallback;
  }
}

bool GetBool(CefRefPtr<CefDictionaryValue> d, const char* key, bool fallback) {
  if (!Has(d, key)) return fallback;
  switch (d->GetType(key)) {
    case VTYPE_BOOL:
      return d->GetBool(key);
    case VTYPE_INT:
      return d->GetInt(key) != 0;
    default:
      return fallback;
  }
}

CefRefPtr<CefDictionaryValue> GetDict(CefRefPtr<CefDictionaryValue> d,
                                      const char* key) {
  if (!Has(d, key) || d->GetType(key) != VTYPE_DICTIONARY) return nullptr;
  return d->GetDictionary(key);
}

std::vector<std::string> GetStringList(CefRefPtr<CefDictionaryValue> d,
                                       const char* key) {
  std::vector<std::string> out;
  if (!Has(d, key) || d->GetType(key) != VTYPE_LIST) return out;
  CefRefPtr<CefListValue> list = d->GetList(key);
  for (size_t i = 0; i < list->GetSize(); ++i) {
    if (list->GetType(i) == VTYPE_STRING) {
      out.push_back(list->GetString(i).ToString());
    }
  }
  return out;
}

}  // namespace bcef
