// Offline OCR worker. Standard input contains one image, standard output the
// recognized lines and their coordinates for each requested quarter turn.
#include <windows.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <string_view>
#include <vector>

using namespace winrt;
using namespace Windows::Data::Json;
using namespace Windows::Graphics::Imaging;
using namespace Windows::Media::Ocr;
using namespace Windows::Storage::Streams;

namespace {
// The overlap must fit a complete line tag. Reject clipped words at internal
// seams; the neighbouring tile can supply the full label and its bounds.
std::vector<uint32_t> TileStarts(uint32_t length, uint32_t tile) {
  if (length <= tile) return {0};
  const uint32_t overlap = std::min(tile / 3, 288u);
  const uint32_t steps = (length - tile + tile - overlap - 1) / (tile - overlap);
  std::vector<uint32_t> starts;
  for (uint32_t i = 0; i <= steps; ++i) {
    starts.push_back(static_cast<uint32_t>(static_cast<uint64_t>(length - tile) * i / steps));
  }
  return starts;
}

void ReadRegion(const BitmapDecoder& decoder, const OcrEngine& engine, int turns,
                uint32_t scaled_width, uint32_t scaled_height, BitmapBounds region,
                bool tiled, const JsonArray& notes) {
  BitmapTransform transform;
  transform.ScaledWidth(scaled_width);
  transform.ScaledHeight(scaled_height);
  transform.Rotation(static_cast<BitmapRotation>(turns));
  if (tiled) {
    transform.InterpolationMode(BitmapInterpolationMode::Cubic);
    // WIC applies scale and rotation before cropping. The region and the
    // resulting bounding boxes therefore share the upright coordinate system.
    transform.Bounds(region);
  }
  auto bitmap = decoder.GetSoftwareBitmapAsync(BitmapPixelFormat::Bgra8,
      BitmapAlphaMode::Premultiplied, transform, ExifOrientationMode::IgnoreExifOrientation,
      ColorManagementMode::DoNotColorManage).get();
  const auto result = engine.RecognizeAsync(bitmap).get();
  bitmap.Close();
  const uint32_t full_width = turns % 2 ? scaled_height : scaled_width;
  const uint32_t full_height = turns % 2 ? scaled_width : scaled_height;
  const double scale_x = static_cast<double>(full_width) /
                         (turns % 2 ? decoder.PixelHeight() : decoder.PixelWidth());
  const double scale_y = static_cast<double>(full_height) /
                         (turns % 2 ? decoder.PixelWidth() : decoder.PixelHeight());
  // WinRT reports OCR rectangles in deskewed tile coordinates. Place each
  // corner back on the photographed sheet before checking seams or scaling.
  const auto angle = result.TextAngle();
  const double radians = angle ? angle.Value() * std::acos(-1.0) / 180.0 : 0.0;
  const double cosine = std::cos(radians), sine = std::sin(radians);
  const double cx = region.Width * 0.5, cy = region.Height * 0.5;
  for (const auto& line : result.Lines()) {
    if (line.Words().Size() == 0) continue;
    double left = region.Width, top = region.Height, right = 0, bottom = 0;
    for (const auto& word : line.Words()) {
      const auto box = word.BoundingRect();
      for (const auto x : {box.X, box.X + box.Width}) {
        for (const auto y : {box.Y, box.Y + box.Height}) {
          const double px = cx + (x - cx) * cosine - (y - cy) * sine;
          const double py = cy + (x - cx) * sine + (y - cy) * cosine;
          left = std::min(left, px);
          right = std::max(right, px);
          top = std::min(top, py);
          bottom = std::max(bottom, py);
        }
      }
    }
    if ((region.X > 0 && left < 4) || (region.Y > 0 && top < 4) ||
        (region.X + region.Width < full_width && right > region.Width - 4) ||
        (region.Y + region.Height < full_height && bottom > region.Height - 4)) continue;
    left = std::max(0.0, left);
    top = std::max(0.0, top);
    right = std::min(static_cast<double>(region.Width), right);
    bottom = std::min(static_cast<double>(region.Height), bottom);
    if (left >= right || top >= bottom) continue;
    JsonArray bounds;
    for (const auto v : {(region.X + left) / scale_x, (region.Y + top) / scale_y,
                         (region.X + right) / scale_x, (region.Y + bottom) / scale_y}) {
      bounds.Append(JsonValue::CreateNumberValue(v));
    }
    JsonObject note;
    note.SetNamedValue(L"text", JsonValue::CreateStringValue(line.Text()));
    note.SetNamedValue(L"box", bounds);
    notes.Append(note);
  }
}

int Recognize(std::wstring_view args) {
  const bool upright_only = args == L"--upright";
  const bool tiled = args.size() == 8 && args.substr(0, 7) == L"--tile-" &&
                     args.back() >= L'0' && args.back() <= L'3';
  if (!args.empty() && !upright_only && !tiled) return 3;
  const int tile_turn = tiled ? args.back() - L'0' : 0;
  const auto engine = OcrEngine::TryCreateFromUserProfileLanguages();
  if (!engine) return 2;
  std::array<uint8_t, 65536> block{};
  std::vector<uint8_t> bytes;
  DWORD count;
  while (ReadFile(GetStdHandle(STD_INPUT_HANDLE), block.data(),
                  static_cast<DWORD>(block.size()), &count, nullptr) && count != 0) {
    if (bytes.size() + count > 64 * 1024 * 1024) return 3;
    bytes.insert(bytes.end(), block.begin(), block.begin() + count);
  }
  if (bytes.empty()) return 3;
  InMemoryRandomAccessStream stream;
  {
    DataWriter writer(stream.GetOutputStreamAt(0));
    writer.WriteBytes(bytes);
    writer.StoreAsync().get();
    writer.FlushAsync().get();
    writer.DetachStream();
  }
  stream.Seek(0);
  const auto decoder = BitmapDecoder::CreateAsync(stream).get();
  const auto width = decoder.PixelWidth(), height = decoder.PixelHeight();
  if (!width || !height || static_cast<uint64_t>(width) * height > 20000000) return 3;
  const auto max_edge = OcrEngine::MaxImageDimension();
  if (!max_edge) return 3;
  const auto scale = tiled ? 3.5 : std::min(2.25, static_cast<double>(max_edge) /
                                                       std::max(width, height));
  const auto scaled_width = std::max(1u, static_cast<uint32_t>(std::lround(width * scale)));
  const auto scaled_height = std::max(1u, static_cast<uint32_t>(std::lround(height * scale)));
  JsonArray passes;
  for (const auto turns : {0, 3, 1, 2}) {
    if (upright_only && turns != 0) break;
    if (tiled && turns != tile_turn) continue;
    const uint32_t full_width = turns % 2 ? scaled_height : scaled_width;
    const uint32_t full_height = turns % 2 ? scaled_width : scaled_height;
    const uint32_t tile = tiled ? std::min(max_edge, 2500u) : max_edge;
    const uint32_t region_width = std::min(tile, full_width), region_height = std::min(tile, full_height);
    JsonArray notes;
    for (const auto y : TileStarts(full_height, tile)) {
      for (const auto x : TileStarts(full_width, tile)) {
        ReadRegion(decoder, engine, turns, scaled_width, scaled_height,
                   {x,y,region_width,region_height}, tiled, notes);
      }
    }
    JsonObject pass;
    if (tiled) pass.SetNamedValue(L"detail", JsonValue::CreateBooleanValue(true));
    pass.SetNamedValue(L"turns", JsonValue::CreateNumberValue(turns));
    pass.SetNamedValue(L"notes", notes);
    passes.Append(pass);
  }
  const auto json = to_string(passes.Stringify());
  size_t offset = 0;
  while (offset < json.size()) {
    DWORD written = 0;
    if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), json.data() + offset,
                   static_cast<DWORD>(json.size() - offset), &written, nullptr) || !written) return 4;
    offset += written;
  }
  return 0;
}
}  // namespace

int APIENTRY wWinMain(HINSTANCE, HINSTANCE, LPWSTR arguments, int) {
  try {
    init_apartment(apartment_type::multi_threaded);
    return Recognize(std::wstring_view(arguments));
  } catch (const hresult_error&) {
    return 1;
  } catch (const std::exception&) {
    return 1;
  }
}
