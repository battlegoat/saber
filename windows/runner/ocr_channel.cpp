#include "ocr_channel.h"

#include <flutter/standard_method_codec.h>

#include <string>
#include <thread>
#include <vector>

#include "ocr/winrt_ocr.h"

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

using Result = flutter::MethodResult<EncodableValue>;

const EncodableValue* GetArg(const EncodableValue* args, const char* key) {
  const auto* map = std::get_if<EncodableMap>(args);
  if (!map) return nullptr;
  auto it = map->find(EncodableValue(key));
  return it == map->end() ? nullptr : &it->second;
}

}  // namespace

OcrChannel::OcrChannel(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "saber/ocr", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, std::unique_ptr<Result> result) {
        HandleMethodCall(call, std::move(result));
      });
}

OcrChannel::~OcrChannel() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
}

void OcrChannel::RunPosted(LPARAM lparam) {
  auto* callback = reinterpret_cast<std::function<void()>*>(lparam);
  if (!callback) return;
  (*callback)();
  delete callback;
}

void OcrChannel::RunInBackground(std::function<std::function<void()>()> work) {
  HWND window = window_;
  std::thread([window, work = std::move(work)]() {
    auto reply = new std::function<void()>(work());
    if (!PostMessage(window, kOcrCallbackMessage, 0,
                     reinterpret_cast<LPARAM>(reply))) {
      delete reply;
    }
  }).detach();
}

void OcrChannel::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<Result> result) {
  std::shared_ptr<Result> shared_result(std::move(result));
  const auto& method = call.method_name();

  if (method == "availability") {
    RunInBackground([shared_result]() -> std::function<void()> {
      const auto availability = saber_ocr::CheckAvailability();
      return [shared_result, availability]() {
        shared_result->Success(EncodableValue(EncodableMap{
            {EncodableValue("ink"), EncodableValue(availability.ink)},
            {EncodableValue("image"), EncodableValue(availability.image)},
        }));
      };
    });
    return;
  }

  if (method == "recognizeInk") {
    std::vector<std::vector<double>> strokes;
    if (const auto* list =
            std::get_if<EncodableList>(GetArg(call.arguments(), "strokes"))) {
      for (const auto& stroke : *list) {
        if (const auto* points = std::get_if<std::vector<double>>(&stroke)) {
          strokes.push_back(*points);
        }
      }
    }
    RunInBackground(
        [shared_result, strokes = std::move(strokes)]() -> std::function<void()> {
          std::string error;
          auto text = saber_ocr::RecognizeInk(strokes, &error);
          return [shared_result, text = std::move(text),
                  error = std::move(error)]() {
            if (!error.empty()) {
              shared_result->Error("ink_failed", error);
            } else {
              shared_result->Success(EncodableValue(text));
            }
          };
        });
    return;
  }

  if (method == "recognizeImage") {
    const auto* png =
        std::get_if<std::vector<uint8_t>>(GetArg(call.arguments(), "png"));
    if (!png) {
      shared_result->Error("bad_args", "Expected png bytes");
      return;
    }
    RunInBackground(
        [shared_result, png = *png]() -> std::function<void()> {
          std::string error;
          auto lines = saber_ocr::RecognizeImage(png, &error);
          return [shared_result, lines = std::move(lines),
                  error = std::move(error)]() {
            if (!error.empty()) {
              shared_result->Error("image_failed", error);
              return;
            }
            EncodableList list;
            for (const auto& line : lines) {
              list.push_back(EncodableValue(EncodableMap{
                  {EncodableValue("text"), EncodableValue(line.text)},
                  {EncodableValue("l"), EncodableValue(line.left)},
                  {EncodableValue("t"), EncodableValue(line.top)},
                  {EncodableValue("r"), EncodableValue(line.right)},
                  {EncodableValue("b"), EncodableValue(line.bottom)},
              }));
            }
            shared_result->Success(EncodableValue(std::move(list)));
          };
        });
    return;
  }

  shared_result->NotImplemented();
}
