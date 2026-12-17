#include "winrt_ocr.h"

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.UI.Input.Inking.Analysis.h>
#include <winrt/Windows.UI.Input.Inking.h>

#include <algorithm>

namespace saber_ocr {

namespace {

using winrt::Windows::Foundation::Point;
using winrt::Windows::Globalization::Language;
using winrt::Windows::Graphics::Imaging::BitmapAlphaMode;
using winrt::Windows::Graphics::Imaging::BitmapDecoder;
using winrt::Windows::Graphics::Imaging::BitmapPixelFormat;
using winrt::Windows::Media::Ocr::OcrEngine;
using winrt::Windows::Storage::Streams::DataWriter;
using winrt::Windows::Storage::Streams::InMemoryRandomAccessStream;
using winrt::Windows::UI::Input::Inking::InkStroke;
using winrt::Windows::UI::Input::Inking::InkStrokeBuilder;
using winrt::Windows::UI::Input::Inking::Analysis::InkAnalysisLine;
using winrt::Windows::UI::Input::Inking::Analysis::InkAnalysisNodeKind;
using winrt::Windows::UI::Input::Inking::Analysis::InkAnalysisStatus;
using winrt::Windows::UI::Input::Inking::Analysis::InkAnalyzer;

// WinRT needs the calling thread to be in an apartment.
void EnsureApartment() {
  thread_local bool initialized = false;
  if (initialized) return;
  try {
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
  } catch (const winrt::hresult_error&) {
    // Already initialised on this thread, e.g. as single-threaded.
  }
  initialized = true;
}

OcrEngine CreateOcrEngine() {
  auto engine = OcrEngine::TryCreateFromLanguage(Language(L"en-US"));
  if (!engine) engine = OcrEngine::TryCreateFromUserProfileLanguages();
  return engine;
}

std::string Message(const winrt::hresult_error& e) {
  return winrt::to_string(e.message());
}

}  // namespace

Availability CheckAvailability() {
  EnsureApartment();
  Availability result;
  try {
    // Ink analysis (Windows 10 1803+) uses the installed handwriting
    // languages; it fails to activate where there is none.
    InkAnalyzer analyzer;
    result.ink = true;
  } catch (...) {
    result.ink = false;
  }
  try {
    result.image = static_cast<bool>(CreateOcrEngine());
  } catch (...) {
    result.image = false;
  }
  return result;
}

std::string RecognizeInk(const std::vector<std::vector<double>>& strokes,
                         std::string* error) {
  EnsureApartment();
  try {
    // InkAnalyzer, not InkRecognizerContainer: the latter crashes the
    // process with heap corruption on some real handwriting (a bug in
    // Windows' CInkRecognizerContainer::GetResultsSeparatedBySpace).
    InkStrokeBuilder builder;
    InkAnalyzer analyzer;
    std::vector<InkStroke> keep;  // the analyzer refers to these
    for (const auto& stroke : strokes) {
      std::vector<Point> points;
      for (size_t i = 0; i + 1 < stroke.size(); i += 2) {
        points.emplace_back(static_cast<float>(stroke[i]),
                            static_cast<float>(stroke[i + 1]));
      }
      if (points.empty()) continue;
      // A dot needs at least two points to make a stroke.
      if (points.size() == 1) points.push_back(points.front());
      auto ink = builder.CreateStroke(
          winrt::single_threaded_vector(std::move(points)));
      analyzer.AddDataForStroke(ink);
      keep.push_back(std::move(ink));
    }
    if (keep.empty()) return "";

    const auto result = analyzer.AnalyzeAsync().get();
    if (result.Status() != InkAnalysisStatus::Updated) return "";

    // Usually one line; if the analyzer splits it, top to bottom.
    struct Found {
      double top, left;
      std::wstring text;
    };
    std::vector<Found> found;
    for (const auto& node :
         analyzer.AnalysisRoot().FindNodes(InkAnalysisNodeKind::Line)) {
      const auto line = node.as<InkAnalysisLine>();
      const auto rect = line.BoundingRect();
      std::wstring text{line.RecognizedText()};
      if (!text.empty()) found.push_back({rect.Y, rect.X, std::move(text)});
    }
    std::sort(found.begin(), found.end(), [](const Found& a, const Found& b) {
      return a.top != b.top ? a.top < b.top : a.left < b.left;
    });
    std::wstring text;
    for (const auto& line : found) {
      if (!text.empty()) text += L' ';
      text += line.text;
    }
    return winrt::to_string(text);
  } catch (const winrt::hresult_error& e) {
    if (error) *error = Message(e);
    return "";
  } catch (...) {
    if (error) *error = "Unknown error recognising handwriting";
    return "";
  }
}

std::vector<TextLine> RecognizeImage(const std::vector<uint8_t>& png,
                                     std::string* error) {
  EnsureApartment();
  std::vector<TextLine> lines;
  try {
    auto engine = CreateOcrEngine();
    if (!engine) {
      if (error) *error = "No Windows OCR language is installed";
      return lines;
    }

    InMemoryRandomAccessStream stream;
    DataWriter writer(stream);
    writer.WriteBytes(winrt::array_view<const uint8_t>(
        png.data(), png.data() + png.size()));
    writer.StoreAsync().get();
    writer.DetachStream();
    stream.Seek(0);

    const auto decoder = BitmapDecoder::CreateAsync(stream).get();
    const auto bitmap = decoder
                            .GetSoftwareBitmapAsync(BitmapPixelFormat::Bgra8,
                                                    BitmapAlphaMode::Premultiplied)
                            .get();
    const auto result = engine.RecognizeAsync(bitmap).get();
    for (const auto& line : result.Lines()) {
      TextLine out;
      out.text = winrt::to_string(line.Text());
      bool first = true;
      for (const auto& word : line.Words()) {
        const auto r = word.BoundingRect();
        const double l = r.X, t = r.Y, ri = r.X + r.Width, b = r.Y + r.Height;
        if (first) {
          out.left = l;
          out.top = t;
          out.right = ri;
          out.bottom = b;
          first = false;
        } else {
          out.left = (std::min)(out.left, l);
          out.top = (std::min)(out.top, t);
          out.right = (std::max)(out.right, ri);
          out.bottom = (std::max)(out.bottom, b);
        }
      }
      if (!first && !out.text.empty()) lines.push_back(std::move(out));
    }
  } catch (const winrt::hresult_error& e) {
    if (error) *error = Message(e);
  } catch (...) {
    if (error) *error = "Unknown error reading text";
  }
  return lines;
}

}  // namespace saber_ocr
