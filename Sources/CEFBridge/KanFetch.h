// Kan fetches for a plugin: kan://<plugin>/_kan/fetch?url=<address> answers,
// under the plugin's own origin, with what the address gives, so a plugin
// reads any http(s) resource (a PDF, an API's JSON) without the site
// allowing it by CORS. The request goes out from the browser process as the
// person's (their cookies), method, body and headers as the page sent them,
// Range too: a large PDF's reader asks for the parts it needs. Chromium
// then skips to the range's start in what comes back (Skip): nothing to
// skip when the site answered with that part (206), the bytes before it
// when the site sent the whole (200).
#pragma once

#include <algorithm>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>

#include "include/cef_parser.h"
#include "include/cef_request.h"
#include "include/cef_resource_handler.h"
#include "include/cef_response.h"
#include "include/cef_task.h"
#include "include/cef_urlrequest.h"

namespace kan {

inline constexpr char kFetchPath[] = "/_kan/fetch";

// A function to run on a CEF thread (base::Bind needs a debug wrapper build).
class Task : public CefTask {
 public:
  explicit Task(std::function<void()> run) : run_(std::move(run)) {}
  void Execute() override { run_(); }

 private:
  std::function<void()> run_;
  IMPLEMENT_REFCOUNTING(Task);
};

inline std::string Lower(const CefString& s) {
  std::string out = s.ToString();
  std::transform(out.begin(), out.end(), out.begin(), [](unsigned char c) { return std::tolower(c); });
  return out;
}

// The handler is the request's client too: Chromium calls it on the IO side
// (Open, Skip, Read, Cancel), the request on the UI thread; mu_ guards what
// they share. Continuations are called outside the lock.
class FetchHandler : public CefResourceHandler, public CefURLRequestClient {
 public:
  explicit FetchHandler(std::string url) : url_(std::move(url)) {}

  bool Open(CefRefPtr<CefRequest> request, bool& handle_request, CefRefPtr<CefCallback> callback) override {
    CefURLParts parts;
    std::string scheme = CefParseURL(url_, parts) ? Lower(CefString(&parts.scheme)) : "";
    if (scheme != "http" && scheme != "https") {
      Fail(400, "kan: fetch takes an http(s) url, as ?url=<encodeURIComponent(address)>: \"" + url_ + "\"");
      handle_request = true;
      return true;
    }
    CefRequest::HeaderMap headers;
    request->GetHeaderMap(headers);
    bool part = std::any_of(headers.begin(), headers.end(), [](const auto& h) { return Lower(h.first) == "range"; });
    std::erase_if(headers, [](const auto& h) {
      std::string name = Lower(h.first);
      return name == "origin" || name == "referer" || name == "cookie" || name == "host" ||
             name == "content-length";
    });
    CefRefPtr<CefRequest> upstream = CefRequest::Create();
    upstream->Set(url_, request->GetMethod(), request->GetPostData(), headers);
    // Parts keep out of the cache: it lets one request per address in at a
    // time, so a part would wait behind the whole file fetched alongside it.
    upstream->SetFlags(UR_FLAG_ALLOW_STORED_CREDENTIALS | (part ? UR_FLAG_DISABLE_CACHE : 0));
    {
      std::lock_guard<std::mutex> lock(mu_);
      open_ = callback;
    }
    CefRefPtr<FetchHandler> self(this);
    CefPostTask(TID_UI, new Task([self, upstream] { self->Start(upstream); }));
    handle_request = false;
    return true;
  }

  void GetResponseHeaders(CefRefPtr<CefResponse> response, int64_t& response_length, CefString&) override {
    std::lock_guard<std::mutex> lock(mu_);
    if (status_) {
      response->SetStatus(status_);
      response->SetStatusText(status_ == 400 ? "Bad Request" : "Bad Gateway");
      response->SetMimeType("text/plain");
      response_length = static_cast<int64_t>(buffer_.size());
      return;
    }
    response->SetStatus(upstream_->GetStatus());
    response->SetStatusText(upstream_->GetStatusText());
    response->SetMimeType(upstream_->GetMimeType());
    response->SetCharset(upstream_->GetCharset());
    CefResponse::HeaderMap headers;
    upstream_->GetHeaderMap(headers);
    // The body comes decoded; its cookies are already kept by the browser.
    bool encoded = std::any_of(headers.begin(), headers.end(), [](const auto& h) {
      return Lower(h.first) == "content-encoding";
    });
    response_length = -1;
    std::erase_if(headers, [&](const auto& h) {
      std::string name = Lower(h.first);
      if (name == "content-length" && !encoded) response_length = std::atoll(h.second.ToString().c_str());
      return name == "set-cookie" || name == "set-cookie2" || name == "content-encoding" ||
             (name == "content-length" && encoded);
    });
    response->SetHeaderMap(headers);
  }

  bool Skip(int64_t bytes_to_skip, int64_t& bytes_skipped, CefRefPtr<CefResourceSkipCallback> callback) override {
    std::lock_guard<std::mutex> lock(mu_);
    // Kan's own answer (400, 502) is short text, read whole whatever range was asked.
    if (bytes_to_skip == 0 || status_ || (upstream_ && upstream_->GetStatus() == 206)) {
      bytes_skipped = bytes_to_skip;
      return true;
    }
    if (Available() > 0) {
      bytes_skipped = Take(nullptr, bytes_to_skip);
      return true;
    }
    if (done_) {
      bytes_skipped = -2;
      return false;
    }
    skip_ = {bytes_to_skip, callback};
    bytes_skipped = 0;
    return true;
  }

  bool Read(void* data_out, int bytes_to_read, int& bytes_read, CefRefPtr<CefResourceReadCallback> callback) override {
    std::lock_guard<std::mutex> lock(mu_);
    if (Available() > 0) {
      bytes_read = static_cast<int>(Take(static_cast<char*>(data_out), bytes_to_read));
      return true;
    }
    bytes_read = done_ ? (failed_ ? -2 : 0) : 0;
    if (done_) return false;
    read_ = {static_cast<char*>(data_out), bytes_to_read, callback};
    return true;
  }

  void Cancel() override {
    CefRefPtr<CefURLRequest> request;
    {
      std::lock_guard<std::mutex> lock(mu_);
      canceled_ = true;
      request.swap(request_);
      read_ = {};
      skip_ = {};
      open_ = nullptr;
    }
    if (request) CefPostTask(TID_UI, new Task([request] { request->Cancel(); }));
  }

  void OnDownloadProgress(CefRefPtr<CefURLRequest> request, int64_t, int64_t) override { Arrived(request, nullptr, 0); }
  void OnDownloadData(CefRefPtr<CefURLRequest> request, const void* data, size_t length) override {
    Arrived(request, static_cast<const char*>(data), length);
  }
  void OnUploadProgress(CefRefPtr<CefURLRequest>, int64_t, int64_t) override {}
  bool GetAuthCredentials(bool, const CefString&, int, const CefString&, const CefString&,
                          CefRefPtr<CefAuthCallback>) override {
    return false;
  }

  void OnRequestComplete(CefRefPtr<CefURLRequest> request) override {
    bool ok = request->GetRequestStatus() == UR_SUCCESS;
    {
      std::lock_guard<std::mutex> lock(mu_);
      request_ = nullptr;
      if (!upstream_ && open_ && !ok) {
        Fail(502, "kan: cannot fetch " + url_ + " (net error " + std::to_string(request->GetRequestError()) + ")");
      }
      done_ = true;
      failed_ = failed_ || (!ok && !status_);
    }
    Arrived(request, nullptr, 0);
  }

 private:
  struct PendingRead {
    char* out = nullptr;
    int size = 0;
    CefRefPtr<CefResourceReadCallback> callback;
  };
  struct PendingSkip {
    int64_t size = 0;
    CefRefPtr<CefResourceSkipCallback> callback;
  };

  // Cancel and Continue are called outside the lock: a canceled request may complete at once, on this thread.
  void Start(CefRefPtr<CefRequest> upstream) {
    CefRefPtr<CefURLRequest> request = CefURLRequest::Create(upstream, this, nullptr);
    CefRefPtr<CefCallback> open;
    bool cancel = false;
    {
      std::lock_guard<std::mutex> lock(mu_);
      if (canceled_) {
        cancel = true;
      } else if (!request) {
        Fail(502, "kan: cannot fetch " + url_);
        open.swap(open_);
      } else if (!done_) {
        request_ = request;
      }
    }
    if (cancel && request) request->Cancel();
    if (open) open->Continue();
  }

  void Fail(int status, const std::string& text) {
    status_ = status;
    buffer_ = text;
    taken_ = 0;
    done_ = true;
  }

  int64_t Available() const { return static_cast<int64_t>(buffer_.size() - taken_); }

  // Up to `size` bytes from the front of what has come (copied into `out`, or dropped).
  int64_t Take(char* out, int64_t size) {
    int64_t n = std::min(size, Available());
    if (out) std::memcpy(out, buffer_.data() + taken_, static_cast<size_t>(n));
    taken_ += static_cast<size_t>(n);
    if (taken_ > (1 << 20) && taken_ * 2 > buffer_.size()) {
      buffer_.erase(0, taken_);
      taken_ = 0;
    }
    return n;
  }

  // The response's headers, some body or its end came: answer whoever waits.
  void Arrived(CefRefPtr<CefURLRequest> request, const char* data, size_t length) {
    CefRefPtr<CefCallback> open;
    CefRefPtr<CefResourceReadCallback> read;
    CefRefPtr<CefResourceSkipCallback> skip;
    int64_t got = 0;
    {
      std::lock_guard<std::mutex> lock(mu_);
      if (canceled_) return;
      if (open_ && !status_) {
        CefRefPtr<CefResponse> response = request->GetResponse();
        if (response && response->GetStatus() > 0) upstream_ = response;
      }
      if (open_ && (upstream_ || status_)) open.swap(open_);
      if (data && !status_) buffer_.append(data, length);
      bool ready = Available() > 0 || done_;
      if (read_.callback && ready) {
        got = Available() > 0 ? Take(read_.out, read_.size) : (failed_ ? -2 : 0);
        read.swap(read_.callback);
        read_ = {};
      } else if (skip_.callback && ready) {
        got = Available() > 0 ? Take(nullptr, skip_.size) : -2;
        skip.swap(skip_.callback);
        skip_ = {};
      }
    }
    if (open) open->Continue();
    if (read) read->Continue(static_cast<int>(got));
    if (skip) skip->Continue(got);
  }

  const std::string url_;
  std::mutex mu_;
  CefRefPtr<CefCallback> open_;
  CefRefPtr<CefURLRequest> request_;
  CefRefPtr<CefResponse> upstream_;
  std::string buffer_;
  size_t taken_ = 0;
  int status_ = 0;  // set when Kan answers itself (400, 502) instead of the address
  bool done_ = false, failed_ = false, canceled_ = false;
  PendingRead read_;
  PendingSkip skip_;

  IMPLEMENT_REFCOUNTING(FetchHandler);
};

}  // namespace kan
