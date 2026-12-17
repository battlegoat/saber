#ifndef RUNNER_OCR_CHANNEL_H_
#define RUNNER_OCR_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <functional>
#include <memory>

// Posted to the Flutter window to run a callback on the UI thread.
constexpr UINT kOcrCallbackMessage = WM_APP + 0x4F;

// The "saber/ocr" method channel: OCR work runs on a worker thread and
// the reply is posted back to the UI thread through the window.
class OcrChannel {
 public:
  OcrChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~OcrChannel();

  // Runs a callback posted with kOcrCallbackMessage.
  static void RunPosted(LPARAM lparam);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Runs |work| on a new thread; it returns a function to run on the UI
  // thread with its result.
  void RunInBackground(std::function<std::function<void()>()> work);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_;
};

#endif  // RUNNER_OCR_CHANNEL_H_
