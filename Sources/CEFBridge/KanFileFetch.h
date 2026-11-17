// Kan reads a file on this Mac for a plugin: kan://<plugin>/_kan/fetch?url=
// file:///… answers with the file, whole, or with Range only the part asked
// for (206), so a large PDF's reader reads just the pages it shows. Addresses
// on the web are fetched by FetchHandler (KanFetch.h).
#pragma once

#include <algorithm>
#include <charconv>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

#include "include/cef_parser.h"
#include "include/cef_resource_handler.h"
#include "include/cef_response.h"

namespace kan {

// "bytes=a-b" or "bytes=a-": the part [first, last] of a file of `size` bytes; false for anything else.
inline bool ParseRange(std::string_view header, int64_t size, int64_t& first, int64_t& last) {
  constexpr std::string_view prefix = "bytes=";
  if (!header.starts_with(prefix)) return false;
  header.remove_prefix(prefix.size());
  size_t dash = header.find('-');
  if (dash == std::string_view::npos) return false;
  auto number = [](std::string_view digits, int64_t& out) {
    const char* end = digits.data() + digits.size();
    auto [at, error] = std::from_chars(digits.data(), end, out);
    return !digits.empty() && error == std::errc() && at == end;
  };
  std::string_view tail = header.substr(dash + 1);
  if (!number(header.substr(0, dash), first)) return false;
  if (tail.empty()) {
    last = size - 1;
  } else if (!number(tail, last)) {
    return false;
  }
  last = std::min(last, size - 1);
  return first >= 0 && first <= last;
}

// Chromium calls Open, Skip and Read one after another on its IO side; a local file is read there as asked.
class FileFetchHandler : public CefResourceHandler {
 public:
  explicit FileFetchHandler(std::string url) : url_(std::move(url)) {}

  bool Open(CefRefPtr<CefRequest> request, bool& handle_request, CefRefPtr<CefCallback>) override {
    handle_request = true;
    CefURLParts parts;
    if (!CefParseURL(url_, parts)) return Fail(400, "kan: bad file url \"" + url_ + "\"");
    std::string host = CefString(&parts.host);
    if (!host.empty() && host != "localhost") return Fail(400, "kan: fetch reads only this Mac's files: \"" + url_ + "\"");
    auto rule = static_cast<cef_uri_unescape_rule_t>(UU_SPACES | UU_URL_SPECIAL_CHARS_EXCEPT_PATH_SEPARATORS);
    std::filesystem::path path = CefURIDecode(CefString(&parts.path), true, rule).ToString();
    std::error_code error;
    if (!std::filesystem::is_regular_file(path, error)) return Fail(404, "kan: no such file " + url_);
    size_ = static_cast<int64_t>(std::filesystem::file_size(path, error));
    file_.open(path, std::ios::binary);
    if (error || !file_) return Fail(404, "kan: cannot read " + url_);
    std::string extension = path.extension().string();
    mime_ = CefGetMimeType(extension.empty() ? "" : extension.substr(1)).ToString();
    if (mime_.empty()) mime_ = "application/octet-stream";

    std::string range = request->GetHeaderByName("Range");
    if (range.empty()) {
      status_ = 200;
      remaining_ = size_;
      return true;
    }
    if (!ParseRange(range, size_, first_, last_)) {
      return Fail(416, "kan: cannot give " + range + " of " + url_ + " (" + std::to_string(size_) + " bytes)");
    }
    file_.seekg(first_);
    status_ = 206;
    remaining_ = last_ - first_ + 1;
    return true;
  }

  void GetResponseHeaders(CefRefPtr<CefResponse> response, int64_t& response_length, CefString&) override {
    response->SetStatus(status_);
    response->SetStatusText(StatusText());
    response->SetMimeType(Failed() ? "text/plain" : mime_);
    CefResponse::HeaderMap headers;
    if (!Failed()) headers.emplace("Accept-Ranges", "bytes");
    if (status_ == 206) {
      headers.emplace("Content-Range", "bytes " + std::to_string(first_) + "-" + std::to_string(last_) + "/" +
                                           std::to_string(size_));
    }
    if (status_ == 416) headers.emplace("Content-Range", "bytes */" + std::to_string(size_));
    response->SetHeaderMap(headers);
    response_length = remaining_;
  }

  // As FetchHandler: Chromium then skips to the range's start, where a part (206) already begins.
  bool Skip(int64_t bytes_to_skip, int64_t& bytes_skipped, CefRefPtr<CefResourceSkipCallback>) override {
    if (status_ == 206 || Failed()) {
      bytes_skipped = bytes_to_skip;
      return true;
    }
    bytes_skipped = std::min(bytes_to_skip, remaining_);
    file_.seekg(bytes_skipped, std::ios::cur);
    remaining_ -= bytes_skipped;
    return true;
  }

  bool Read(void* data_out, int bytes_to_read, int& bytes_read, CefRefPtr<CefResourceReadCallback>) override {
    int64_t n = std::min<int64_t>(bytes_to_read, remaining_);
    bytes_read = 0;
    if (n <= 0) return false;
    if (Failed()) {
      std::memcpy(data_out, text_.data() + text_.size() - remaining_, static_cast<size_t>(n));
    } else {
      file_.read(static_cast<char*>(data_out), n);
      n = file_.gcount();
      if (n <= 0) {
        bytes_read = -2;  // ERR_FAILED: the file ended or broke before its size
        return false;
      }
    }
    remaining_ -= n;
    bytes_read = static_cast<int>(n);
    return true;
  }

  void Cancel() override {}

 private:
  bool Fail(int status, std::string text) {
    status_ = status;
    text_ = std::move(text);
    remaining_ = static_cast<int64_t>(text_.size());
    return true;
  }

  bool Failed() const { return status_ != 200 && status_ != 206; }

  const char* StatusText() const {
    if (status_ == 200) return "OK";
    if (status_ == 206) return "Partial Content";
    if (status_ == 404) return "Not Found";
    if (status_ == 416) return "Range Not Satisfiable";
    return "Bad Request";
  }

  const std::string url_;
  std::ifstream file_;
  std::string mime_, text_;
  int status_ = 0;
  int64_t size_ = 0, first_ = 0, last_ = 0, remaining_ = 0;

  IMPLEMENT_REFCOUNTING(FileFetchHandler);
};

}  // namespace kan
