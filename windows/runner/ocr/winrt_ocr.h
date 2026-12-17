#ifndef RUNNER_OCR_WINRT_OCR_H_
#define RUNNER_OCR_WINRT_OCR_H_

// Handwriting and text recognition with Windows' own engines:
// Windows Ink (from pen strokes) and Windows.Media.Ocr (from images).
//
// Built as its own library because C++/WinRT needs C++ exceptions,
// which the Flutter runner turns off. Only plain C++ types cross this
// boundary. Every function blocks, so call them off the UI thread.

#include <cstdint>
#include <string>
#include <vector>

namespace saber_ocr {

struct Availability {
  bool ink = false;
  bool image = false;
};

struct TextLine {
  std::string text;  // UTF-8
  double left = 0, top = 0, right = 0, bottom = 0;  // pixels
};

Availability CheckAvailability();

// Each stroke is x0, y0, x1, y1, ... Returns the recognised text (UTF-8),
// or sets |error| and returns an empty string.
std::string RecognizeInk(const std::vector<std::vector<double>>& strokes,
                         std::string* error);

// |png| is an encoded image. Returns its lines of text, or sets |error|.
std::vector<TextLine> RecognizeImage(const std::vector<uint8_t>& png,
                                     std::string* error);

}  // namespace saber_ocr

#endif  // RUNNER_OCR_WINRT_OCR_H_
